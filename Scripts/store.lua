-- VolumeMemory's store: the remembered volume per Steam ID, kept in Mods/VolumeMemory/volumes.json. Free of UE4SS
-- globals so it can be unit-tested (test/unit/store_test.lua). All file access goes through an injected fs adapter
-- that takes only the fixed file names below (never a name built from a player's ID or name):
--   fs.read(name, cap)   -> text | nil, "missing" | reason (more than cap bytes is a reason, not a cut text)
--   fs.write(name, text) -> true | nil, reason
--   fs.rename(from, to)  -> true | nil, reason
--   fs.remove(name)      -> true | nil, reason
--   fs.exists(name)      -> boolean
-- and a log { info, warn } taking format strings.
--
-- Everything read is untrusted: the file (anyone can edit it), and through the hook another player's ID and name.
--   * An ID is accepted only as a string of 17 digits starting 7656119 (a SteamID64); anything else is ignored.
--   * A volume is clamped to the slider's range [0, 5] whenever it is read (file or hook).
--   * A name is reference only: control characters and broken UTF-8 become '?', and it is cut to 64 bytes.
--   * At most 1,000 players; a new one past that drops the entries with the oldest `changed` time first.
--   * The file is read with a 256 KiB cap and the strict JSON reader; a malformed, oversized or wrong-shape file is
--     renamed to volumes.bad-<yyyyMMdd-HHmmss>.json with one WARN, and the store starts empty.
--   * Writes only after a change (set), debounced: due DEBOUNCE_S seconds after the last change, or flushed at once.
--     Atomic: volumes.json.tmp written and read back, the old file renamed to volumes.json.bak, the .tmp renamed into
--     place, the .bak removed. A missing volumes.json with a .bak beside it (a write cut between the renames) is
--     restored from the .bak.
-- File shape: {"version":1,"players":{"<id>":{"v":0.3,"name":"Friend","changed":1795400000}}}
local json = require("json")

local M = {}

M.FILE, M.TMP, M.BAK = "volumes.json", "volumes.json.tmp", "volumes.json.bak"
M.VERSION = 1
M.MAX_BYTES = 262144
M.MAX_PLAYERS = 1000
M.MAX_NAME = 64
M.MIN_V, M.MAX_V = 0.0, 5.0
M.DEBOUNCE_S = 2
M.ID_PATTERN = "^7656119%d%d%d%d%d%d%d%d%d%d$"
-- 1,000 players are about 4,000 JSON values; the depth is 3 (root, players, entry).
M.CAPS = { maxBytes = M.MAX_BYTES, maxDepth = 4, maxValues = 8192, maxString = 1024 }

function M.validId(id) return type(id) == "string" and #id == 17 and id:find(M.ID_PATTERN) ~= nil end

-- -> a number in [0, 5], or nil for anything that isn't a number (NaN included).
function M.clamp(v)
    if type(v) ~= "number" or v ~= v then return nil end
    if v < M.MIN_V then return M.MIN_V end
    if v > M.MAX_V then return M.MAX_V end
    return v + 0.0
end

-- Four decimals are plenty for a slider and keep the file readable (the slider's float32 0.3 is 0.30000001192...).
local function round4(v) return math.floor(v * 10000 + 0.5) / 10000 end

-- A name for reference: valid UTF-8 only (a bad byte or a control character becomes '?'), at most MAX_NAME bytes,
-- never cut inside a character. Not a string -> "".
function M.cleanName(s)
    if type(s) ~= "string" then return "" end
    local out, n, i, len = {}, 0, 1, #s
    while i <= len do
        local c = s:byte(i)
        local piece, step = "?", 1
        if c < 0x80 then
            if c >= 0x20 and c ~= 0x7F then piece = string.char(c) end
        else
            local need, lo, hi
            if c >= 0xC2 and c <= 0xDF then need, lo, hi = 1, 0x80, 0xBF
            elseif c == 0xE0 then need, lo, hi = 2, 0xA0, 0xBF
            elseif c == 0xED then need, lo, hi = 2, 0x80, 0x9F
            elseif c >= 0xE1 and c <= 0xEF then need, lo, hi = 2, 0x80, 0xBF
            elseif c == 0xF0 then need, lo, hi = 3, 0x90, 0xBF
            elseif c >= 0xF1 and c <= 0xF3 then need, lo, hi = 3, 0x80, 0xBF
            elseif c == 0xF4 then need, lo, hi = 3, 0x80, 0x8F
            end
            if need then
                local c2, good = s:byte(i + 1), true
                if not c2 or c2 < lo or c2 > hi then good = false end
                for k = 2, need do
                    local ck = s:byte(i + k)
                    if not ck or ck < 0x80 or ck > 0xBF then good = false end
                end
                if good then piece, step = s:sub(i, i + need), need + 1 end
            end
        end
        if n + #piece > M.MAX_NAME then break end
        out[#out + 1] = piece
        n = n + #piece
        i = i + step
    end
    return table.concat(out)
end

local function short(s, n)
    s = tostring(s):gsub("[%c]", " ")
    if #s > n then s = s:sub(1, n) .. "..." end
    return s
end

local function isObject(t) return type(t) == "table" and t ~= json.null and not json.isArray(t) end

-- The decoded file -> { id -> entry }, count, skipped | nil, problem (a wrong shape).
local function parse(doc)
    if not isObject(doc) then return nil, "the top level is not an object" end
    if doc.version ~= M.VERSION then return nil, "version is not " .. M.VERSION end
    if not isObject(doc.players) then return nil, "players is not an object" end
    local players, count, skipped = {}, 0, 0
    for id, e in pairs(doc.players) do
        if M.validId(id) and isObject(e) and type(e.v) == "number" then
            local changed = (math.type(e.changed) == "integer" and e.changed >= 0) and e.changed or 0
            players[id] = { v = round4(M.clamp(e.v)), name = M.cleanName(e.name), changed = changed }
            count = count + 1
        else
            skipped = skipped + 1
        end
    end
    return players, count, skipped
end

-- Ids ordered oldest `changed` first (ties: the smaller id first, so the order is stable).
local function oldestFirst(players)
    local ids = {}
    for id in pairs(players) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b)
        local ca, cb = players[a].changed, players[b].changed
        if ca ~= cb then return ca < cb end
        return a < b
    end)
    return ids
end

function M.new(fs, log, opts)
    opts = opts or {}
    local time = opts.time or os.time
    local stamp = opts.stamp or function() return os.date("%Y%m%d-%H%M%S") end
    local self = { players = {}, count = 0, dirty = false, lastChange = nil, writes = 0, validId = M.validId, clamp = M.clamp }
    local warned = {}
    local function warnOnce(key, fmt, ...)
        if warned[key] then return end
        warned[key] = true
        log.warn(fmt, ...)
    end

    -- The unusable file goes aside under a fresh name (one WARN), and the store starts empty.
    local function moveAside(from, reason)
        self.players, self.count = {}, 0
        local base = "volumes.bad-" .. tostring(stamp()):gsub("[^%d%-]", "")
        local name = base .. ".json"
        for k = 2, 9 do
            if not fs.exists(name) then break end
            name = base .. "-" .. k .. ".json"
        end
        local okR, why = fs.rename(from, name)
        if okR then
            log.warn("store: %s is unusable (%s); moved it to %s and started with no remembered volumes", from, short(reason, 120), name)
        else
            log.warn("store: %s is unusable (%s) and could not be moved aside (%s); started with no remembered volumes, and the next save replaces it",
                from, short(reason, 120), short(why, 80))
        end
        return 0, "bad"
    end

    -- Reads the file. -> number of players, "ok" | "missing" | "bad"
    function self.load()
        self.players, self.count, self.dirty, self.lastChange = {}, 0, false, nil
        local from = M.FILE
        local text, why = fs.read(M.FILE, M.MAX_BYTES)
        if why == "missing" then
            local btext = fs.read(M.BAK, M.MAX_BYTES)
            if not btext then return 0, "missing" end
            local okR = fs.rename(M.BAK, M.FILE)
            if not okR then from = M.BAK end
            log.info("store: %s was missing; restored it from %s%s", M.FILE, M.BAK, okR and "" or " (the rename failed; read the .bak)")
            text, why = btext, nil
        end
        if not text then return moveAside(from, why) end
        local doc, err = json.decode(text, M.CAPS)
        if doc == nil then return moveAside(from, err) end
        local players, count, skipped = parse(doc)
        if not players then return moveAside(from, count) end
        self.players, self.count = players, count
        if count > M.MAX_PLAYERS then
            local ids = oldestFirst(players)
            for k = 1, count - M.MAX_PLAYERS do players[ids[k]] = nil end
            self.count = M.MAX_PLAYERS
            log.info("store: %d players in %s; kept the %d changed most recently", count, M.FILE, M.MAX_PLAYERS)
        end
        if skipped > 0 then log.info("store: ignored %d entr%s of %s without a valid Steam ID or volume", skipped, skipped == 1 and "y" or "ies", M.FILE) end
        return self.count, "ok"
    end

    function self.get(id)
        local e = self.players[id]
        return e and e.v or nil
    end

    -- A slider change. t: the caller's clock (seconds) for the debounce. -> true | false, reason
    function self.set(id, v, name, t)
        if not M.validId(id) then return false, "not a Steam ID" end
        v = M.clamp(v)
        if v == nil then return false, "not a number" end
        local e = self.players[id]
        if not e then
            if self.count >= M.MAX_PLAYERS then
                local ids = oldestFirst(self.players)
                for k = 1, self.count - M.MAX_PLAYERS + 1 do self.players[ids[k]] = nil end
                self.count = M.MAX_PLAYERS - 1
            end
            e = {}
            self.players[id] = e
            self.count = self.count + 1
        end
        e.v, e.name, e.changed = round4(v), M.cleanName(name), math.floor(time())
        self.dirty, self.lastChange = true, t
        return true
    end

    function self.due(t)
        return self.dirty and type(t) == "number" and type(self.lastChange) == "number" and t - self.lastChange >= M.DEBOUNCE_S
    end

    local function save()
        local players, orders = {}, {}
        for id, e in pairs(self.players) do
            local o = { v = e.v, name = e.name, changed = e.changed }
            orders[o] = { "v", "name", "changed" }
            players[id] = o
        end
        local root = { version = M.VERSION, players = players }
        orders[root] = { "version", "players" }
        local text, why = json.encode(root, orders)
        if not text then return nil, "encode: " .. tostring(why) end
        if #text > M.MAX_BYTES then return nil, "the file would be " .. #text .. " bytes" end
        local okW, werr = fs.write(M.TMP, text)
        if not okW then fs.remove(M.TMP) return nil, "write " .. M.TMP .. ": " .. tostring(werr) end
        if fs.read(M.TMP, M.MAX_BYTES) ~= text then fs.remove(M.TMP) return nil, M.TMP .. " reads back differently" end
        local had = fs.exists(M.FILE)
        if had then
            fs.remove(M.BAK) -- a stale .bak from a cut write; the file is newer
            local okB, berr = fs.rename(M.FILE, M.BAK)
            if not okB then fs.remove(M.TMP) return nil, "rename to .bak: " .. tostring(berr) end
        end
        local okT, terr = fs.rename(M.TMP, M.FILE)
        if not okT then
            if had then fs.rename(M.BAK, M.FILE) end
            fs.remove(M.TMP)
            return nil, "rename .tmp: " .. tostring(terr)
        end
        if had then fs.remove(M.BAK) end
        return #text
    end

    -- Writes when there is a change to write. t: the clock, so a failed write is retried a debounce later.
    -- -> bytes written | 0 (nothing to write) | nil, reason
    function self.flush(t)
        if not self.dirty then return 0 end
        local n, why = save()
        if not n then
            if type(t) == "number" then self.lastChange = t end
            warnOnce("save:" .. tostring(why):sub(1, 40), "store: could not save %s (%s); will retry", M.FILE, short(why, 120))
            return nil, why
        end
        self.dirty = false
        self.writes = self.writes + 1
        return n
    end

    return self
end

return M
