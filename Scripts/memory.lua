-- VolumeMemory's logic, free of UE4SS globals so it can be unit-tested (test/unit/memory_test.lua). main.lua hands it a
-- game adapter (every call may fail; the logic guards each one):
--   game.playerStates()        -> the live BP_NNFirstPersonPlayerState_C list, found again on every call
--   game.readId(ps, source)    -> the raw text of one ID source (M.SOURCES), or nil
--   game.nameOf(ps)            -> the player's name, or nil
--   game.volumeOf(ps)          -> VolumeOfPlayer (a number), or nil
--   game.setVolume(ps, v)      -> true | false, reason (the game's own SetPlayerVolume)
--   game.ensureHook(onSlider)  -> hooks the pause menu slider's change event once per function address
--   game.now()                 -> a clock in seconds
-- the store (store.lua) and a log { info, warn }.
--
-- What it does:
--   onSlider(ps, value): the user moved a player's slider (the slider's bound event, never SetPlayerVolume, which the
--     game's 1 s heartbeat also calls): remember the clamped value under that player's Steam ID.
--   tick(now), once a second on the game thread: ask the adapter to hook the slider (it loads the row class); for each
--     live player state with a valid Steam ID and a remembered volume, call SetPlayerVolume when VolumeOfPlayer differs by more than EPS;
--     write the store once DEBOUNCE_S have passed since the last change.
--   onMap(): flush a pending change (the LoadMap post-hook) and start the per-map log counters again.
-- Nothing is kept between calls but IDs and numbers: never a UObject.
local M = {}

M.EPS = 0.001
-- The ID sources, in the order tried. Each must give a valid SteamID64 (store.validId); never a name.
M.SOURCES = { "SteamID64", "BlueprintSteamID64", "UniqueNetIDSpecfic" }

-- In the log, only the last four digits of an ID.
function M.mask(id) return type(id) == "string" and ("..." .. id:sub(-4)) or "?" end

function M.new(game, store, log)
    local self = { sourcesSeen = {}, restored = {}, ticks = 0 }
    local warned = {}
    function self.warnOnce(key, fmt, ...)
        if warned[key] then return end
        warned[key] = true
        log.warn(fmt, ...)
    end

    -- -> id, source | nil (no source gives a valid SteamID64 yet: the caller tries again next tick)
    function self.idOf(ps)
        for _, source in ipairs(M.SOURCES) do
            local ok, raw = pcall(game.readId, ps, source)
            if not ok then
                self.warnOnce("id:" .. source, "reading %s failed: %s", source, tostring(raw))
            elseif store.validId(raw) then
                if not self.sourcesSeen[source] then
                    self.sourcesSeen[source] = true
                    log.info("ID source=%s", source)
                end
                return raw, source
            end
        end
        return nil
    end

    -- The slider's bound event (the user's change). -> true when remembered
    function self.onSlider(ps, value)
        local v = store.clamp(value)
        if v == nil then
            self.warnOnce("slider-value", "a slider change without a usable value (%s); not remembered", type(value))
            return false
        end
        local id = self.idOf(ps)
        if not id then
            self.warnOnce("slider-id", "a slider change for a player without a valid Steam ID; not remembered")
            return false
        end
        local okN, name = pcall(game.nameOf, ps)
        local okT, now = pcall(game.now)
        local okS, why = store.set(id, v, okN and name or nil, okT and now or nil)
        if not okS then self.warnOnce("slider-set", "could not remember a slider change: %s", tostring(why)) end
        return okS
    end

    local function restoreOne(ps)
        local id = self.idOf(ps)
        if not id then return end
        local v = store.get(id)
        if v == nil then return end
        local okV, cur = pcall(game.volumeOf, ps)
        if not okV or type(cur) ~= "number" then
            self.warnOnce("volume-read", "could not read VolumeOfPlayer: %s", okV and type(cur) or tostring(cur))
            return
        end
        if math.abs(cur - v) <= M.EPS then return end
        local okC, okSet, why = pcall(game.setVolume, ps, v)
        if not okC or not okSet then
            self.warnOnce("volume-set", "SetPlayerVolume failed: %s", tostring(okC and why or okSet))
            return
        end
        local n = (self.restored[id] or 0) + 1
        self.restored[id] = n
        if n == 1 then log.info("RESTORED player=%s from=%.2f to=%.2f", M.mask(id), cur, v) end
    end

    local function flush(now, why)
        local n = store.flush(now)
        if n and n > 0 then log.info("SAVED players=%d bytes=%d (%s)", store.count, n, why) end
    end

    function self.tick(now)
        self.ticks = self.ticks + 1
        local okH, errH = pcall(game.ensureHook, self.onSlider)
        if not okH then self.warnOnce("hook", "hooking the volume slider failed: %s", tostring(errH)) end
        local okL, list = pcall(game.playerStates)
        if not okL then
            self.warnOnce("players", "listing the player states failed: %s", tostring(list))
        elseif type(list) == "table" then
            for _, ps in ipairs(list) do
                local okR, err = pcall(restoreOne, ps)
                if not okR then self.warnOnce("restore", "restore: %s", tostring(err)) end
            end
        end
        if store.due(now) then flush(now, "debounced") end
    end

    function self.onMap()
        flush(game.now(), "map change") -- the clock, so a failed save is retried a debounce later, not every tick
        self.restored = {}
    end

    return self
end

return M
