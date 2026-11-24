-- VolumeMemoryDriver: VolumeMemory's test driver. Installed only by deploy.ps1 -Test, never shipped; the mod itself
-- carries no test code. Plain UE4SS Lua: it can't reach the mod's Lua state, so it judges the mod by the player
-- states' VolumeOfPlayer and by the store file Mods/VolumeMemory/volumes.json (read with the mod's own json.lua).
--
-- A "driven row" stands in for the user's drag: the driver creates a MatchListHost_C (the pause menu's per-player row,
-- never added to the screen), sets its PlayerStateHardRef to a player state and calls the slider's bound event
-- (BndEvt ... OnFloatValueChangedEvent) with a value: exactly what the game runs when the user moves that slider.
--
-- Scenarios (Scripts/scenario.txt, written by deploy.ps1):
--   vm-a (one launch; deploy.ps1 -Test seeds a malformed volumes.json first):
--     bad-store  on the menu: volumes.json is gone (the mod moved it aside at load; check.ps1 reads the WARN)
--     probe      in a Tower Island ?listen match: every ID source of the local player state (PROBE lines)
--     idle       30 s with no input: volumes.json still absent
--     record     a driven row for the local player state at 0.3: VolumeOfPlayer 0.3, and within 4 s the store holds
--                the local ID at 0.3 (STOREHEX logs the file's bytes for vm-b in the VM); 5 s more without input and
--                the bytes are unchanged
--   vm-b (a relaunch after vm-a; in the VM the run seeds vm-a's store, since the VM copy is put back after each run):
--     restore    in a Tower Island ?listen match: the local VolumeOfPlayer reads 0.3 within 3 s of the player state
--                having a valid ID, with no input
--     travel     Tower Island opened again (a full map load: new player states, VolumeOfPlayer back to 1): 0.3 again
--     no write   the store's bytes are the same at the end as on the menu
--   pair-record (tools/vm/pair.ps1 vm-pair, on the host): the other player's player state (from the VM), every ID
--     source it shows here (PROBE remote), a driven row for it at 0.3, the store holds its ID at 0.3 (STOREHEX)
--   pair-restore (pair.ps1 vm-pair-rejoin, on the host, store seeded from vm-pair): the other player's VolumeOfPlayer
--     reads 0.3 within 3 s of a valid ID, and still after 20 s
--   pair-client (the VM side of both pair scenarios, without VolumeMemory): logs every player state's VolumeOfPlayer
--     (VOLUMES lines) every 10 s; check.ps1 -Scenario pair-client expects 1.00 everywhere and at least 3 two-player
--     samples. pair.ps1 closes the VM game when the host's session ends, usually before the 30th sample, so the END
--     line is often cut off; the check judges the samples instead
-- Keys it can't press itself (Enter for touchdown) go to run.ps1 through request.txt / done.txt next to this file.
-- Never keeps a UObject across steps: only paths and IDs, re-found each time. IDs in the log: the last four digits.
local ME = "VolumeMemoryDriver"
local GSL = "/Script/Engine.Default__GameplayStatics"
local WBL = "/Script/UMG.Default__WidgetBlueprintLibrary"
local HELPERS = "/Script/AssetRegistry.Default__AssetRegistryHelpers"
local ROW_PKG, ROW_ASSET = "/Game/Graphics/Friendslist/MatchListHost", "MatchListHost_C"
local ROW_EVENT = "BndEvt__MatchListHost_Slider_103_K2Node_ComponentBoundEvent_2_OnFloatValueChangedEvent__DelegateSignature"
local PS_CLASS = "BP_NNFirstPersonPlayerState_C"
local MENU_MAP = "/Game/Maps/NewMainMenu"
local MATCH_MAP = "/Game/Maps/SmallLoweIsland/SmallMap" -- Tower Island
local SOURCES = { "SteamID64", "BlueprintSteamID64", "UniqueNetIDSpecfic" }
local ID_PATTERN = "^7656119%d%d%d%d%d%d%d%d%d%d$"
local TARGET = 0.3
local EPS = 0.001
local scriptDir = (debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\]") or "."
local modsDir = scriptDir:match("^(.*)[/\\][^/\\]+[/\\][Ss]cripts$") or (scriptDir .. "\\..\\..")
local modDir = modsDir .. "\\VolumeMemory"
local STORE = modDir .. "\\volumes.json"

local function say(fmt, ...) print("[" .. ME .. "] " .. string.format(fmt, ...) .. "\n") end

local SCENARIO = "vm-a"
do
    local f = io.open(scriptDir .. "\\scenario.txt", "r")
    if f then SCENARIO = (f:read("*a") or ""):match("^%s*([%w%-]+)") or SCENARIO; f:close() end
end
say("SCENARIO %s", SCENARIO)

local REQ, DONE = scriptDir .. "\\request.txt", scriptDir .. "\\done.txt"
os.remove(REQ); os.remove(DONE)

local S = { failures = 0, checks = 0, loads = 0 }

local json
do
    local ok, m = pcall(dofile, modDir .. "\\Scripts\\json.lua")
    if ok and type(m) == "table" then json = m else say("NOTE the mod's json.lua did not load (%s); store checks will fail", tostring(m)) end
end

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end
local function found(path) local ok, o = pcall(StaticFindObject, path) return ok and valid(o) and o or nil end
local function check(cond, fmt, ...)
    S.checks = S.checks + 1
    if not cond then S.failures = S.failures + 1 end
    say("%s " .. fmt, cond and "OK" or "FAIL", ...)
    return cond
end
local function pc() local p = FindFirstOf("PlayerController") return valid(p) and p or nil end
local function world() local p = pc() return p and p:GetWorld() or nil end
local function worldName() local w = world() return w and w:GetFullName() or "" end
local function pawn()
    local p = pc()
    if not p then return nil end
    local ok, c = pcall(function() return p:K2_GetPawn() end)
    return ok and valid(c) and c or nil
end
local function fstring(v)
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v:ToString() end)
    return ok and type(s) == "string" and s or nil
end
local function tail(id) return type(id) == "string" and ("..." .. id:sub(-4)) or "none" end
local function fmtVol(v) return type(v) == "number" and string.format("%.2f", v) or "none" end

-- ---------------------------------------------------------------- player states and IDs
local function readId(ps, source)
    local ok, v = pcall(function()
        if source == "SteamID64" then
            local n = ps.SteamID64
            if math.type(n) == "integer" then return n ~= 0 and string.format("%d", n) or "0" end
            return n ~= nil and ("(" .. math.type(n) .. ")") or nil
        elseif source == "BlueprintSteamID64" then
            return fstring(ps.BlueprintSteamID64)
        else
            local p = ps:GetPawn()
            if not valid(p) then return nil end
            return fstring(p.UniqueNetIDSpecfic)
        end
    end)
    return ok and v or nil
end
local function idOf(ps)
    for _, s in ipairs(SOURCES) do
        local v = readId(ps, s)
        if type(v) == "string" and #v == 17 and v:find(ID_PATTERN) then return v, s end
    end
    return nil
end
local function allPs()
    local out = {}
    local ok, list = pcall(FindAllOf, PS_CLASS)
    if ok and type(list) == "table" then for _, ps in ipairs(list) do if valid(ps) then out[#out + 1] = ps end end end
    return out
end
local function localPs()
    local p = pc()
    if not p then return nil end
    local ok, ps = pcall(function() return p.PlayerState end)
    return ok and valid(ps) and ps or nil
end
-- The other player's state: a live player state that isn't the local controller's.
local function remotePs()
    local mine = localPs()
    local mineName = mine and mine:GetFullName() or ""
    for _, ps in ipairs(allPs()) do
        local okN, n = pcall(function() return ps:GetFullName() end)
        if okN and n ~= mineName and not n:find("Default__", 1, true) then return ps end
    end
    return nil
end
local function volumeOf(ps)
    local ok, v = pcall(function() return ps.VolumeOfPlayer end)
    return ok and type(v) == "number" and v or nil
end
local function probe(label, ps)
    for _, s in ipairs(SOURCES) do
        local v = readId(ps, s)
        local isValid = type(v) == "string" and #v == 17 and v:find(ID_PATTERN) ~= nil
        local shape = v == nil and "unreadable" or (isValid and "steamid64" or (v == "" and "empty" or ("other len=" .. #v)))
        say("PROBE %s source=%s valid=%s shape=%s tail=%s", label, s, tostring(isValid), shape, isValid and tail(v) or "-")
    end
end

-- ---------------------------------------------------------------- the store file
local function storeBytes()
    local f = io.open(STORE, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end
local function storeVolume(id)
    local text = storeBytes()
    if not text then return nil, "no volumes.json" end
    if not json then return nil, "no json reader" end
    local doc, err = json.decode(text, { maxBytes = 262144, maxValues = 8192 })
    if type(doc) ~= "table" then return nil, "unreadable: " .. tostring(err) end
    local e = type(doc.players) == "table" and doc.players[id] or nil
    if type(e) ~= "table" or type(e.v) ~= "number" then return nil, "no entry for " .. tail(id) end
    return e.v
end
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end

-- ---------------------------------------------------------------- the driven row
local function rowClass()
    local h = found(HELPERS)
    if not h then return nil end
    local ok, cls = pcall(function() return h:GetAsset({ PackageName = FName(ROW_PKG), AssetName = FName(ROW_ASSET) }) end)
    return ok and valid(cls) and cls or nil
end
-- One slider change on a fresh row for ps: what the game runs when the user drags that player's slider.
local function driveRow(ps, value)
    local cls, wbl, p, w = rowClass(), found(WBL), pc(), world()
    if not (cls and wbl and p and w) then return false, "no row class, widget library, controller or world" end
    local okC, row = pcall(function() return wbl:Create(w, cls, p) end)
    if not okC or not valid(row) then return false, "Create: " .. tostring(row) end
    local okS, errS = pcall(function()
        row.PlayerStateHardRef = ps
        row["As BP NNFirst Person Player State"] = ps
    end)
    if not okS then return false, "setting the row's player state: " .. tostring(errS) end
    pcall(function() local c = ps:GetPawn() if valid(c) then row.Character = c end end) -- the handler's voice lookup
    local okE, errE = pcall(function() row[ROW_EVENT](row, value) end)
    if not okE then return false, "the bound event: " .. tostring(errE) end
    return true
end

-- ---------------------------------------------------------------- steps and key requests
local seq = 0
local function request(cmd)
    seq = seq + 1
    local f = io.open(REQ, "w"); f:write(seq .. " " .. cmd); f:close()
    local mine = seq
    return function()
        local d = io.open(DONE, "r")
        if not d then return false end
        local s = d:read("*a"); d:close()
        return tonumber(s) == mine
    end
end
local function after(sec) local t = os.clock() + sec return function() return os.clock() >= t end end

local steps = {}
local function step(name, fn) steps[#steps + 1] = { name = name, fn = fn } end

pcall(RegisterLoadMapPostHook, function() S.loads = S.loads + 1 end)

local function waitWorld(phase, mapPath, timeout)
    step(phase .. ": world", function()
        return function()
            if worldName():find(mapPath .. ".", 1, true) then say("WORLD %s %s", phase, worldName():match("/Game/[^ ]+") or "?") return true end
            return false
        end, timeout, phase .. " world " .. mapPath
    end)
end
-- Opens mapPath?listen and waits for that world from a NEW map load (the same map opened again counts).
local function travelTo(phase, mapPath, timeout)
    step(phase .. ": travel", function()
        local before = S.loads
        say("TRAVEL %s OpenLevel %s?listen", phase, mapPath)
        found(GSL):OpenLevel(pc(), FName(mapPath), true, "listen")
        return function()
            if S.loads > before and worldName():find(mapPath .. ".", 1, true) then
                say("WORLD %s %s (load %d)", phase, worldName():match("/Game/[^ ]+") or "?", S.loads)
                return true
            end
            return false
        end, timeout, phase .. " world " .. mapPath
    end)
end
local function touchdown(phase)
    step(phase .. ": touchdown", function()
        say("TOUCHDOWN %s requesting Enter", phase)
        local done, t = request("key ENTER"), os.clock() + 20
        return function() return done() or os.clock() > t end, 25, "touchdown key"
    end)
end
local function waitPawn(phase, timeout)
    step(phase .. ": pawn", function()
        local since
        return function()
            if pawn() then since = since or os.clock() return os.clock() - since >= 3 end
            return false
        end, timeout, phase .. " local character"
    end)
end
local function settle(phase, sec) step(phase .. ": settle", function() return after(sec), sec + 2, "settle" end) end

-- Waits for ps (a getter) to have a valid ID, then for its VolumeOfPlayer to read TARGET within `within` s.
local function expectRestored(phase, getPs, within, idTimeout)
    local st = {}
    step(phase .. ": id", function()
        return function()
            local ps = getPs()
            local id = ps and idOf(ps)
            if id then st.id, st.t0 = id, os.clock() return true end
            return false
        end, idTimeout, phase .. " a valid Steam ID"
    end)
    step(phase .. ": restored", function()
        if not st.id then check(false, "RESTORE %s no player state with a valid ID", phase) return end
        return function()
            local ps = getPs()
            local v = ps and volumeOf(ps)
            local t = os.clock() - st.t0
            if v and math.abs(v - TARGET) <= EPS then
                check(true, "RESTORE %s VolumeOfPlayer=%s for %s %.1f s after its ID was valid (no input)", phase, fmtVol(v), tail(st.id), t)
                return true
            end
            if t > within then
                check(false, "RESTORE %s VolumeOfPlayer=%s for %s after %.1f s (want %.2f within %.0f s)", phase, fmtVol(v), tail(st.id), t, TARGET, within)
                return true
            end
            return false
        end, within + 5, phase .. " restore"
    end)
end

-- A driven row for ps (a getter) at TARGET, then the store must hold its ID at TARGET within 4 s; logs the bytes.
local function record(phase, getPs)
    local st = {}
    step(phase .. ": row", function()
        local ps = getPs()
        st.id = ps and idOf(ps)
        if not check(st.id ~= nil, "ROWID %s the player state has a valid ID (%s)", phase, tail(st.id)) then return end
        local ok, why = driveRow(ps, TARGET)
        check(ok, "ROW %s slider event called with %.2f%s", phase, TARGET, ok and "" or (": " .. tostring(why)))
        check(math.abs((volumeOf(ps) or -1) - TARGET) <= EPS, "GAMEVOL %s the game set VolumeOfPlayer=%s", phase, fmtVol(volumeOf(ps)))
        return after(4), 6, "the debounce"
    end)
    step(phase .. ": stored", function()
        if not st.id then return end
        local v, why = storeVolume(st.id)
        check(v and math.abs(v - TARGET) <= EPS, "STORED %s volumes.json holds %s at %s%s", phase, tail(st.id), fmtVol(v), v and "" or (" (" .. tostring(why) .. ")"))
        local b = storeBytes()
        S.bytes = b
        if b then say("STOREHEX %s %s", phase, hex(b)) end
    end)
end

-- ---------------------------------------------------------------- runner (game thread, every 250 ms)
local idx, waiting, busy, finished = 0, nil, false, false
local function finish()
    finished = true
    say("END result=%s checks=%d failures=%d", (S.failures == 0 and S.checks > 0) and "PASS" or "FAIL", S.checks, S.failures)
end
local function tick()
    if busy or finished then return end
    busy = true
    local ok, err = pcall(function()
        if waiting then
            if not waiting.pred() then
                if os.clock() <= waiting.deadline then return end
                check(false, "TIMEOUT %s", waiting.what)
            end
            waiting = nil
        end
        idx = idx + 1
        local s = steps[idx]
        if not s then finish() return end
        local pred, timeout, what = s.fn()
        if pred then waiting = { pred = pred, deadline = os.clock() + (timeout or 10), what = what or s.name } end
    end)
    if not ok then
        check(false, "STEP '%s' threw: %s", steps[idx] and steps[idx].name or "?", tostring(err))
        waiting = nil
    end
    busy = false
end

-- ---------------------------------------------------------------- scenarios
local function buildVmA()
    waitWorld("menu", MENU_MAP, 120)
    settle("menu", 3)
    step("bad-store", function()
        check(storeBytes() == nil, "BADSTORE volumes.json is gone (the mod moved the malformed one aside at load)")
    end)
    travelTo("match", MATCH_MAP, 150)
    touchdown("match")
    waitPawn("match", 90)
    settle("match", 3)
    step("probe: id", function()
        return function() local ps = localPs() return ps ~= nil and idOf(ps) ~= nil end, 60, "the local player state's valid ID"
    end)
    step("probe", function()
        local ps = localPs()
        check(ps ~= nil, "PROBED the local player state")
        if ps then probe("local", ps) end
        say("PLAYERSTATES %d", #allPs())
    end)
    step("idle", function() say("IDLE 30 s without input") return after(30), 35, "idle" end)
    step("idle: check", function()
        check(storeBytes() == nil, "IDLE volumes.json still absent after 30 s without input")
    end)
    record("record", localPs)
    step("record: quiet", function() return after(5), 7, "quiet" end)
    step("record: unchanged", function()
        local b = storeBytes()
        check(S.bytes ~= nil and b == S.bytes, "QUIET volumes.json unchanged 5 s after the change, without input")
    end)
end

local function buildVmB()
    waitWorld("menu", MENU_MAP, 120)
    settle("menu", 3)
    step("seeded", function()
        S.bytes = storeBytes()
        local n = 0
        if S.bytes and json then
            local doc = json.decode(S.bytes, { maxBytes = 262144, maxValues = 8192 })
            if type(doc) == "table" and type(doc.players) == "table" then for _ in pairs(doc.players) do n = n + 1 end end
        end
        check(n > 0, "SEEDED volumes.json holds %d player(s) from vm-a", n)
    end)
    travelTo("match1", MATCH_MAP, 150)
    expectRestored("match1", localPs, 3, 60)
    settle("match1", 5)
    travelTo("match2", MATCH_MAP, 150)
    expectRestored("match2", localPs, 3, 60)
    step("no write", function()
        check(S.bytes ~= nil and storeBytes() == S.bytes, "NOWRITE volumes.json unchanged through vm-b (no slider input)")
    end)
end

local function waitRemote(phase, timeout)
    step(phase .. ": the other player", function()
        return function() local ps = remotePs() return ps ~= nil and idOf(ps) ~= nil end, timeout, phase .. " the other player's state with a valid ID"
    end)
end

local function buildPairRecord()
    step("pair: remote probe", function()
        -- Before any valid ID: what every source shows for the other player, as soon as their state is here.
        return function()
            local ps = remotePs()
            if not ps then return false end
            probe("remote-first", ps)
            return true
        end, 600, "the other player's state"
    end)
    waitRemote("pair", 120)
    step("pair: probe", function()
        local ps = remotePs()
        if ps then probe("remote", ps) end
        local _, source = idOf(ps)
        say("REMOTEID source=%s", tostring(source))
    end)
    record("pair", remotePs)
end

local function buildPairRestore()
    expectRestored("pair", remotePs, 3, 600)
    settle("pair later", 20)
    step("pair: still", function()
        local ps = remotePs()
        local v = ps and volumeOf(ps)
        check(v and math.abs(v - TARGET) <= EPS, "STILL pair the other player's VolumeOfPlayer=%s 20 s later", fmtVol(v))
    end)
end

-- The VM side: no VolumeMemory there; every player state's VolumeOfPlayer, every 10 s, for up to 5 minutes (the
-- session usually ends first and pair.ps1 closes the game before END; check.ps1 judges the VOLUMES lines).
local function buildPairClient()
    for k = 1, 30 do
        step("client: sample " .. k, function()
            local vols = {}
            for _, ps in ipairs(allPs()) do
                local okN, n = pcall(function() return ps:GetFullName() end)
                if okN and not n:find("Default__", 1, true) then vols[#vols + 1] = fmtVol(volumeOf(ps)) end
            end
            say("VOLUMES n=%d %s", #vols, table.concat(vols, ","))
            S.checks = S.checks + 1
            return after(10), 12, "sample gap"
        end)
    end
end

local build = ({ ["vm-a"] = buildVmA, ["vm-b"] = buildVmB, ["pair-record"] = buildPairRecord,
    ["pair-restore"] = buildPairRestore, ["pair-client"] = buildPairClient })[SCENARIO]
if not build then
    say("END result=FAIL checks=0 failures=1 reason=unknown-scenario %s", SCENARIO)
    return
end
build()
-- A game-thread loop (never LoopAsync + ExecuteInGameThread: the pinned UE4SS can lose those callbacks).
local runner
local okL, res = pcall(LoopInGameThreadWithDelay, 250, function()
    tick()
    if finished and runner then pcall(CancelDelayedAction, runner); runner = nil end
end)
if okL then runner = res else say("END result=FAIL checks=0 failures=1 reason=loop %s", tostring(res)) end
say("LOADED %d steps", #steps)
