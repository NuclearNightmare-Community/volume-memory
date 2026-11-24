-- Unit tests for Scripts/store.lua against a fake fs: ID checks, the clamp, names, the 1,000 cap, load (missing,
-- .bak recovery, malformed / oversized / wrong shape moved aside with one WARN), the debounce and the atomic save.
-- Run from the repo root:  texlua test/unit/store_test.lua
local ROOT = (arg and arg[0] or ""):match("^(.*)[/\\]test[/\\]unit[/\\][^/\\]+$") or "."
package.path = ROOT .. "/Scripts/?.lua;" .. ROOT .. "/test/unit/?.lua;" .. package.path
local T = require("harness").new("store_test")
local ok, eq = T.ok, T.eq
local store = require("store")
local json = require("json")

local ID1, ID2 = "76561198000000001", "76561198000000002"

local function fakeFs(files)
    local F = { files = files or {}, ops = {}, failRename = {}, failWrite = false }
    local fs = {}
    function fs.read(name, cap)
        F.ops[#F.ops + 1] = "read " .. name
        local t = F.files[name]
        if t == nil then return nil, "missing" end
        if #t > cap then return nil, "larger than " .. cap .. " bytes" end
        return t
    end
    function fs.write(name, text)
        F.ops[#F.ops + 1] = "write " .. name
        if F.failWrite then return nil, "disk full" end
        F.files[name] = text
        return true
    end
    function fs.rename(a, b)
        F.ops[#F.ops + 1] = "rename " .. a .. " " .. b
        if F.failRename[a] or F.files[a] == nil then return nil, "no" end
        F.files[b], F.files[a] = F.files[a], nil
        return true
    end
    function fs.remove(name) F.ops[#F.ops + 1] = "remove " .. name F.files[name] = nil return true end
    function fs.exists(name) return F.files[name] ~= nil end
    F.fs = fs
    return F
end
local function newLog()
    local L = { lines = {} }
    L.info = function(fmt, ...) L.lines[#L.lines + 1] = "INFO " .. string.format(fmt, ...) end
    L.warn = function(fmt, ...) L.lines[#L.lines + 1] = "WARN " .. string.format(fmt, ...) end
    function L.count(pat) local n = 0 for _, l in ipairs(L.lines) do if l:match(pat) then n = n + 1 end end return n end
    return L
end
local clock = 1795400000
local function mk(files)
    local F, L = fakeFs(files), newLog()
    local s = store.new(F.fs, L, { time = function() return clock end, stamp = function() return "20261123-220000" end })
    return s, F, L
end
local function doc(players, version)
    return json.encode({ version = version or 1, players = players })
end

-- 1. IDs.
ok(store.validId("76561198000000000"), "id: a SteamID64")
for _, bad in ipairs({ "../x", "7656119800000000", "765611980000000000", "12345678901234567", "7656119800000000a", " 76561198000000000",
    "76561198000000000\n", 76561198000000000, nil, "" }) do
    ok(not store.validId(bad), "id: refuses " .. tostring(bad))
end

-- 2. Clamp and names.
eq(store.clamp(9), 5.0, "clamp: 9 -> 5")
eq(store.clamp(-1), 0.0, "clamp: -1 -> 0")
eq(store.clamp(7), 5.0, "clamp: 7 -> 5")
eq(store.clamp(0.3), 0.3, "clamp: 0.3 stays")
eq(store.clamp(0 / 0), nil, "clamp: NaN -> nil")
eq(store.clamp("0.3"), nil, "clamp: a string -> nil")
eq(#store.cleanName(string.rep("a", 5000)), 64, "name: 5,000 bytes cut to 64")
eq(store.cleanName("Friend"), "Friend", "name: plain")
eq(store.cleanName("a\0b\nc\127"), "a?b?c?", "name: control characters -> ?")
eq(store.cleanName("x\255y"), "x?y", "name: a bad byte -> ?")
eq(store.cleanName("\208\159\209\128\208\184"), "\208\159\209\128\208\184", "name: Cyrillic kept")
local cut = store.cleanName(string.rep("a", 63) .. "\208\159")
eq(cut, string.rep("a", 63), "name: never cut inside a character")
eq(store.cleanName(nil), "", "name: nil -> empty")

-- 3. Load: missing file -> empty, nothing written or renamed.
local s, F, L = mk()
local n, how = s.load()
eq(n, 0, "missing: 0 players"); eq(how, "missing", "missing: says so")
eq(L.count("^WARN"), 0, "missing: no WARN")
for _, op in ipairs(F.ops) do ok(op:match("^read "), "missing: only reads (" .. op .. ")") end

-- 4. Load: a good file; out-of-range values clamped; bad entries skipped.
s, F, L = mk({ ["volumes.json"] = doc({ [ID1] = { v = 9, name = "A", changed = 5 }, [ID2] = { v = -1, name = "B", changed = 6 },
    ["../x"] = { v = 1 }, ["7656119800000000"] = { v = 1 }, ["76561198000000003"] = { v = "loud" } }) })
n, how = s.load()
eq(n, 2, "good: two players"); eq(how, "ok", "good: ok")
eq(s.get(ID1), 5.0, "good: file v=9 clamped to 5")
eq(s.get(ID2), 0.0, "good: file v=-1 clamped to 0")
eq(s.get("../x"), nil, "good: a bad id is ignored")
eq(L.count("^INFO store: ignored 3 entries"), 1, "good: the skipped entries are counted")
eq(L.count("^WARN"), 0, "good: no WARN")

-- 5. Malformed / oversized / wrong shape -> moved aside with one WARN, empty store.
for _, case in ipairs({
    { "not JSON", "{ this is not json" },
    { "oversized", '{"version":1,"players":{}}' .. string.rep(" ", store.MAX_BYTES) },
    { "players an array", '{"version":1,"players":[]}' },
    { "players a string", '{"version":1,"players":"x"}' },
    { "top level an array", '[1,2]' },
    { "no version", '{"players":{}}' },
    { "trailing comma", '{"version":1,"players":{},}' },
}) do
    s, F, L = mk({ ["volumes.json"] = case[2] })
    n, how = s.load()
    eq(how, "bad", case[1] .. ": bad")
    eq(n, 0, case[1] .. ": empty store")
    eq(F.files["volumes.json"], nil, case[1] .. ": volumes.json gone")
    eq(F.files["volumes.bad-20261123-220000.json"], case[2], case[1] .. ": moved to volumes.bad-<stamp>.json unchanged")
    eq(L.count("^WARN"), 1, case[1] .. ": one WARN")
    eq(L.count("^WARN store: volumes%.json is unusable %(.*%); moved it to volumes%.bad%-20261123%-220000%.json "), 1, case[1] .. ": the WARN names the new file")
end
-- A second bad file in the same second gets a fresh name.
s, F, L = mk({ ["volumes.json"] = "x", ["volumes.bad-20261123-220000.json"] = "older" })
s.load()
eq(F.files["volumes.bad-20261123-220000.json"], "older", "bad twice: the first copy kept")
eq(F.files["volumes.bad-20261123-220000-2.json"], "x", "bad twice: a fresh name")
-- The rename fails: still one WARN, still empty.
s, F, L = mk({ ["volumes.json"] = "x" })
F.failRename["volumes.json"] = true
n, how = s.load()
eq(how, "bad", "bad, rename fails: bad"); eq(L.count("^WARN .*could not be moved aside"), 1, "bad, rename fails: one WARN")

-- 6. .bak recovery: volumes.json missing, .bak there.
s, F, L = mk({ ["volumes.json.bak"] = doc({ [ID1] = { v = 0.3, name = "A", changed = 1 } }) })
n, how = s.load()
eq(n, 1, "bak: restored"); eq(s.get(ID1), 0.3, "bak: its value")
ok(F.files["volumes.json"] ~= nil and F.files["volumes.json.bak"] == nil, "bak: renamed back into place")

-- 7. Record: set, the debounce, one write holding the last value; atomic order.
s, F, L = mk()
s.load()
for k = 1, 20 do ok(s.set(ID1, k / 20 * 0.3, "Friend", 100 + k * 0.05), "drag: set " .. k) end
ok(not s.due(101.5), "drag: not due 0.5 s after the last change")
ok(s.due(103.0), "drag: due 2 s after the last change")
F.ops = {}
local bytes = s.flush(103.0)
ok(bytes and bytes > 0, "drag: written")
local writes = 0
for _, op in ipairs(F.ops) do if op:match("^write ") then writes = writes + 1 end end
eq(writes, 1, "drag: one file write for 20 changes")
local d = json.decode(F.files["volumes.json"], store.CAPS)
eq(d.players[ID1].v, 0.3, "drag: the last value")
eq(d.players[ID1].name, "Friend", "drag: the name")
eq(d.players[ID1].changed, clock, "drag: the changed time")
eq(d.version, 1, "drag: version 1")
ok(F.files["volumes.json"]:find('^{"version":1,"players":{"76561198000000001":{"v":0.3,"name":"Friend","changed":1795400000}}}$') ~= nil, "drag: the file shape", F.files["volumes.json"])
eq(s.flush(104), 0, "drag: nothing more to write")
ok(not s.due(200), "drag: not due again")
-- The second write goes through .tmp and .bak.
s.set(ID2, 1.5, "B", 300)
F.ops = {}
s.flush(303)
eq(table.concat(F.ops, ","), "write volumes.json.tmp,read volumes.json.tmp,remove volumes.json.bak,rename volumes.json volumes.json.bak,rename volumes.json.tmp volumes.json,remove volumes.json.bak", "atomic: the order")
ok(F.files["volumes.json.tmp"] == nil and F.files["volumes.json.bak"] == nil, "atomic: no .tmp or .bak left")
-- A failed write keeps the old file and retries a debounce later, warning once.
s.set(ID2, 2.0, "B", 400)
F.failWrite = true
eq(s.flush(403), nil, "write fails: nil")
eq(L.count("^WARN store: could not save"), 1, "write fails: one WARN")
s.flush(404)
eq(L.count("^WARN store: could not save"), 1, "write fails: still one WARN")
ok(s.due(406) and not s.due(405), "write fails: due again a debounce after the failure")
eq(json.decode(F.files["volumes.json"], store.CAPS).players[ID2].v, 1.5, "write fails: the old file stays")
F.failWrite = false
ok(s.flush(406), "write works again")

-- 8. Hook values: out of range clamped, bad ids and values refused.
s, F, L = mk()
s.load()
ok(s.set(ID1, 7, "x", 1), "hook 7: set"); eq(s.get(ID1), 5.0, "hook 7: clamped to 5")
ok(not s.set("../x", 1, "x", 1), "hook: a bad id refused"); eq(s.count, 1, "hook: nothing added")
ok(not s.set(ID2, "0.3", "x", 1), "hook: a string value refused")
ok(not s.set(ID2, 0 / 0, "x", 1), "hook: NaN refused")
s.set(ID2, 1, string.rep("n", 5000), 1)
eq(#s.players[ID2].name, 64, "hook: a 5,000-byte name stored as 64 bytes")

-- 9. Full: the 1,001st player drops the oldest changed.
s, F, L = mk()
s.load()
for k = 1, 1000 do
    clock = 1000 + k
    s.set(string.format("765611980%08d", k), 1, "p", k)
end
eq(s.count, 1000, "full: 1,000 players")
clock = 5000
s.set("76561198099999999", 1, "new", 2000)
eq(s.count, 1000, "full: still 1,000")
eq(s.get(string.format("765611980%08d", 1)), nil, "full: the oldest dropped")
eq(s.get(string.format("765611980%08d", 2)), 1.0, "full: the next oldest kept")
eq(s.get("76561198099999999"), 1.0, "full: the new player kept")
ok(s.flush(3000), "full: saves")
ok(#F.files["volumes.json"] <= store.MAX_BYTES, "full: the file fits the read cap (" .. #F.files["volumes.json"] .. " bytes)")
local s2 = mk({ ["volumes.json"] = F.files["volumes.json"] })
eq((s2.load()), 1000, "full: reads back 1,000")
-- Even 1,000 players with 64-byte names of the worst escapes fit the cap.
s, F, L = mk()
s.load()
for k = 1, 1000 do s.set(string.format("765611980%08d", k), 4.4444, string.rep('"', 200), k) end
ok(s.flush(5000), "worst names: saves")
ok(#F.files["volumes.json"] <= store.MAX_BYTES, "worst names: fits (" .. #F.files["volumes.json"] .. " bytes)")
-- A file with more than 1,000 entries keeps the 1,000 changed most recently.
local many = {}
for k = 1, 1005 do many[string.format("765611980%08d", k)] = { v = 1, name = "", changed = k } end
s, F, L = mk({ ["volumes.json"] = doc(many) })
eq((s.load()), 1000, "over the cap on disk: 1,000 kept")
eq(s.get(string.format("765611980%08d", 5)), nil, "over the cap on disk: the oldest dropped")
eq(s.get(string.format("765611980%08d", 6)), 1.0, "over the cap on disk: the newer kept")

T.done()
