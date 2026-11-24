-- VolumeMemory 0.1.0: remembers the voice volume you set for each player (keyed by Steam ID) and puts it back every
-- session and every map (scope client; ships no asset). Standalone UE4SS Lua mod. The logic is in memory.lua and
-- store.lua; this file is the UE4SS glue: the game adapter, the file adapter, the 1 s game-thread loop and the LoadMap
-- post-hook.
--
-- How (V8.2.3 decompile): the per-player slider is MatchListHost_C.Slider_103, one row per player in the Escape pause
-- menu (lobby and match). The user's change fires the row's bound event (BndEvt ... OnFloatValueChangedEvent), which
-- calls the player state's SetPlayerVolume; the game's 1 s heartbeat calls SetPlayerVolume too, so only the bound
-- event is recorded. Player states are rebuilt on every map with VolumeOfPlayer back to 1, so a 1 s poll calls
-- SetPlayerVolume again for any player whose remembered volume differs; the slider is bound to VolumeOfPlayer and
-- shows it.
-- Safety (AGENTS.md): no UObject is kept across ticks (player states are found again each tick and checked with
-- KismetSystemLibrary:IsValid as a UFunction); the hook is registered from the loop, never from inside a hook; every
-- hook body and tick is in pcall, and each fault is logged once. Nothing from another player becomes a path, command
-- or code: the store's file names are fixed, and an ID is only ever a table key.
local ME, VERSION = "VolumeMemory", "0.1.0"
local KSL_CDO = "/Script/Engine.Default__KismetSystemLibrary"
local KSL_ISVALID = "/Script/Engine.KismetSystemLibrary:IsValid"
local HELPERS = "/Script/AssetRegistry.Default__AssetRegistryHelpers"
local ROW_PKG, ROW_ASSET = "/Game/Graphics/Friendslist/MatchListHost", "MatchListHost_C"
local ROW_EVENT = "/Game/Graphics/Friendslist/MatchListHost.MatchListHost_C:BndEvt__MatchListHost_Slider_103_K2Node_ComponentBoundEvent_2_OnFloatValueChangedEvent__DelegateSignature"
local PS_CLASS = "BP_NNFirstPersonPlayerState_C"
local TICK_MS = 1000
local HOOK_CHECK_TICKS = 5 -- once hooked, the slider's function address is checked again every 5 ticks
local MISS_CHECK_TICKS = 60 -- the event not found (a game update renamed it?): a miss scans every object, so back off

local scriptDir = (debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\]") or "."
local modDir = scriptDir:match("^(.*)[/\\][Ss]cripts$") or scriptDir
package.path = scriptDir .. "/?.lua;" .. package.path
local storeLib = require("store")
local memoryLib = require("memory")

local function say(level, fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    print(string.format("[%s] %s%s\n", ME, level, ok and s or ("(format error) " .. tostring(fmt))))
end
local log = {
    info = function(fmt, ...) say("", fmt, ...) end,
    warn = function(fmt, ...) say("WARN ", fmt, ...) end,
}

-- ---------------------------------------------------------------- file adapter (fixed names in the mod's folder)
local function filePath(name)
    if type(name) ~= "string" or not name:find("^[%w][%w%.%-]*$") or name:find("..", 1, true) then error("bad file name", 2) end
    return modDir .. "\\" .. name
end
local fs = {}
function fs.read(name, cap)
    local f = io.open(filePath(name), "rb")
    if not f then return nil, "missing" end
    local ok, text = pcall(f.read, f, cap + 1)
    pcall(f.close, f)
    if not ok then return nil, "unreadable" end
    text = text or ""
    if #text > cap then return nil, string.format("larger than %d bytes", cap) end
    return text
end
function fs.write(name, text)
    local f, err = io.open(filePath(name), "wb")
    if not f then return nil, tostring(err) end
    local ok, werr = pcall(function() assert(f:write(text)); assert(f:flush()) end)
    local okC = pcall(f.close, f)
    if not ok or not okC then return nil, tostring(werr) end
    return true
end
function fs.rename(from, to)
    local ok, err = os.rename(filePath(from), filePath(to))
    if ok then return true end
    return nil, tostring(err)
end
function fs.remove(name) return os.remove(filePath(name)) end
function fs.exists(name)
    local f = io.open(filePath(name), "rb")
    if f then f:close() return true end
    return false
end

-- ---------------------------------------------------------------- game adapter
-- Unreal's IsValid as a UFunction (it checks the garbage flag too), never UE4SS's obj:IsValid() alone (AGENTS.md).
local function alive(o)
    if o == nil then return false end
    local ok, r = pcall(function()
        if not o:IsValid() then return false end
        local fn, cdo = StaticFindObject(KSL_ISVALID), StaticFindObject(KSL_CDO)
        if not (fn and fn:IsValid() and cdo and cdo:IsValid()) then return true end -- no KSL: the engine check passed
        return fn(cdo, o) == true
    end)
    return ok and r == true
end
local function fstring(v)
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v:ToString() end)
    if ok and type(s) == "string" then return s end
    return nil
end

local game = {}
function game.now() return os.clock() end
function game.playerStates()
    local ok, list = pcall(FindAllOf, PS_CLASS)
    local out = {}
    if not ok or type(list) ~= "table" then return out end
    for _, ps in ipairs(list) do if alive(ps) then out[#out + 1] = ps end end
    return out
end
function game.readId(ps, source)
    if source == "SteamID64" then
        local n = ps.SteamID64
        -- A uint64 arrives as an exact Lua integer; a float could not hold 17 digits, so it is never used.
        if math.type(n) == "integer" and n > 0 then return string.format("%d", n) end
        return nil
    elseif source == "BlueprintSteamID64" then
        return fstring(ps.BlueprintSteamID64)
    elseif source == "UniqueNetIDSpecfic" then
        local pawn = ps:GetPawn()
        if not alive(pawn) then return nil end
        return fstring(pawn.UniqueNetIDSpecfic)
    end
    return nil
end
function game.nameOf(ps) return fstring(ps.UserName) end
function game.volumeOf(ps)
    local v = ps.VolumeOfPlayer
    return type(v) == "number" and v or nil
end
function game.setVolume(ps, v)
    ps:SetPlayerVolume(v)
    return true
end

local memory -- set below; the hook body reaches it through this upvalue
local hook = { key = nil, ticks = 0 }
-- The slider row's bound event: reads the row's player state and the new value and hands them to memory.onSlider,
-- which reads the player state's IDs and name (and its pawn through GetPawn); it never registers a hook or sets a volume.
local function onRowEvent(ctx, value)
    local ok, err = pcall(function()
        local row = ctx:get()
        local ps = row.PlayerStateHardRef
        if not alive(ps) then return end
        local v = value
        local okV, inner = pcall(function() return value:get() end)
        if okV then v = inner end
        memory.onSlider(ps, v)
    end)
    if not ok then memory.warnOnce("slider-hook", "slider hook: %s", tostring(err)) end
end
-- From the loop only. AssetRegistryHelpers:GetAsset loads the row class if it isn't loaded (no full object scan); the
-- event is then found by path (a hit, its class being loaded) and hooked once per function address, so a reloaded
-- class is hooked again. Once hooked, the address is checked every HOOK_CHECK_TICKS ticks and on the first tick after
-- each map load (the class reloads with the map; the LoadMap post-hook sets hook.ticks so the next call checks).
-- If the class loads but the event isn't in it, that is a miss (a full object scan), so it is looked for again only
-- every MISS_CHECK_TICKS ticks, with one WARN.
function game.ensureHook()
    hook.ticks = hook.ticks + 1
    local every = hook.missed and MISS_CHECK_TICKS or hook.key and HOOK_CHECK_TICKS or 1
    if hook.ticks % every ~= 0 then return end
    local helpers = StaticFindObject(HELPERS)
    if not alive(helpers) then return end
    local okG, cls = pcall(function() return helpers:GetAsset({ PackageName = FName(ROW_PKG), AssetName = FName(ROW_ASSET) }) end)
    if not okG or not alive(cls) then return end
    local fn = StaticFindObject(ROW_EVENT)
    if not alive(fn) then
        hook.missed = true
        memory.warnOnce("hook-missing", "the volume slider's change event is not in MatchListHost_C (a game update?); slider changes are not remembered")
        return
    end
    hook.missed = false
    local key = tostring(fn:GetAddress())
    if key == hook.key then return end
    RegisterHook(ROW_EVENT, onRowEvent)
    hook.key = key
    log.info("HOOKED the volume slider (MatchListHost_C Slider_103's change event)")
end

-- ---------------------------------------------------------------- start
local store = storeLib.new(fs, log)
local okLoad, n, how = pcall(store.load)
if not okLoad then log.warn("store: loading failed: %s; starting with no remembered volumes", tostring(n)) n, how = 0, "failed" end
memory = memoryLib.new(game, store, log)

local okLoop, errLoop = pcall(LoopInGameThreadWithDelay, TICK_MS, function()
    local ok, err = pcall(memory.tick, game.now())
    if not ok then memory.warnOnce("tick", "tick: %s", tostring(err)) end
    return false -- keep looping
end)
if not okLoop then log.warn("LoopInGameThreadWithDelay failed (%s); volumes are neither recorded nor restored", tostring(errLoop)) end

local okM, errM = pcall(RegisterLoadMapPostHook, function()
    hook.ticks = HOOK_CHECK_TICKS - 1 -- the next ensureHook checks the (likely new) address
    local ok, err = pcall(memory.onMap)
    if not ok then memory.warnOnce("loadmap", "LoadMap: %s", tostring(err)) end
end)
if not okM then log.warn("RegisterLoadMapPostHook failed (%s); changes are saved by the debounce only", tostring(errM)) end

log.info("loaded %s (remembers each player's voice volume by Steam ID in Mods/%s/%s; %d remembered, store %s)",
    VERSION, ME, storeLib.FILE, n or 0, tostring(how))
