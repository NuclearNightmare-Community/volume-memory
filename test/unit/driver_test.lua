-- Load test for the test driver (test/VolumeMemoryDriver/Scripts/main.lua) outside the game: every scenario loads,
-- builds its steps, registers one 250 ms game-thread loop and runs a few ticks against an empty fake world without a
-- step throwing; an unknown scenario ends at once with a FAIL line. Then vm-a and vm-b run to their END against a fake
-- game whose slider event does what the game and the mod do (VolumeOfPlayer set; the store written), with the store
-- file in memory. The scenarios themselves only run in game (run.ps1, pair.ps1).
-- Run from the repo root:  texlua test/unit/driver_test.lua
local ROOT = (arg and arg[0] or ""):match("^(.*)[/\\]test[/\\]unit[/\\][^/\\]+$") or "."
local DIR = ROOT .. "/test/VolumeMemoryDriver/Scripts"
local MAIN = DIR .. "/main.lua"
-- The driver runs only in the Windows game and joins its paths with "\". Here it works on the real file system, on
-- Linux too (CI), where "\" is an ordinary file-name character: the file functions read it as "/".
local function slashed(fn)
    return function(p, ...) if type(p) == "string" then p = p:gsub("\\", "/") end return fn(p, ...) end
end
io.open, loadfile, dofile, os.remove = slashed(io.open), slashed(loadfile), slashed(dofile), slashed(os.remove)
package.path = ROOT .. "/Scripts/?.lua;" .. ROOT .. "/test/unit/?.lua;" .. package.path
local T = require("harness").new("driver_test")
local ok = T.ok
local json = require("json")

local printed, loops = {}, {}
local realOpen, realDofile, realClock = io.open, dofile, os.clock
local STORE -- the store file's text (in memory), or nil
local function isStore(p) return type(p) == "string" and p:find("volumes.json", 1, true) ~= nil end
io.open = function(p, mode)
    if isStore(p) then
        if (mode or "r"):find("r") then
            if not STORE then return nil end
            return { read = function() return STORE end, close = function() end }
        end
        error("the driver never writes the store")
    end
    return realOpen(p, mode)
end
dofile = function(p) if type(p) == "string" and p:find("json.lua", 1, true) then return json end return realDofile(p) end
print = function(s) printed[#printed + 1] = (tostring(s):gsub("\n$", "")) end
local INVALID = { IsValid = function() return false end }
local function reset()
    FindFirstOf = function() return INVALID end
    FindAllOf = function() return nil end
    StaticFindObject = function() return INVALID end
end
reset()
function LoopInGameThreadWithDelay(ms, fn) loops[#loops + 1] = { ms = ms, fn = fn } return #loops end
function CancelDelayedAction() return true end
local loadHooks = {}
function RegisterLoadMapPostHook(fn) loadHooks[#loadHooks + 1] = fn end
function LoopAsync() error("driver must not use LoopAsync") end
function FName(s) return s end

local function write(file, text) local f = assert(realOpen(DIR .. "/" .. file, "w")); f:write(text); f:close() end
local function has(pat) for _, l in ipairs(printed) do if l:find(pat) then return l end end return nil end
local function load(scenario)
    printed, loops, loadHooks = {}, {}, {}
    write("scenario.txt", scenario)
    local okL, err = pcall(realDofile, MAIN)
    os.remove(DIR .. "/scenario.txt")
    return okL, err
end

for _, sc in ipairs({ "vm-a", "vm-b", "pair-record", "pair-restore", "pair-client" }) do
    reset()
    local okL, err = load(sc)
    ok(okL, sc .. ": loads", err)
    ok(has("^%[VolumeMemoryDriver%] SCENARIO " .. sc:gsub("%-", "%%-") .. "$"), sc .. ": logs its scenario")
    local loaded = has("^%[VolumeMemoryDriver%] LOADED %d+ steps$")
    ok(loaded and tonumber(loaded:match("(%d+) steps")) >= 3, sc .. ": builds its steps", loaded)
    ok(#loops == 1 and loops[1].ms == 250, sc .. ": one 250 ms game-thread loop")
    for _ = 1, 10 do local okT, e = pcall(loops[1].fn); ok(okT, sc .. ": tick runs", e) end
    ok(not has("threw"), sc .. ": no step threw", has("threw"))
end
local okB = load("bogus")
ok(okB and has("END result=FAIL .*unknown%-scenario bogus") and #loops == 0, "unknown scenario: END FAIL, no loop")

-- ---------------------------------------------------------------- a fake game for vm-a and vm-b
local X = "76561198000000042"
local function fakeGame()
    local G = { world = "World /Game/Maps/NewMainMenu.NewMainMenu", pawnOk = false, vol = 1.0, id = math.tointeger(76561198000000042) }
    local function obj(t) t = t or {} t.IsValid = function() return true end return t end
    local function fstr(s) return { ToString = function() return s end } end
    local ps
    local function newPs()
        ps = obj({ BlueprintSteamID64 = fstr(""), GetFullName = function() return "BP_NNFirstPersonPlayerState_C /Game/Maps/X.X:PersistentLevel.PS_1" end,
            GetPawn = function() return nil end })
        setmetatable(ps, { __index = function(_, k)
            if k == "SteamID64" then return G.id end
            if k == "VolumeOfPlayer" then return G.vol end
        end, __newindex = function(t, k, v) if k == "VolumeOfPlayer" then G.vol = v else rawset(t, k, v) end end })
    end
    newPs()
    local world = obj({ GetFullName = function() return G.world end })
    local pawn = obj({})
    local pcObj = obj({ GetWorld = function() return world end, K2_GetPawn = function() return G.pawnOk and pawn or nil end })
    setmetatable(pcObj, { __index = function(_, k) if k == "PlayerState" then return ps end end })
    local gsl = obj({ OpenLevel = function(_, _, map)
        G.world = "World " .. map .. "." .. map:match("([^/]+)$")
        G.vol = 1.0 -- a map load: new player states with the default volume
        newPs()
        for _, h in ipairs(loadHooks) do h() end
        -- The mod's restore (what VolumeMemory does once the ID is valid).
        if G.restore and STORE then G.vol = 0.3 end
    end })
    local rowClass = obj({})
    local helpers = obj({ GetAsset = function() return rowClass end })
    local wbl = obj({ Create = function()
        local row = obj({})
        row["BndEvt__MatchListHost_Slider_103_K2Node_ComponentBoundEvent_2_OnFloatValueChangedEvent__DelegateSignature"] = function(self, v)
            G.vol = v -- the game's handler: SetPlayerVolume(Value)
            G.rowPs = self.PlayerStateHardRef
            STORE = '{"version":1,"players":{"' .. X .. '":{"v":' .. v .. ',"name":"Me","changed":1}}}' -- the mod's write
        end
        return row
    end })
    FindFirstOf = function(n) if n == "PlayerController" then return pcObj end return INVALID end
    FindAllOf = function(n) if n == "BP_NNFirstPersonPlayerState_C" then return { ps } end return {} end
    StaticFindObject = function(p)
        if p:find("GameplayStatics", 1, true) then return gsl end
        if p:find("WidgetBlueprintLibrary", 1, true) then return wbl end
        if p:find("AssetRegistryHelpers", 1, true) then return helpers end
        return INVALID
    end
    return G
end
local function serve()
    local f = realOpen(DIR .. "/request.txt", "r")
    if not f then return end
    local s = f:read("*a"); f:close()
    local seq = s:match("^(%d+) ")
    if seq then local d = realOpen(DIR .. "/done.txt", "w"); d:write(seq); d:close() end
end
local fakeT = 0
os.clock = function() return fakeT end
local function runToEnd(G)
    for _ = 1, 4000 do
        fakeT = fakeT + 0.25
        if fakeT > 8 then G.pawnOk = true end
        pcall(loops[1].fn)
        serve()
        if has("END result=") then break end
    end
end

-- vm-a: deploy moved the bad store aside (none here), then the run.
STORE = nil
local G = fakeGame()
ok(load("vm-a"), "fake vm-a: loads")
runToEnd(G)
ok(has("OK BADSTORE "), "fake vm-a: BADSTORE")
ok(has("PROBE local source=SteamID64 valid=true shape=steamid64 tail=%.%.%.0042"), "fake vm-a: the probe line")
ok(has("OK IDLE "), "fake vm-a: IDLE")
ok(has("OK ROW record slider event called with 0%.30"), "fake vm-a: the driven row")
ok(has("OK GAMEVOL record the game set VolumeOfPlayer=0%.30"), "fake vm-a: the game's VolumeOfPlayer")
ok(has("OK STORED record volumes%.json holds %.%.%.0042 at 0%.30"), "fake vm-a: STORED")
ok(has("STOREHEX record 7b"), "fake vm-a: STOREHEX")
ok(has("OK QUIET "), "fake vm-a: QUIET")
ok(has("END result=PASS"), "fake vm-a: END PASS", has("FAIL") or has("END result="))
ok(G.rowPs ~= nil, "fake vm-a: the row carried the player state")
-- The store missing after the row: FAIL.
STORE = nil
G = fakeGame()
local realWbl
load("vm-a")
realWbl = StaticFindObject
StaticFindObject = function(p)
    if p:find("WidgetBlueprintLibrary", 1, true) then
        return { IsValid = function() return true end, Create = function()
            return { IsValid = function() return true end, BndEvt__MatchListHost_Slider_103_K2Node_ComponentBoundEvent_2_OnFloatValueChangedEvent__DelegateSignature = function(_, v) G.vol = v end }
        end }
    end
    return realWbl(p)
end
runToEnd(G)
ok(has("FAIL STORED record "), "fake vm-a, mod absent: FAIL STORED")
ok(has("END result=FAIL"), "fake vm-a, mod absent: END FAIL")

-- vm-b: seeded store; the fake mod restores after each load.
STORE = '{"version":1,"players":{"' .. X .. '":{"v":0.3,"name":"Me","changed":1}}}'
G = fakeGame()
G.restore = true
fakeT = 0
ok(load("vm-b"), "fake vm-b: loads")
runToEnd(G)
ok(has("OK SEEDED volumes%.json holds 1 player"), "fake vm-b: SEEDED")
ok(has("OK RESTORE match1 VolumeOfPlayer=0%.30 "), "fake vm-b: RESTORE match1")
ok(has("OK RESTORE match2 VolumeOfPlayer=0%.30 "), "fake vm-b: RESTORE match2 (a second load of the same map)")
ok(has("OK NOWRITE "), "fake vm-b: NOWRITE")
ok(has("END result=PASS"), "fake vm-b: END PASS", has("FAIL") or has("END result="))
-- Without the mod's restore: FAIL.
G = fakeGame()
fakeT = 0
load("vm-b")
runToEnd(G)
ok(has("FAIL RESTORE match1 VolumeOfPlayer=1%.00 "), "fake vm-b, no restore: FAIL RESTORE")
ok(has("END result=FAIL"), "fake vm-b, no restore: END FAIL")

os.clock = realClock
os.remove(DIR .. "/request.txt"); os.remove(DIR .. "/done.txt")
io.open, dofile = realOpen, realDofile
T.done()
