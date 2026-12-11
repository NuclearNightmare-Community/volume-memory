-- Unit tests for Scripts/main.lua (the UE4SS glue) with the real memory.lua and store.lua, over fake UE4SS globals
-- and an in-memory store file: the load line, the 1 s game-thread loop, the slider hook registered from the loop
-- once the class loads (keyed by address), the hook recording the row's player state, the restore through
-- SetPlayerVolume, the IsValid UFunction as the liveness check, the LoadMap flush, the file names, and faults that
-- must not escape.
-- Run from the repo root:  texlua test/unit/main_test.lua
local ROOT = (arg and arg[0] or ""):match("^(.*)[/\\]test[/\\]unit[/\\][^/\\]+$") or "."
package.path = ROOT .. "/test/unit/?.lua;" .. package.path
local T = require("harness").new("main_test")
local VERSION = assert(assert(io.open(ROOT .. "/mod.json")):read("*a"):match('"version"%s*:%s*"(%d+%.%d+%.%d+)"'), "mod.json version") -- never pinned
local ok, eq = T.ok, T.eq
local MAIN = ROOT .. "/Scripts/main.lua"
local EVENT = "/Game/Graphics/Friendslist/MatchListHost.MatchListHost_C:BndEvt__MatchListHost_Slider_103_K2Node_ComponentBoundEvent_2_OnFloatValueChangedEvent__DelegateSignature"
local X = "76561198000000042"

-- The store file in memory: io.open / os.rename / os.remove on a volumes* path never reach the disk.
local realOpen, realRename, realRemove = io.open, os.rename, os.remove
local FILES, PATHS = {}, {}
local function isStore(p) return type(p) == "string" and p:find("volumes", 1, true) ~= nil end
local function memFile(path, mode)
    if mode:find("r") then
        local data = FILES[path]
        if not data then return nil, path .. ": No such file" end
        local pos = 1
        return { read = function(_, n)
            if n == "*a" or n == "a" then local s = data:sub(pos) pos = #data + 1 return s end
            local s = data:sub(pos, pos + n - 1) pos = pos + #s return s ~= "" and s or nil
        end, close = function() return true end }
    end
    local buf = {}
    return { write = function(self, s) buf[#buf + 1] = s return self end, flush = function(self) FILES[path] = table.concat(buf) return self end,
        close = function() FILES[path] = table.concat(buf) return true end }
end
io.open = function(p, mode) if isStore(p) then PATHS[#PATHS + 1] = p return memFile(p, mode or "r") end return realOpen(p, mode) end
os.rename = function(a, b)
    if isStore(a) then PATHS[#PATHS + 1] = b if not FILES[a] then return nil, "no" end FILES[b], FILES[a] = FILES[a], nil return true end
    return realRename(a, b)
end
os.remove = function(p) if isStore(p) then FILES[p] = nil return true end return realRemove(p) end

local U
local function obj(fields)
    local o = fields or {}
    if o.alive == nil then o.alive = true end
    function o:IsValid() return self.alive end
    return o
end
local function fstr(s) return { ToString = function() return s end } end
local function newPs(id, vol)
    local p = obj({ SteamID64 = id, BlueprintSteamID64 = fstr(""), UserName = fstr("Friend"), VolumeOfPlayer = vol or 1.0, sets = 0 })
    function p:SetPlayerVolume(v) self.sets = self.sets + 1 self.VolumeOfPlayer = v end
    function p:GetPawn() return nil end
    return p
end
local function boot(opts)
    opts = opts or {}
    U = { out = {}, loops = {}, hooks = {}, loadMap = nil, finds = {}, assets = 0, fnAddr = 1000 }
    U.kslFn = setmetatable(obj({}), { __call = function(_, _, o) return o.garbage ~= true end })
    U.kslCdo = obj({})
    U.cls = obj({})
    U.fn = obj({ GetAddress = function() return U.fnAddr end })
    U.helpers = obj({ GetAsset = function(_, data)
        U.assets = U.assets + 1
        U.assetArg = data
        if U.classMissing then return nil end
        return U.cls
    end })
    U.list = {}
    _G.print = function(s) U.out[#U.out + 1] = (tostring(s):gsub("\n$", "")) end
    _G.FName = function(s) return "FName(" .. s .. ")" end
    _G.StaticFindObject = function(path)
        U.finds[#U.finds + 1] = path
        if U.findThrows then error("StaticFindObject: boom") end
        if path == "/Script/Engine.KismetSystemLibrary:IsValid" then return U.kslFn end
        if path == "/Script/Engine.Default__KismetSystemLibrary" then return U.kslCdo end
        if path == "/Script/AssetRegistry.Default__AssetRegistryHelpers" then return U.helpers end
        if path == EVENT then return (U.classMissing or U.eventMissing) and obj({ alive = false }) or U.fn end
        return obj({ alive = false })
    end
    _G.FindAllOf = function(name) U.findAllName = name return U.list end
    _G.RegisterHook = function(path, fn) U.hooks[#U.hooks + 1] = { path = path, fn = fn } return 1, 2 end
    _G.LoopInGameThreadWithDelay = function(ms, fn) U.loops[#U.loops + 1] = { ms = ms, fn = fn } return #U.loops end
    _G.RegisterLoadMapPostHook = function(fn) if opts.noLoadMap then error("no such function") end U.loadMap = fn end
    _G.LoopAsync = function() error("must not use LoopAsync") end
    _G.ExecuteInGameThread = function() error("must not use ExecuteInGameThread") end
    package.loaded.store, package.loaded.memory, package.loaded.json = nil, nil, nil
    assert(loadfile(MAIN))()
end
local function lines(pat) local n = 0 for _, l in ipairs(U.out) do if l:match(pat) then n = n + 1 end end return n end
local CLOCK = 0
os.clock = function() return CLOCK end
local function tick() CLOCK = CLOCK + 1 return U.loops[1].fn() end
local function storePath() for p in pairs(FILES) do if p:match("[/\\]volumes%.json$") then return p end end end

-- 1. Load: one line, one 1 s loop, the LoadMap hook, no hook and no game lookup yet.
boot()
eq(#U.out, 1, "load: one line")
eq(U.out[1], "[VolumeMemory] loaded " .. VERSION .. " (remembers each player's voice volume by Steam ID in Mods/VolumeMemory/volumes.json; 0 remembered, store missing)", "load: the load line")
eq(#U.loops, 1, "load: one game-thread loop"); eq(U.loops[1].ms, 1000, "load: every 1 s")
ok(U.loadMap ~= nil, "load: a LoadMap post-hook")
eq(#U.hooks, 0, "load: no hook registered at load (only from the loop)")
eq(#U.finds, 0, "load: no game lookup at load")
for _, p in ipairs(PATHS) do ok(p:match("[/\\]volumes%.json[%.%w]*$") ~= nil and p:find(ROOT, 1, true) == 1, "load: store paths in the mod folder (" .. p .. ")") end

-- 2. The first tick loads the row class through the asset registry and hooks its event once.
eq(tick(), false, "tick: keeps looping")
eq(U.assets, 1, "hook: GetAsset called")
eq(U.assetArg.PackageName, "FName(/Game/Graphics/Friendslist/MatchListHost)", "hook: the row's package")
eq(U.assetArg.AssetName, "FName(MatchListHost_C)", "hook: the row's class")
eq(#U.hooks, 1, "hook: registered"); eq(U.hooks[1].path, EVENT, "hook: the slider's bound event")
eq(lines("^%[VolumeMemory%] HOOKED "), 1, "hook: one HOOKED line")
for _ = 1, 12 do tick() end
eq(#U.hooks, 1, "hook: not registered again for the same address")
ok(U.assets <= 4, "hook: once hooked, the address is checked only every 5 ticks (" .. U.assets .. " GetAsset calls)")
U.fnAddr = 2000 -- the class was reloaded: a new function
for _ = 1, 5 do tick() end
eq(#U.hooks, 2, "hook: a new address is hooked again")
-- A map load: the class reloads at a new address; the first tick after LoadMap checks it (not up to 5 ticks later).
for _ = 1, 2 do tick() end -- mid-cycle: without the LoadMap reset the next check would be ticks away
U.fnAddr = 3000
U.loadMap(nil, nil)
tick()
eq(#U.hooks, 3, "hook: the first tick after LoadMap hooks the reloaded class")
local hooksBefore = #U.hooks
for _ = 1, 6 do tick() end
eq(#U.hooks, hooksBefore, "hook: not hooked again for the same address after the map load")
-- Not loaded: no hook, tried again next tick.
boot()
U.classMissing = true
tick() tick()
eq(#U.hooks, 0, "hook: no class, no hook")
U.classMissing = false
tick()
eq(#U.hooks, 1, "hook: the class loads later -> hooked")

-- 3. The hook: the row's PlayerStateHardRef and Value -> remembered, written ~2 s later.
local px = newPs(math.tointeger(76561198000000042), 1.0)
local row = obj({ PlayerStateHardRef = px })
U.hooks[1].fn({ get = function() return row end }, { get = function() return 0.3 end })
eq(px.sets, 0, "record: the hook never calls SetPlayerVolume itself")
tick() tick() tick()
local sp = storePath()
ok(sp ~= nil and FILES[sp]:find('"' .. X .. '":{"v":0.3,"name":"Friend"', 1, true) ~= nil, "record: volumes.json holds X at 0.3", sp and FILES[sp])
eq(lines("^%[VolumeMemory%] ID source=SteamID64$"), 1, "record: ID source=SteamID64 logged")
eq(lines("^%[VolumeMemory%] SAVED players=1 "), 1, "record: SAVED once")
-- A garbage player state on the row is ignored.
local pg = newPs(math.tointeger(76561198000000043)) pg.garbage = true
U.hooks[1].fn({ get = function() return obj({ PlayerStateHardRef = pg }) end }, { get = function() return 0.9 end })
tick() tick() tick()
ok(not FILES[sp]:find("76561198000000043", 1, true), "record: a garbage player state isn't recorded")
-- A throwing hook body is caught and logged once.
local okH = pcall(U.hooks[1].fn, { get = function() error("ctx boom") end }, nil)
ok(okH, "fault: a throwing hook body doesn't escape")
pcall(U.hooks[1].fn, { get = function() error("ctx boom") end }, nil)
eq(lines("^%[VolumeMemory%] WARN slider hook: "), 1, "fault: the hook fault logged once")

-- 4. Restore: a new player state with X at VolumeOfPlayer 1 -> SetPlayerVolume(0.3); the garbage one is skipped.
local fresh = newPs(math.tointeger(76561198000000042), 1.0)
local dead = newPs(math.tointeger(76561198000000042), 1.0) dead.garbage = true
U.list = { dead, fresh }
tick()
eq(U.findAllName, "BP_NNFirstPersonPlayerState_C", "restore: player states by class")
eq(fresh.VolumeOfPlayer, 0.3, "restore: VolumeOfPlayer 0.3")
eq(fresh.sets, 1, "restore: one SetPlayerVolume")
eq(dead.sets, 0, "restore: a garbage player state is skipped (IsValid UFunction)")
tick()
eq(fresh.sets, 1, "restore: no repeat")
eq(lines("^%[VolumeMemory%] RESTORED player=%.%.%.0042 from=1%.00 to=0%.30$"), 1, "restore: one RESTORED line")
-- A float SteamID64 (not exact) is never used; a zero one falls through to the next source.
local pf = newPs(76561198000000042.0, 1.0)
U.list = { pf }
tick()
eq(pf.sets, 0, "restore: a float SteamID64 is not an ID")
pf.BlueprintSteamID64 = fstr(X)
tick()
eq(pf.sets, 1, "restore: BlueprintSteamID64 is the fallback")
eq(lines("^%[VolumeMemory%] ID source=BlueprintSteamID64$"), 1, "restore: its source logged")
-- Neither player-state field: the pawn's UniqueNetIDSpecfic; a garbage pawn is skipped.
local pp = newPs(0, 1.0)
local pawn = obj({ UniqueNetIDSpecfic = fstr(X), garbage = true })
function pp:GetPawn() return pawn end
U.list = { pp }
tick()
eq(pp.sets, 0, "restore: a garbage pawn is not read")
pawn.garbage = nil
tick()
eq(pp.VolumeOfPlayer, 0.3, "restore: the pawn's UniqueNetIDSpecfic is the last fallback")
eq(pp.sets, 1, "restore: one SetPlayerVolume through the pawn's ID")
eq(lines("^%[VolumeMemory%] ID source=UniqueNetIDSpecfic$"), 1, "restore: the pawn source logged")

-- 5. LoadMap: a pending change is written at once.
local py = newPs(math.tointeger(76561198000000044))
U.hooks[#U.hooks].fn({ get = function() return obj({ PlayerStateHardRef = py }) end }, { get = function() return 2.5 end })
ok(not FILES[sp]:find("76561198000000044", 1, true), "loadmap: not yet written")
U.loadMap(nil, nil)
ok(FILES[sp]:find('"76561198000000044":{"v":2.5', 1, true) ~= nil, "loadmap: flushed")

-- 6. The next launch reads the file back (CAP-2).
boot()
eq(lines("^%[VolumeMemory%] loaded " .. VERSION:gsub("%.", "%%.") .. " .*; 2 remembered, store ok%)$"), 1, "relaunch: the store read back")

-- 7. A malformed file: moved aside, one WARN, empty store; the game unaffected.
FILES = {}
local dir = ROOT .. "\\volumes.json"
FILES[dir] = "{ not json"
boot()
eq(lines("^%[VolumeMemory%] WARN store: volumes%.json is unusable "), 1, "bad file: one WARN")
eq(lines("^%[VolumeMemory%] loaded .*0 remembered, store bad%)$"), 1, "bad file: loaded with an empty store")
local moved = 0
for p in pairs(FILES) do if p:match("volumes%.bad%-%d+%-%d+%.json$") then moved = moved + 1 end end
eq(moved, 1, "bad file: moved to volumes.bad-<stamp>.json")
eq(FILES[dir], nil, "bad file: volumes.json gone")

-- 8. Faults: a tick whose lookups throw; no LoadMap hook.
boot()
U.findThrows = true
ok(pcall(tick), "fault: a throwing lookup doesn't escape the tick")
boot({ noLoadMap = true })
eq(lines("^%[VolumeMemory%] WARN RegisterLoadMapPostHook failed"), 1, "no LoadMap hook: WARN")
eq(lines("^%[VolumeMemory%] loaded "), 1, "no LoadMap hook: still the load line")

-- The class loads but its event is gone (a game update): one WARN, and the miss (a full object scan) backs off.
boot()
U.eventMissing = true
local function eventFinds() local n = 0 for _, p in ipairs(U.finds) do if p == EVENT then n = n + 1 end end return n end
for _ = 1, 61 do tick() end
eq(#U.hooks, 0, "missing event: no hook")
eq(lines("^%[VolumeMemory%] WARN the volume slider's change event is not in MatchListHost_C"), 1, "missing event: one WARN")
ok(eventFinds() <= 2, "missing event: looked for only every 60 ticks (" .. eventFinds() .. " lookups in 61 ticks)")
U.eventMissing = false
for _ = 1, 60 do tick() end
eq(#U.hooks, 1, "missing event: hooked once it is back")

-- 9. The source.
local src = assert(realOpen(MAIN)):read("*a")
ok(not src:find("LoopAsync", 1, true), "source: no LoopAsync")
ok(not src:find("ExecuteInGameThread", 1, true), "source: no ExecuteInGameThread")
ok(not src:find("SetValue", 1, true), "source: never Slider:SetValue")
ok(src:find('local ME, VERSION = "VolumeMemory", "' .. VERSION .. '"', 1, true) ~= nil, "source: name and version")

io.open, os.rename, os.remove = realOpen, realRename, realRemove
T.done()
