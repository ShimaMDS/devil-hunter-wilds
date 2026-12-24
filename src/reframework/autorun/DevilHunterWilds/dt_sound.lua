-- Devil Hunter - Wilds: Devil Trigger sounds (docs\spec-b5-1-level1.md section 4). Plays DMC5's DT on / off (and, when the
-- extraction found them) cues through the same audio backend as announcer.lua (the state comes from
-- announcer.new, the loading and playing are its helpers). Files: data\DevilHunterWilds\sound\dt\<set>\<name>.flac, listed in
-- sound\dt\dt.json as { "sets": { "vergil": { "on": "vergil/on.flac", ... } } }. Loaded on first use. One DT sound at a time.

local announcer = require("DevilHunterWilds.announcer")

local M = {}

M.NAMES = { "vergil", "dante", "nero", "off" }
M.CUES = { "on", "off" }                  -- DMC5 has no ready / empty cue: those events play nothing
M.DIR = "dt/"                               -- under announcer.BASE (reframework\data\DevilHunterWilds\sound\)
M.MANIFEST = "DevilHunterWilds/sound/dt/dt.json"
-- `off` is not played when DT ends because of a scene change
M.QUIET_CAUSES = { quest = true, hunter = true }

-- api: as announcer.new (nil = the real backend)
function M.new(api)
    local d = announcer.new(api)
    d.set, d.volume = "off", 80
    d.data, d.loaded_set, d.err = nil, nil, ""
    d.files = {}                              -- cue name -> path under announcer.BASE, for the loaded set
    return d
end

-- dt.json as a table (json.load_file, path relative to reframework\data\)
function M.load_manifest(d, loader)
    local f = loader or (json and json.load_file)
    local ok, t = false, nil
    if f then ok, t = pcall(f, M.MANIFEST) end
    if ok and type(t) == "table" and type(t.sets) == "table" then d.data = t.sets; return true end
    d.data = nil
    return false
end

-- Apply the settings: cheap every frame. Nothing is loaded until the first event (or the menu's test) needs it.
function M.configure(d, set, volume)
    if volume ~= d.volume then
        d.volume = volume
        if d.vol then
            local v = announcer.backend_vol(d, volume)
            for n in pairs(d.loaded) do pcall(d.vol, n, v) end
        end
    end
    if set ~= d.set then
        d.set = set
        announcer.unload_all(d)
        d.loaded_set = nil
    end
end

-- load the chosen set's files (once per choice, also when it failed: no retry every frame)
local function ensure(d)
    -- (0.2.4) a set that loaded nothing (no sound device yet) is tried again, at most every announcer.RETRY_S
    if d.loaded_set == d.set and (d.nloaded > 0 or os.clock() < (d.retry_t or 0)) then return d.nloaded > 0 end
    d.loaded_set, d.retry_t = d.set, os.clock() + announcer.RETRY_S
    local files = d.files
    for k in pairs(files) do files[k] = nil end
    d.err = ""
    if d.set == "off" or not d.load then return false end
    if not d.data and not M.load_manifest(d) then d.err = "dt.json missing or unreadable (using <set>/<cue>.flac)" end
    local set = d.data and d.data[d.set]
    local n = 0
    for i = 1, #M.CUES do
        local cue = M.CUES[i]
        local rel = type(set) == "table" and set[cue] or (not d.data and (d.set .. "/" .. cue .. ".flac")) or nil
        if rel then
            local name = announcer.load_file(d, M.DIR .. rel)
            if name then files[cue] = M.DIR .. rel; n = n + 1 end
        end
    end
    if n == 0 then d.err = "no Devil Trigger sound could be loaded for " .. d.set .. (d.load_err and (": " .. tostring(d.load_err)) or "") end
    return n > 0
end

-- play one cue by name; true if a sound started
function M.play(d, cue)
    if d.set == "off" or not ensure(d) then return false end
    local path = d.files[cue]
    return path ~= nil and announcer.play_path(d, path) == true
end

-- kind = "dt_on" | "dt_off" | "dt_ready" | "dt_empty" (devil_trigger.lua); cause for dt_off
function M.on_event(d, kind, cause)
    if d.set == "off" then return false end
    if kind == "dt_on" then return M.play(d, "on")
    elseif kind == "dt_off" then
        if M.QUIET_CAUSES[cause] then return false end
        return M.play(d, "off")
    end
    return false
end

return M
