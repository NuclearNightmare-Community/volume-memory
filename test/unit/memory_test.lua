-- Unit tests for Scripts/memory.lua with the real store.lua over a fake fs and a fake game: the I/O matrix (record,
-- drag, restore, idle, ID not ready, bad ID, out of range, full, long name), the ID source order, the hook asked for
-- every tick, the LoadMap flush, and faults that must not escape.
-- Run from the repo root:  texlua test/unit/memory_test.lua
local ROOT = (arg and arg[0] or ""):match("^(.*)[/\\]test[/\\]unit[/\\][^/\\]+$") or "."
package.path = ROOT .. "/Scripts/?.lua;" .. ROOT .. "/test/unit/?.lua;" .. package.path
local T = require("harness").new("memory_test")
local ok, eq = T.ok, T.eq
local storeLib = require("store")
local memoryLib = require("memory")
local json = require("json")

local X, Y = "76561198000000042", "76561198000000043"

local function newLog()
    local L = { lines = {} }
    L.info = function(fmt, ...) L.lines[#L.lines + 1] = "INFO " .. string.format(fmt, ...) end
    L.warn = function(fmt, ...) L.lines[#L.lines + 1] = "WARN " .. string.format(fmt, ...) end
    function L.count(pat) local n = 0 for _, l in ipairs(L.lines) do if l:match(pat) then n = n + 1 end end return n end
    return L
end
local function fakeFs()
    local F = { files = {}, writes = 0 }
    F.fs = {
        read = function(n, cap) local t = F.files[n] if not t then return nil, "missing" end if #t > cap then return nil, "big" end return t end,
        write = function(n, t) F.writes = F.writes + 1 F.files[n] = t return true end,
        rename = function(a, b) if not F.files[a] then return nil, "no" end F.files[b], F.files[a] = F.files[a], nil return true end,
        remove = function(n) F.files[n] = nil return true end,
        exists = function(n) return F.files[n] ~= nil end,
    }
    return F
end
-- A player state: ids = { SteamID64 = "...", BlueprintSteamID64 = "...", UniqueNetIDSpecfic = "..." } (raw texts).
local function ps(ids, vol, name) return { ids = ids or {}, vol = vol or 1.0, name = name or "P", sets = {} } end
local function fakeGame()
    local G = { list = {}, now = 0, hookCalls = 0 }
    G.adapter = {
        playerStates = function() if G.listThrows then error("FindAllOf boom") end return G.list end,
        readId = function(p, source) if p.throws then error("read boom") end return p.ids[source] end,
        nameOf = function(p) return p.name end,
        volumeOf = function(p) return p.vol end,
        setVolume = function(p, v) p.sets[#p.sets + 1] = v p.vol = v return true end,
        ensureHook = function(cb) G.hookCalls = G.hookCalls + 1 G.cb = cb if G.hookThrows then error("hook boom") end end,
        now = function() return G.now end,
    }
    return G
end
local function boot(files)
    local F, L, G = fakeFs(), newLog(), fakeGame()
    for k, v in pairs(files or {}) do F.files[k] = v end
    local s = storeLib.new(F.fs, L, { time = function() return 1795400000 end, stamp = function() return "20261123-220000" end })
    s.load()
    local m = memoryLib.new(G.adapter, s, L)
    return m, s, F, L, G
end
local function stored(F, id)
    local d = F.files["volumes.json"] and json.decode(F.files["volumes.json"], storeLib.CAPS)
    return d and d.players[id] and d.players[id].v or nil
end

-- Record: the hook fires with 0.3 on a row whose player state has ID X; the file within ~3 s.
local m, s, F, L, G = boot()
local px = ps({ SteamID64 = X }, 0.3, "Friend")
ok(m.onSlider(px, 0.3), "record: remembered")
eq(F.writes, 0, "record: not written at once")
G.now = 1 m.tick(1)
eq(F.writes, 0, "record: not written 1 s later")
G.now = 2 m.tick(2)
eq(stored(F, X), 0.3, "record: written 2 s after the change (the next 1 s tick: within ~3 s)")
eq(L.count("^INFO SAVED players=1 "), 1, "record: one SAVED line")
eq(L.count("^INFO ID source=SteamID64$"), 1, "record: the ID source logged once")
ok(G.hookCalls >= 2 and G.cb == m.onSlider, "tick: asks the adapter for the hook every tick, with onSlider")

-- Drag: 20 hook calls in 1 s -> one write with the last value.
m, s, F, L, G = boot()
px = ps({ SteamID64 = X })
for k = 1, 20 do G.now = k * 0.05 m.onSlider(px, k * 0.01) end
for t = 1, 5 do G.now = t m.tick(t) end
eq(F.writes, 1, "drag: one write")
eq(stored(F, X), 0.2, "drag: the last value")

-- Restore: VolumeOfPlayer 1, store 0.3 -> SetPlayerVolume(0.3) within one tick, then no repeat.
m, s, F, L, G = boot({ ["volumes.json"] = '{"version":1,"players":{"' .. X .. '":{"v":0.3,"name":"F","changed":1}}}' })
px = ps({ SteamID64 = X }, 1.0)
G.list = { px }
m.tick(1)
eq(#px.sets, 1, "restore: one SetPlayerVolume")
eq(px.sets[1], 0.3, "restore: with 0.3")
for t = 2, 5 do m.tick(t) end
eq(#px.sets, 1, "restore: no repeat once the value matches")
eq(L.count("^INFO RESTORED player=%.%.%.0042 from=1%.00 to=0%.30$"), 1, "restore: one RESTORED line (last four digits only)")
eq(F.writes, 0, "restore: no write (not a slider change)")
-- Something else resets it: put back, logged once per map; a new map logs again.
px.vol = 1.0 m.tick(6)
eq(#px.sets, 2, "restore: healed after another write")
eq(L.count("^INFO RESTORED "), 1, "restore: logged once per map")
m.onMap()
local py = ps({ SteamID64 = X }, 1.0) -- a new player state after a map load
G.list = { py }
m.tick(7)
eq(py.sets[1], 0.3, "travel: restored on the new player state")
eq(L.count("^INFO RESTORED "), 2, "travel: logged again on the new map")
eq(F.writes, 0, "travel: still no write")

-- Idle: no slider input for the whole run -> the file is never written (missing stays missing).
m, s, F, L, G = boot()
G.list = { ps({ SteamID64 = X }), ps({ SteamID64 = Y }, 2.0) }
for t = 1, 60 do G.now = t m.tick(t) end
m.onMap() m.onMap()
eq(F.files["volumes.json"], nil, "idle: missing stays missing")
eq(F.writes, 0, "idle: no write at all")
-- ... and an existing file keeps its bytes.
local before = '{"version":1,"players":{"' .. Y .. '":{"v":2,"name":"Y","changed":1}}}'
m, s, F, L, G = boot({ ["volumes.json"] = before })
G.list = { ps({ SteamID64 = Y }, 2.0, "renamed") }
for t = 1, 30 do m.tick(t) end
m.onMap()
eq(F.files["volumes.json"], before, "idle: an existing file's bytes unchanged (no name or last-seen updates)")

-- ID not ready: SteamID64 0 / empty and no fallback -> skipped, retried on the next tick.
m, s, F, L, G = boot({ ["volumes.json"] = '{"version":1,"players":{"' .. X .. '":{"v":0.3,"name":"F","changed":1}}}' })
px = ps({ SteamID64 = "0", BlueprintSteamID64 = "" }, 1.0)
G.list = { px }
m.tick(1)
eq(#px.sets, 0, "not ready: skipped")
px.ids.SteamID64 = X
m.tick(2)
eq(px.sets[1], 0.3, "not ready: restored once the ID is there")
ok(not m.onSlider(ps({ SteamID64 = "0" }), 0.5), "not ready: a slider change without an ID isn't remembered")
eq(L.count("^WARN a slider change for a player without a valid Steam ID"), 1, "not ready: one WARN for it")

-- The source order and fallbacks: SteamID64, then BlueprintSteamID64, then the pawn's UniqueNetIDSpecfic.
m, s, F, L, G = boot()
eq(m.idOf(ps({ SteamID64 = X, BlueprintSteamID64 = Y })), X, "order: SteamID64 first")
local id, src = m.idOf(ps({ SteamID64 = "0", BlueprintSteamID64 = Y }))
eq(id, Y, "order: BlueprintSteamID64 next"); eq(src, "BlueprintSteamID64", "order: its source")
id, src = m.idOf(ps({ BlueprintSteamID64 = "bad", UniqueNetIDSpecfic = X }))
eq(id, X, "order: the pawn's UniqueNetIDSpecfic last"); eq(src, "UniqueNetIDSpecfic", "order: its source")
eq(L.count("^INFO ID source="), 3, "order: one ID source line per source seen")

-- Bad ID: "../x", 16 digits, a non-7656119 prefix -> no record, no restore.
for _, bad in ipairs({ "../x", "7656119800000004", "12345678901234567" }) do
    m, s, F, L, G = boot({ ["volumes.json"] = '{"version":1,"players":{"' .. X .. '":{"v":0.3,"name":"F","changed":1}}}' })
    local pb = ps({ SteamID64 = bad, BlueprintSteamID64 = bad, UniqueNetIDSpecfic = bad }, 1.0, "Bad")
    ok(not m.onSlider(pb, 0.5), "bad id " .. bad .. ": not recorded")
    G.list = { pb }
    for t = 1, 5 do m.tick(t) end
    eq(#pb.sets, 0, "bad id " .. bad .. ": not restored")
    eq(s.count, 1, "bad id " .. bad .. ": store unchanged")
    eq(F.writes, 0, "bad id " .. bad .. ": no write")
end

-- Out of range: file v=9 / v=-1 -> 5 / 0 restored; hook Value 7 -> 5 recorded.
m, s, F, L, G = boot({ ["volumes.json"] = '{"version":1,"players":{"' .. X .. '":{"v":9,"name":"","changed":1},"' .. Y .. '":{"v":-1,"name":"","changed":1}}}' })
px, py = ps({ SteamID64 = X }, 1.0), ps({ SteamID64 = Y }, 1.0)
G.list = { px, py }
m.tick(1)
eq(px.sets[1], 5.0, "range: file 9 -> 5"); eq(py.sets[1], 0.0, "range: file -1 -> 0")
m.onSlider(px, 7)
eq(s.get(X), 5.0, "range: hook 7 -> 5")
ok(not m.onSlider(px, "loud"), "range: a non-number value isn't remembered")

-- Long name: 5,000 bytes -> 64.
m, s, F, L, G = boot()
m.onSlider(ps({ SteamID64 = X }, 1, string.rep("n", 5000)), 0.5)
G.now = 3 m.tick(3)
eq(#json.decode(F.files["volumes.json"], storeLib.CAPS).players[X].name, 64, "long name: stored as 64 bytes")

-- Full: the 1,001st new player drops the oldest.
m, s, F, L, G = boot()
for k = 1, 1000 do s.set(string.format("765611980%08d", k), 1, "", k) s.players[string.format("765611980%08d", k)].changed = k end
m.onSlider(ps({ SteamID64 = "76561198099999999" }), 0.5)
eq(s.count, 1000, "full: still 1,000"); eq(s.get(string.format("765611980%08d", 1)), nil, "full: the oldest dropped")

-- LoadMap flushes a pending change at once.
m, s, F, L, G = boot()
m.onSlider(ps({ SteamID64 = X }), 0.7)
m.onMap()
eq(stored(F, X), 0.7, "loadmap: flushed at once")
eq(L.count("^INFO SAVED players=1 .*%(map change%)"), 1, "loadmap: SAVED (map change)")
-- A failed map-change save is retried a debounce later, not on every tick.
m, s, F, L, G = boot()
m.onSlider(ps({ SteamID64 = X }), 0.7)
local realWrite = F.fs.write
local tries = 0
F.fs.write = function() tries = tries + 1 return nil, "disk full" end
G.now = 10 m.onMap()
eq(tries, 1, "loadmap: the save tried")
m.tick(11)
eq(tries, 1, "loadmap: a failed save isn't retried on the next tick")
F.fs.write = realWrite
m.tick(12)
eq(stored(F, X), 0.7, "loadmap: the failed save retried a debounce later")

-- Faults never escape, and each is logged once.
m, s, F, L, G = boot()
G.hookThrows, G.listThrows = true, true
for t = 1, 3 do ok(pcall(m.tick, t), "fault: tick " .. t .. " doesn't throw") end
eq(L.count("^WARN hooking the volume slider failed"), 1, "fault: hook WARN once")
eq(L.count("^WARN listing the player states failed"), 1, "fault: list WARN once")
G.hookThrows, G.listThrows = false, false
local pt = ps({}) pt.throws = true
G.list = { pt }
for t = 4, 6 do ok(pcall(m.tick, t), "fault: a throwing read doesn't escape") end
eq(L.count("^WARN reading SteamID64 failed"), 1, "fault: read WARN once")
G.adapter.volumeOf = function() error("vol boom") end
m, s, F, L, G = boot({ ["volumes.json"] = '{"version":1,"players":{"' .. X .. '":{"v":0.3,"name":"F","changed":1}}}' })
G.adapter.volumeOf = function() error("vol boom") end
G.list = { ps({ SteamID64 = X }) }
for t = 1, 3 do ok(pcall(m.tick, t), "fault: a throwing VolumeOfPlayer read doesn't escape") end
eq(L.count("^WARN could not read VolumeOfPlayer"), 1, "fault: volume WARN once")
G.adapter.volumeOf = function(p) return p.vol end
G.adapter.setVolume = function() error("set boom") end
for t = 4, 6 do ok(pcall(m.tick, t), "fault: a throwing SetPlayerVolume doesn't escape") end
eq(L.count("^WARN SetPlayerVolume failed"), 1, "fault: set WARN once")

-- The source never records from SetPlayerVolume and never calls Slider:SetValue.
local src = assert(io.open(ROOT .. "/Scripts/memory.lua")):read("*a") .. assert(io.open(ROOT .. "/Scripts/main.lua")):read("*a")
ok(not src:find("SetValue", 1, true), "source: no Slider:SetValue")
ok(not src:find("SetPlayerVolume\"", 1, true) and not src:find(":SetPlayerVolume\"", 1, true), "source: no hook on SetPlayerVolume")

T.done()
