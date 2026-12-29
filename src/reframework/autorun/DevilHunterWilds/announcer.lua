-- Devil Hunter - Wilds: rank-up / rank-drop voices through our plugin DevilHunterWildsAudio.dll (the dhw_audio table),
-- falling back to the ReframeworkAudio globals (loadAudio / playAudio / setVolume) only if dhw_audio is missing.
-- One sound at a time: a new one replaces the old, nothing is queued.
-- Files (FLAC) and lists come from data\DevilHunterWilds\sound\announcers.json (staged by tools\stage_assets.ps1).

local M = {}

M.RANKS = { "D", "C", "B", "A", "S", "SS", "SSS" }  -- interface rank 1..7
M.BASE = "reframework/data/DevilHunterWilds/sound/"
M.NAMES = { "off", "default", "dante", "nico", "morrison" }

-- Which drop lines answer a drop from rank (5 = S, 6 = SS, 7 = SSS); indexes into the announcer's "drop" list
-- (nil = any line). DMC5 (live run 2026-12-13, .claude\dmc5-analysis\live\live.md): RankDownVoiceID is random among
-- its three voice slots whatever the rank hit at (S: 2,1,0,2,1; SS: 0,1,1,2; SSS: 1,2,1,1,2,2), and the user heard
-- the lines rotate. So every announcer plays any of its drop lines on a hit at S+. The old per-rank map (Dante S =
-- drop_3/4, SS = 1/2, SSS = 5/6; Morrison by event id order) is gone.
M.DROP_MAP = {}

-- Backends. Preferred: our own plugin (DevilHunterWildsAudio.dll, global table dhw_audio: names play at the same time,
-- volume 0..1, real stop). Fallback only when dhw_audio is missing: the old ReframeworkAudio globals (volume 0..128, no
-- real stop). Tests inject either through api: { native = true, load = ..., play = ... } or the legacy shape.
local logged_backend = false
local function log_backend(what)
    if logged_backend then return end
    logged_backend = true
    local ok = pcall(function() log.info("[DevilHunterWilds] announcer audio backend: " .. what) end)
    if not ok then print("[DevilHunterWilds] announcer audio backend: " .. what) end
end

local function native_api()
    local d = dhw_audio
    return {
        native = true,
        load = d.load, play = d.play, vol = d.set_volume, del = d.unload, stop = d.stop,
    }
end

function M.new(api)
    if api == nil then
        if type(dhw_audio) == "table" and dhw_audio.load then
            api = native_api()
            log_backend("dhw_audio (DevilHunterWildsAudio.dll)")
        else
            api = {}
            log_backend(loadAudio and "ReframeworkAudio (fallback: dhw_audio missing)" or "none (no audio plugin found)")
        end
    end
    local native = api.native == true
    return {
        native = native,
        load = api.load or (not native and loadAudio) or nil, play = api.play or (not native and playAudio) or nil,
        vol = api.vol or (not native and setVolume) or nil, del = api.del or (not native and deleteAudio) or nil,
        rand = api.rand or math.random,
        stop = api.stop or (not native and pauseAudio) or nil, seek = api.seek or (not native and seekAudio) or nil,
        data = nil, name = "off", tried = nil, loaded = {}, nloaded = 0, volume = 100, drop_lines = true,
        played = 0, last = "", err = "", pending_name = nil,
    }
end

-- announcers.json as a table (json.load_file, path relative to reframework\data\)
function M.load_manifest(a, loader)
    local ok, t = pcall(loader or json.load_file, "DevilHunterWilds/sound/announcers.json")
    if ok and type(t) == "table" then a.data = t; a.err = ""; return true end
    a.data = nil
    a.err = "announcers.json missing or unreadable"
    return false
end

local function vol128(v)
    local n = math.floor(v * 1.28 + 0.5)
    if n < 0 then n = 0 elseif n > 128 then n = 128 end
    return n
end

-- the volume setting 0..100 in the backend's unit: 0..1 for dhw_audio, 0..128 for ReframeworkAudio
local function backend_vol(a, v)
    if a.native then
        local n = v / 100
        if n < 0 then n = 0 elseif n > 1 then n = 1 end
        return n
    end
    return vol128(v)
end

local function unload_all(a)
    for name in pairs(a.loaded) do
        if a.del then pcall(a.del, name) end
        a.loaded[name] = nil
    end
    a.nloaded = 0
    a.current = nil
end

local function load_file(a, path)
    local name = "dhw/" .. path
    if a.loaded[name] then return name end
    local ok, res, msg = pcall(a.load, name, M.BASE .. path)
    if ok and res then
        a.loaded[name] = true
        a.nloaded = a.nloaded + 1
        if a.vol then pcall(a.vol, name, backend_vol(a, a.volume)) end
        return name
    end
    a.load_err = ok and msg or res  -- dhw_audio gives (false, message); kept for the settings UI / log
    return nil
end

M.RETRY_S = 15.0
-- Apply the settings (call each frame cheaply or when they change: it does nothing unless something changed).
function M.configure(a, name, volume, drop_lines)
    a.drop_lines = drop_lines ~= false
    if volume ~= a.volume then
        a.volume = volume
        if a.vol then for n in pairs(a.loaded) do pcall(a.vol, n, backend_vol(a, volume)) end end
    end
    -- once per choice; when nothing could be loaded (0.2.4: no sound device yet), again every RETRY_S
    if name == a.tried and not (a.retry_t and os.clock() >= a.retry_t) then return end
    a.tried, a.name, a.retry_t = name, name, nil
    unload_all(a)
    if name == "off" then return end
    if type(a.load) ~= "function" then   -- (0.2.5) this read "attempt to call a nil value" in the menu
        a.err = "no announcer: DevilHunterWildsAudio.dll isn't loaded. Close the game and copy it to reframework\\plugins again."
        return
    end
    if not a.data and not M.load_manifest(a) then return end
    local set = a.data[name]
    if type(set) ~= "table" then a.err = "unknown announcer " .. tostring(name); return end
    for _, list in pairs(set.rank or {}) do
        for i = 1, #list do load_file(a, list[i]) end
    end
    for i = 1, #(set.drop or {}) do load_file(a, set.drop[i]) end
    if a.nloaded == 0 then
        a.err = "no sound could be loaded for " .. name .. (a.load_err and (": " .. tostring(a.load_err)) or "")
        a.retry_t = os.clock() + M.RETRY_S
    else
        a.err = ""
    end
end

local function play_path(a, path)
    local name = "dhw/" .. path
    if not a.loaded[name] then return false end
    local cur = a.current
    local ok, res
    if a.native then
        -- dhw_audio: names play at the same time, so stop the previous line first; play() restarts from 0 by itself.
        if cur then pcall(a.stop, cur) end
        a.current = name
        ok, res = pcall(a.play, name, backend_vol(a, a.volume))
    else
        -- ReframeworkAudio does NOT stop the previous sound when another name plays (heard in game 2026-12-09: lines
        -- overlapped), so stop it ourselves: pause it and rewind it. A replay of the same line also starts from 0.
        if cur and a.stop then pcall(a.stop, cur) end
        if cur and a.seek then pcall(a.seek, cur, 0.0) end
        if cur ~= name and a.seek then pcall(a.seek, name, 0.0) end
        a.current = name
        ok, res = pcall(a.play, name)
    end
    if ok then a.played = a.played + 1; a.last = path end
    return ok and res ~= false
end

-- the backend helpers, shared with dt_sound.lua (same state table from M.new, same "dhw/<path>" names)
M.load_file, M.play_path, M.unload_all, M.backend_vol = load_file, play_path, unload_all, backend_vol

-- ev: a core event ({type="rank_up", to=} / {type="rank_down", from=, cause=}). Returns true if a sound started.
function M.on_event(a, ev)
    if a.name == "off" or a.nloaded == 0 or not a.data then return false end
    local set = a.data[a.name]
    if not set then return false end
    if ev.type == "rank_up" then
        local list = set.rank and set.rank[M.RANKS[ev.to]]
        if not list or #list == 0 then return false end
        return play_path(a, list[a.rand(#list)])
    elseif ev.type == "rank_down" and ev.cause == "hit" and a.drop_lines and ev.from and ev.from >= 5 then
        local drops = set.drop
        if not drops or #drops == 0 then return false end
        local map = M.DROP_MAP[a.name]
        local idxs = map and map[ev.from]
        local pick
        if idxs then pick = idxs[a.rand(#idxs)] else pick = a.rand(#drops) end
        local path = drops[pick]
        return path ~= nil and play_path(a, path)
    end
    return false
end

return M
