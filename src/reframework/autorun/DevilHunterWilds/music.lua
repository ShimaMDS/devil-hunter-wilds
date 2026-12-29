-- Devil Hunter - Wilds: B4 music player. Plays DMC5's battle themes (extracted by the DHW Music Extractor into
-- data\DevilHunterWilds\music\<id>\manifest.json + audio files) the way DMC5 does: segments chained exit cue -> entry
-- cue, two switch layers (the music and the "riser"), rank-driven switching at Wwise's sync points, RTPC volumes from the
-- manifest's curves. All audio goes through DevilHunterWildsAudio.dll 1.2.1 (the dhw_audio table; 1.2.0 has the scheduling
-- API, 1.2.1 added set_output_gain / limiter, which DevilHunterWilds.lua needs for the music level): sample-accurate
-- scheduling on the audio clock (play_at / stop_at), streamed files (load_stream), one music volume group.
-- The scheduler is a port of tools\music\preview_mix.py (Cursor, Layer.switch_to); times here are seconds of the engine clock.
--
-- API (P = M.new(cfg)):  M.configure(P, settings.v)   M.set_battle(P, "off"|"pre"|"combat"|"outro"|"silence")
--   M.update(P, game_t, rank 0..7, gauge 0..1) every frame while M.busy(P) or the feature is wanted
--   M.test_start / test_stop / stop_all / shutdown / end_battle,  M.scan_step / M.scan_all / P.lib.list, M.status(P)
-- File names come from the manifest ("audio/<segment>_<n>.flac" or .ogg): nothing here depends on the extension.

local M = {}

M.DATA = "DevilHunterWilds/music/"                       -- json.load_file (relative to reframework\data)
M.FILES = "reframework/data/DevilHunterWilds/music/"     -- paths handed to the audio plugin (relative to the game folder)
-- The player's own songs (0.2.4): every playable file in this folder is a straight track (starts with the fight, loops whole,
-- fades out), built in memory by own_manifest. Outside reframework\data on purpose: REFramework's fs.glob walks all of data
-- and raises on a file name outside the ANSI code page, for every mod. Listed with the plugin's list_files (1.2.3) instead.
M.OWN_DIR = "reframework/my_music"
M.OWN_EXT = { flac = true, ogg = true, wav = true, mp3 = true }
M.OWN_EXT_NO = { m4a = true, aac = true, wma = true, opus = true, aif = true, aiff = true, ape = true, mp4 = true, webm = true }
M.OWN_DB = -12.0                  -- a finished master is ~12 dB louder than our normalised DMC5 tracks (jukebox 17: -12.4)
M.OWN_MIN_S = 2.0                 -- shorter files are refused (a loop of nothing)
M.OWN_MAX = 500                   -- files listed at most
M.GROUP = "music"
M.VOICES = 3                      -- overlapping instances of one stream (a segment's tail over its own next start)
M.LOAD_AHEAD = 5.0                -- load a segment's streams this long before its start
M.PLAN_AHEAD = 2.5                -- schedule it (play_at) this long before its start
M.FILL_AHEAD = 10.0               -- keep the playlist chained this far ahead
-- 0.2.4 (2026-12-22): 0.05 / 0.03 before. An immediate start loads all its stems first; when that took longer than the lead
-- (a hard disk, a cold cache), the start was already past and each stem began when its own file was open: layers out of
-- step for the whole segment. 0.2 s is not heard as a delay; 0.15 s of it is for the plugin to open the files.
M.LEAD = 0.2                      -- an "immediate" sync point is this far in the future
M.MIN_AHEAD = 0.15               -- never schedule closer than this (the rest is skipped into the file)
M.RTPC_PERIOD = 0.05              -- RTPC volume refresh (s), or at once when p moves by more than RTPC_DELTA
M.RTPC_DELTA = 0.004             -- small: while p glides (P_RISE) the stems follow nearly every frame, no zipper steps
M.LOADS_PER_FRAME = 1             -- 0.2.4: one stem a frame while there is time (4 = a whole segment in one frame: 13-29 ms)
M.TEST_COMBAT_AFTER = 4.0         -- the Music test goes from pre-combat to full combat after this many seconds
M.MIN_STOP_FADE = 0.02            -- every audible stop fades at least this long (no clicks)
M.END_MARGIN = 0.25               -- a segment is released this long after it ended
-- How a theme's riser comes back after a drop below S (read live in DMC5): "marker" = only with the first low segment after
-- the high -> low transition (Devil Trigger, Crimson Cloud); "curve_only" = its flag never goes off, the bank's
-- rules and the riser playlist's curve decide (Subhuman: back as soon as the rank is below S). Unknown dynamic themes
-- (and vm, Vergil's rank-driven Bury the Light, not yet read live): "marker".
M.RISER_REARM = { nero = "marker", v = "marker", vm = "marker", dante = "curve_only" }
-- Per-theme mode. "boss": the rank still switches low / high, but the RTPC value stays 0 for the whole fight (no build /
-- swell layers) and the riser is never set up. Others: "rank" (default). vm was "boss" until 2026-12-13: it had been
-- taken for Silver Bullet (Mission 20, which runs in boss mode), but it is Vergil's rank-driven Bury the Light (the user,
-- by ear; Mission 20 played event 3630513554, not play_vm_battle 874472278), so it is a normal rank theme now.
M.THEME_MODE = {}
-- The real names of DMC5's Special Edition jukebox tracks, by the manifest's event. Extractor versions up to 0.1.2 (and the
-- music pack 1.1) named them one place off: DMC5's track list has Bury the Light there, but the jukebox events don't (it
-- only exists as the rank-driven play_vm_battle). Matched 2026-12-29 against the official soundtrack "Vergil's Rebirth
-- Sound Selection" (chroma match 0.91-0.99, every other song below 0.52). The ids (folder names) keep their old, wrong
-- names, so installed tracks and saved settings stay valid: id `vergil` IS Vergil Battle-1.
M.EVENT_NAME = {
    play_jukebox_13_battle = { "Vergil Battle-1", "Devil May Cry 3 SE / Vergil combat music" },            -- vergil
    play_jukebox_14_battle = { "Beowulf Battle", "Devil May Cry 3 / Beowulf fight" },                      -- dmc3se_vergil_battle_1
    play_jukebox_15_battle = { "Let's Just See", "Devil May Cry 4 SE / Vergil's arrival to Fortuna" },     -- dmc3_beowulf_battle
    play_jukebox_16_battle = { "Devils Never Cry HR/HM Ver.", "Devil May Cry 5 SE / HR/HM album version" }, -- dmc4se_lets_just_see
}
-- The character in those labels, by track id (2026-12-16, 0.2.1): the manifest's `character` is DMC5's battle-track text
-- (the extractor's manifest-format.md: "DMC5 / Nero combat", "Devil May Cry 5 SE / Vergil combat music"), not a name.
-- Extractions before the extractor's current version happened to store plain names, so the menu read "Nero - Devil
-- Trigger" for them but "DMC5 / Nero combat - Devil Trigger" for fresh ones.
M.CHARACTER_NAME = { nero = "Nero", dante = "Dante", v = "V", vm = "Vergil" }
-- Phase-driven tracks (manifest "phase_driven": Silver Bullet, DMC5's Mission 20 boss music: three sections, no RTPC
-- layers, no riser). The manifest maps ranks to sections (E-A opening, S Devil Trigger, SS / SSS rush), so following the
-- style rank needs nothing new; following the monster (setting music_phase_follow = "monster") replaces the rank with
-- the section's rank: phase 0 opening, 1 (enraged) Devil Trigger, 2 (low HP) rush. p stays 0 either way.
M.PHASE_RANK = { [0] = 0, [1] = 5, [2] = 6 }
-- Smoother blends (the user, 2026-12-13: "they could be more cleanly blended into each other when either going up a rank
-- too fast or going down from SSS to D-B"). Three departures from the plain DMC5 port, each a constant:
-- 1. P_RISE / P_FALL: the RTPC value the stems hear glides toward p (rank + fill) at most this many units per second, so
--    a heavy hit or a fast climb crossfades the layers over about a second instead of stepping them in one frame (the
--    plugin's set_voice_volume is instant). Wwise's own interpolation for DMC5's StylishRankGauge isn't known.
-- 2. RISER_WAIT_LOW: after the high section, the riser waits for the low music to play again on every theme. DMC5's
--    Subhuman brings it back at once (RISER_REARM "curve_only"), which put the build-up riser over ~12 s of the vocal
--    section after every SSS -> B hit (probe.log MUS lines, 2026-12-13).
-- 3. DROP_HOLD: a drop from the high section to the low one is decided only DROP_HOLD seconds before its sync point (the
--    phrase-end cue, often 10+ s away). If the rank is back at S by then the drop is cancelled and the high section just
--    carries on. Short waits (under DROP_HOLD) are committed at once, as before.
M.P_RISE = 1.0
M.P_FALL = 2.0
M.RISER_WAIT_LOW = true
M.DROP_HOLD = 5.5
M.FOUR = { "nero", "dante", "v", "vm" }
M.KNOWN = { "nero", "dante", "v", "vm", "silver_bullet",
    "dmc1_public_enemy", "dmc1_ultra_violet", "dmc1_lock_and_load", "dmc2_fire_away", "dmc2_wings_of_the_guardian",
    "dmc2_shoot_the_works", "dmc3_battle_1", "dmc3_vergil_battle_2", "dmc3_devils_never_cry", "dmc4_the_time_has_come",
    "dmc4_lock_and_load_blackened", "dmc4_sworn_through_swords", "vergil", "dmc3se_vergil_battle_1", "dmc3_beowulf_battle",
    "dmc4se_lets_just_see" }
-- Tracks a DMC5 install can hold: 4 character themes, Silver Bullet and 16 jukebox tracks.
M.KNOWN_COUNT = #M.KNOWN
local REQUIRED = { "time", "load_stream", "unload", "play_at", "stop_at", "set_voice_volume", "set_group_volume" }

local floor, ceil, min, max, abs = math.floor, math.ceil, math.min, math.max, math.abs

-- JSON ids may arrive as integers or floats: one canonical string key for each
local function ik(x)
    if x == nil then return nil end
    if math.type(x) == "float" then
        local i = math.tointeger(x)
        if i then return tostring(i) end
    end
    return tostring(x)
end
M.ik = ik

local function truthy(v) return v == true or (type(v) == "number" and v ~= 0) end

-- ------------------------------------------------------------------ library

local function game_tag(ch)
    ch = type(ch) == "string" and ch or ""
    local prefix = ch:match("^(.-) / ")
    if not prefix then return "DMC5" end
    if prefix == "Devil May Cry" then return "DMC1" end
    local d, rest = prefix:match("^Devil May Cry (%d)(.*)$")
    if d then return "DMC" .. d .. rest end
    return prefix
end

local function track_type(m)
    if m.type == "dynamic" or m.type == "straight" then return m.type end
    return m.riser and "dynamic" or "straight"
end

local function is_four(id)
    for i = 1, #M.FOUR do if M.FOUR[i] == id then return true end end
    return false
end

local function entry_of(id, m)
    local title = type(m.title) == "string" and m.title or id
    local typ = track_type(m)
    local real = type(m.source) == "table" and M.EVENT_NAME[m.source.event]
    if real then title = real[1] end
    local game = game_tag(real and real[2] or m.character)
    local label
    if is_four(id) then
        label = (M.CHARACTER_NAME[id] or (type(m.character) == "string" and m.character) or id) .. " - " .. title
    else label = title .. " (" .. game .. ")" end
    return { id = id, title = title, type = typ, game = game, jukebox = m.jukebox, label = label }
end

local function known_index(id)
    for i = 1, #M.KNOWN do if M.KNOWN[i] == id then return i end end
    return 1000
end

local function sort_library(list)
    table.sort(list, function(a, b)
        if (a.own ~= nil) ~= (b.own ~= nil) then return b.own ~= nil end   -- own songs after DMC5's
        local ka, kb = known_index(a.id), known_index(b.id)
        if ka ~= kb then return ka < kb end
        return a.label < b.label
    end)
end

local function plog(P, once_key, msg)
    if once_key then
        if P.logged[once_key] then return end
        P.logged[once_key] = true
    end
    if P.log then pcall(P.log, msg) end
end

-- FNV-1a of the file name: settings keep a track by its id, which must be plain letters and digits (settings.valid_id)
local function own_id(name)
    local h = 2166136261
    for i = 1, #name do h = ((h ~ name:byte(i)) * 16777619) & 0xffffffff end
    return ("own_%08x"):format(h)
end
M.own_id = own_id

-- (Re)read the own songs' folder into the library (at the end of the scan, and from the menu's button). P.own = { count,
-- skipped (audio files of a kind we can't play), state "ok" | "old" (plugin without list_files) | "none" (no folder) }.
function M.scan_own(P)
    local list, by_id = P.lib.list, P.lib.by_id
    local n = 0
    for i = 1, #list do
        local e = list[i]
        if e.own then
            by_id[e.id] = nil
            if P.bad then P.bad[e.id] = nil end      -- the file may have been replaced: try it again
            P.logged["build:" .. e.id] = nil
        else n = n + 1; list[n] = e end
    end
    for i = #list, n + 1, -1 do list[i] = nil end
    local own = { count = 0, skipped = 0, state = "ok" }
    P.own = own
    local a = P.api or dhw_audio
    if type(a) ~= "table" or type(a.list_files) ~= "function" then own.state = "old"; return own end
    local ok, files = pcall(a.list_files, M.OWN_DIR)
    if not ok or type(files) ~= "table" then own.state = "none"; return own end
    table.sort(files)
    local titles = {}
    for i = 1, #files do
        local name = files[i]
        local title, ext = name:match("^(.+)%.(%w+)$")
        ext = ext and ext:lower()
        if ext and M.OWN_EXT[ext] and own.count < M.OWN_MAX then
            local id = own_id(name)
            if titles[title] then title = name end   -- song.mp3 next to song.flac: the second one keeps its extension
            titles[title] = true
            if not by_id[id] then
                local e = { id = id, title = title, type = "straight", game = "own", own = name,
                    label = title:gsub("##", "# #") .. " (your song)" }   -- ## would hide the rest of an imgui label
                list[#list + 1] = e
                by_id[id] = e
                own.count = own.count + 1
            end
        elseif ext and M.OWN_EXT_NO[ext] then own.skipped = own.skipped + 1 end
    end
    sort_library(list)
    return own
end

-- One manifest per call (the dynamic ones are 70-260 KB of JSON): returns true when the scan is complete.
function M.scan_step(P)
    local sc = P.scan
    if sc.done then return true end
    if not sc.queue then
        sc.queue, sc.i = {}, 0
        local seen = {}
        local globbed = false
        if P.glob then
            local ok, res = pcall(P.glob, "DevilHunterWilds[/\\\\]music[/\\\\].*manifest\\.json")
            if ok and type(res) == "table" then
                for i = 1, #res do
                    local id = tostring(res[i]):match("([^/\\]+)[/\\]manifest%.json$")
                    if id and not seen[id] then seen[id] = true; sc.queue[#sc.queue + 1] = id; globbed = true end
                end
            end
        end
        sc.globbed = globbed    -- when the folder was not globbed, absent manifests are expected: no skip lines
        if not globbed then
            for i = 1, #M.KNOWN do sc.queue[#sc.queue + 1] = M.KNOWN[i] end
        end
    end
    sc.i = sc.i + 1
    local id = sc.queue[sc.i]
    if not id then
        sort_library(P.lib.list)
        M.scan_own(P)
        sc.done = true
        return true
    end
    local ok, m = pcall(P.load_json, M.DATA .. id .. "/manifest.json")
    if ok and type(m) == "table" and type(m.nodes) == "table" and type(m.states) == "table" then
        local e = entry_of(id, m)
        P.lib.list[#P.lib.list + 1] = e
        P.lib.by_id[id] = e
    elseif sc.globbed then
        local why
        if not ok then why = "load failed: " .. tostring(m)
        elseif type(m) ~= "table" then why = "empty or not a table"
        elseif type(m.nodes) ~= "table" then why = "no nodes"
        else why = "no states" end
        plog(P, "scan:" .. id, "music: manifest skipped (" .. id .. "): " .. why)
    end
    return false
end

-- The character themes, with the names players know. Checked on a real DMC5 install 2026-12-22: Devil Trigger, Subhuman and
-- Crimson Cloud are in the base game's pak; only Bury the Light needs the latest update (patch_005).
M.CHARACTER_THEMES = {
    { id = "nero", name = "Devil Trigger" },
    { id = "dante", name = "Subhuman" },
    { id = "v", name = "Crimson Cloud" },
    { id = "vm", name = "Bury the Light (Vergil)" },
}

-- Names of the character themes that are not installed ({} until the scan is done, or when nothing is extracted at all:
-- the "no music tracks found" message covers that).
function M.missing_themes(P)
    local out = {}
    -- nothing extracted at all, or only own songs: the player may not have DMC5
    if not P.scan.done or not P.lib.list[1] or P.lib.list[1].own then return out end
    for i = 1, #M.CHARACTER_THEMES do
        local t = M.CHARACTER_THEMES[i]
        if not P.lib.by_id[t.id] then out[#out + 1] = t.name end
    end
    return out
end

-- menu hint: true once the scan is done and any character theme is missing
function M.missing_four(P)
    return #M.missing_themes(P) > 0
end

-- the menu text for it (nil when nothing is missing)
function M.missing_warning(P)
    local names = M.missing_themes(P)
    if #names == 0 then return nil end
    return "Not extracted: " .. table.concat(names, ", ") .. ". Verify DMC5's files in Steam (Bury the Light needs its latest "
        .. "update; a DMC5 music mod can also be in the way), then run the extractor again."
end

function M.scan_all(P)
    local guard = 0
    while not M.scan_step(P) and guard < 1000 do guard = guard + 1 end
end

-- ------------------------------------------------------------------ construction

-- cfg: api (default: the global dhw_audio), load_json, glob, rng (float 0..1), log (fn), trace (table: record scheduling)
function M.new(cfg)
    cfg = cfg or {}
    local P = {
        api = cfg.api,
        load_json = cfg.load_json or (json and json.load_file),
        glob = cfg.glob or (fs and fs.glob),
        rng = cfg.rng or math.random,
        log = cfg.log,
        trace = cfg.trace,
        lead = cfg.lead or M.LEAD,
        lib = { list = {}, by_id = {} },
        scan = { done = false },
        own = { count = 0, skipped = 0, state = "ok" }, own_volume = 100,   -- the player's own songs (M.scan_own)
        theme = "random", pool = nil, volume = 70, riser_on = true, vol_dirty = true,
        follow = "monster", phase = 0,   -- phase-driven tracks: follow "monster" (M.set_phase) or "rank"
        last_random = nil,
        bad = {},                    -- 0.2.1: track ids whose manifest couldn't be built (skipped by pick_track); 0.2.5: or whose audio can't be loaded
        ghosts = {},                 -- (0.2.5) layers of a replaced track, fading out
        T = nil, music = nil, riser = nil,
        state = "off", want = "off", test = nil,
        p = 0.0, rank = 0, rtpc_t = -1e9, rtpc_p = -1.0,
        pa = 0.0, pa_t = nil,        -- the RTPC value the stems hear (p gliding at P_RISE / P_FALL) and its clock
        drop_at = nil,               -- a held high -> low drop: its sync time (DROP_HOLD)
        streams = {}, nstreams = 0, loads_left = 0,
        stats = { segments = 0, switches = 0, loads = 0, unloads = 0, plays = 0, play_fail = 0, volume_calls = 0 },
        err = "", avail = nil, avail_why = "", disabled = false, logged = {},
    }
    return P
end

local function A(P) return P.api or dhw_audio end

-- true when every plugin call music.lua needs exists (an old DLL: false + reason, logged once)
function M.available(P)
    if P.avail == true then return true, "" end   -- only success is cached: the plugin may load after the first menu draw
    local a = A(P)
    if type(a) ~= "table" then
        P.avail, P.avail_why = false, "DevilHunterWildsAudio.dll not loaded"
    else
        local missing
        for i = 1, #REQUIRED do
            if type(a[REQUIRED[i]]) ~= "function" then missing = REQUIRED[i]; break end
        end
        if missing then P.avail, P.avail_why = false, "the audio plugin is too old (no dhw_audio." .. missing .. ", needs 1.2.0)"
        else P.avail, P.avail_why = true, "" end
    end
    if not P.avail then plog(P, "avail", "music disabled: " .. P.avail_why) end
    return P.avail, P.avail_why
end

-- the music group's gain: the volume setting (100 = unity, 200 = x2) times the track's makeup gain and head room
-- (see M.head_room); the plugin caps it at 16 (1.2.2; 4 before) and its output limiter catches the sum. An own song also
-- takes the "Own songs volume" setting (100 = unity).
function M.group_gain(volume, T, own_volume)
    local g = max(0.0, (tonumber(volume) or 100) / 100)
    if T and T.own then g = g * max(0.0, (tonumber(own_volume) or 100) / 100) end
    if T then g = g * 10 ^ (((T.gain_db or 0) + (T.head_db or 0)) / 20) end
    return g
end

-- true when our music would actually play at an engage (plugin ok, library scanned, at least one track): only then
-- is Wilds' own battle music muted
function M.can_play(P)
    if not (P.scan.done and #P.lib.list > 0 and M.available(P) == true) then return false end
    -- 0.2.4: no clock = no sound device (the plugin keeps trying to open one): Wilds' own music stays
    local okt, now = pcall(A(P).time)
    if not okt or type(now) ~= "number" then return false end
    -- 2026-12-16 (0.2.1): not when the fixed track can't be built (or every installed one can't): Wilds' own music stays
    local bad = P.bad
    if bad and next(bad) ~= nil then
        local th = P.theme
        if th ~= "random" and P.lib.by_id[th] ~= nil then return not bad[th] end
        for i = 1, #P.lib.list do if not bad[P.lib.list[i].id] then return true end end
        return false
    end
    return true
end

-- (0.2.5) for the menu, under Theme: why no music of ours would play although it is switched on; nil = it would
function M.problem(P)
    if not P.scan.done then return nil end
    local ok, why = M.available(P)
    if not ok then return why .. ".\nClose the game and copy reframework\\plugins from the download again." end
    if #P.lib.list == 0 then return "no tracks found. Run the DHW Music Extractor, or put songs in reframework\\my_music." end
    if M.can_play(P) then return nil end
    local okt, now = pcall(A(P).time)
    if not okt or type(now) ~= "number" then return "no sound device could be opened." end
    local e = P.theme ~= "random" and P.lib.by_id[P.theme] or nil
    return (e and (tostring(e.label or e.title or e.id) .. " can't be played.") or "none of the tracks can be played.")
        .. "\nIts files are missing or damaged: run the DHW Music Extractor again (your own song: check the file)."
end

-- (0.2.5) the chosen theme isn't installed: a random one plays
function M.theme_missing(P)
    return P.scan.done and #P.lib.list > 0 and P.theme ~= "random" and P.lib.by_id[P.theme] == nil
end

-- tracks marked bad get another chance (another theme chosen, or Play in the menu)
local function clear_bad(P)
    for id in pairs(P.bad or {}) do P.logged["build:" .. id] = nil end
    P.bad = {}
end

-- the settings the player cares about (settings.v); cheap, call every frame
function M.configure(P, v)
    local vol = v.music_volume
    if type(vol) == "number" and vol ~= P.volume then P.volume = vol; P.vol_dirty = true end
    local ov = v.music_own_volume
    if type(ov) == "number" and ov ~= P.own_volume then P.own_volume = ov; P.vol_dirty = true end
    P.riser_on = v.music_riser ~= false
    local th = v.music_theme or "random"
    if th ~= P.theme then P.theme = th; if P.bad and next(P.bad) ~= nil then clear_bad(P) end end
    P.pool = v.music_random_pool
    P.follow = (v.music_phase_follow == "rank") and "rank" or "monster"
end

-- the monster's fight phase for phase-driven tracks: 0 opening, 1 enraged (Devil Trigger), 2 low HP (rush)
function M.set_phase(P, phase)
    if phase == 1 or phase == 2 then P.phase = phase else P.phase = 0 end
end

-- ------------------------------------------------------------------ playlist cursor (port of preview_mix.Cursor)

local function find_item(items, target, path)
    for i = 1, #items do
        local it = items[i]
        path[#path + 1] = it
        if ik(it.item_id) == target then return path end
        if it.children then
            local r = find_item(it.children, target, path)
            if r then return r end
        end
        path[#path] = nil
    end
    return nil
end

-- Returns a function giving (item_id, segment_id) per call, nil when the playlist is over.
local function new_cursor(P, items, jump_to)
    local rng = P.rng
    local last, step = {}, {}
    local yielded = 0   -- segments given so far (0.2.1: the loop guard below)
    local function yield(a, b) yielded = yielded + 1; return coroutine.yield(a, b) end
    local visit
    local function inf(n) if n == nil or n == 0 then return 1000000 end return n end
    visit = function(it)
        if it.segment then
            local sid, iid = ik(it.segment), ik(it.item_id)
            for _ = 1, inf(it.loop) do yield(iid, sid) end
            return
        end
        local kids = it.children
        if not kids or #kids == 0 then return end
        local id = ik(it.item_id) or it   -- 2026-12-16 (0.2.1): a group without an item_id keys the tables by itself (nil raised every frame)
        local mode = it.mode
        local av = truthy(it.avoid_repeat)
        for _ = 1, inf(it.loop) do
            if mode == "StepRandom" then
                local pool = kids
                if av and #kids > 1 then
                    pool = {}
                    for i = 1, #kids do if ik(kids[i].item_id) ~= last[id] then pool[#pool + 1] = kids[i] end end
                end
                local sum = 0
                for i = 1, #pool do sum = sum + (pool[i].weight or 1) end
                local r = rng() * sum
                local pick = pool[#pool]
                for i = 1, #pool do
                    r = r - (pool[i].weight or 1)
                    if r < 0 then pick = pool[i]; break end
                end
                last[id] = ik(pick.item_id)
                visit(pick)
            elseif mode == "StepSequence" then
                local i = step[id] or 0
                step[id] = (i + 1) % #kids
                visit(kids[i + 1])
            elseif mode == "ContinuousRandom" then
                local order = {}
                for i = 1, #kids do order[i] = kids[i] end
                for i = #order, 2, -1 do
                    local j = floor(rng() * i) + 1
                    order[i], order[j] = order[j], order[i]
                end
                for i = 1, #order do visit(order[i]) end
            else
                for i = 1, #kids do visit(kids[i]) end
            end
        end
    end
    local path = jump_to and find_item(items, jump_to, {}) or nil
    local co
    if path then
        co = coroutine.wrap(function()
            visit(path[#path])
            local parent = path[#path - 1]
            if not parent then return end
            local idx = 0
            for i = 1, #parent.children do if parent.children[i] == path[#path] then idx = i; break end end
            for i = idx + 1, #parent.children do visit(parent.children[i]) end
            -- DMC5's loops are infinite: keep visiting the enclosing group. 2026-12-16 (0.2.1): but stop when a whole pass
            -- yields no segment (a broken manifest made this spin forever without yielding)
            while true do
                local before = yielded
                visit(parent)
                if yielded == before then return end
            end
        end)
    else
        co = coroutine.wrap(function()
            for i = 1, #items do visit(items[i]) end
        end)
    end
    local done = false
    return function()
        if done then return nil end
        local a, b = co()
        if b == nil then done = true; return nil end
        return a, b
    end
end

-- ------------------------------------------------------------------ track (one manifest, prepared)

local function prep_rules(list)
    local out = {}
    for i = 1, #(list or {}) do
        local r = list[i]
        local pr = { src = {}, dst = {}, sync = r.src_sync or "Immediate", post = truthy(r.play_post_exit) }
        for _, s in ipairs(r.src or {}) do pr.src[ik(s)] = true end
        for _, d in ipairs(r.dst or {}) do pr.dst[ik(d)] = true end
        pr.src_any, pr.dst_any = pr.src["-1"] == true, pr.dst["-1"] == true
        local fo, fi = r.fade_out or {}, r.fade_in or {}
        pr.fo_t, pr.fo_off, pr.fo_curve = (fo.time_ms or 0) / 1000, (fo.offset_ms or 0) / 1000, fo.curve or "Linear"
        pr.fi_t, pr.fi_off = (fi.time_ms or 0) / 1000, (fi.offset_ms or 0) / 1000
        pr.jump = r.jump_to_item ~= nil and ik(r.jump_to_item) or nil
        pr.ts = type(r.transition_segment) == "table" and r.transition_segment.segment ~= nil and ik(r.transition_segment.segment) or nil
        out[#out + 1] = pr
    end
    return out
end

local function new_layer(name, spec, T)
    return { name = name, T = T, rules = prep_rules(spec.rules), meter = spec.meter or { tempo = 120, beats_per_bar = 4 },
        props_db = (spec.props and spec.props.Volume) or 0, node = nil, cursor = nil, queue = {}, sync_until = -1e9 }
end

-- Gain staging (2026-12-09): the plugin caps a voice's volume at 1.0, so a stem whose own gain (layer + playlist +
-- segment + stem dB, + the makeup gain) went above 0 dB was silently cut back (Nero lost 7 dB of its 9.5 dB makeup,
-- the jukebox tracks all of it). Now every stem plays at its gain minus the track's head room (the highest stem gain,
-- >= 0), so no voice passes 1.0, and the head room plus the makeup gain go on the music group, which mixes in float
-- (up to x16 in plugin 1.2.2; the output limiter catches the sum).
function M.head_room(m)
    local nodes = m.nodes or {}
    local layer = -1e9
    for _, spec in ipairs({ m.switch or false, m.riser or false }) do
        if spec then
            local v = tonumber(spec.props and spec.props.Volume) or 0
            if v > layer then layer = v end
        end
    end
    if layer < -1e8 then layer = 0 end
    local best = -1e9
    local function seg_max(s, pl_db)
        for _, st in ipairs(s.stems or {}) do
            if st.file then
                local b = layer + pl_db + (tonumber(s.volume_db) or 0) + (tonumber(st.volume_db) or 0)
                if b > best then best = b end
            end
        end
    end
    local function walk(items, pl_db)
        for _, it in ipairs(items or {}) do
            local s = it.segment and nodes[ik(it.segment)]
            if s then seg_max(s, pl_db) end
            walk(it.children, pl_db)
        end
    end
    for _, n in pairs(nodes) do
        if n.type == "playlist" then walk(n.items, tonumber(n.volume_db) or 0)
        elseif n.type == "segment" then seg_max(n, 0) end
    end
    return best > 0 and best or 0.0
end

-- The manifest of an own song, `dur` seconds long: one segment looped for ever, the same at every rank; the 5.3 s fade out
-- after a fight and the 1.5 s one at a cart / quest end are those of DMC5's straight tracks.
local function own_manifest(title, path, dur)
    local ranks = {}
    local names = { "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" }
    for i = 1, 8 do ranks[names[i]] = 1 end
    local function rule(dst, fade_ms)
        return { src = { -1 }, dst = { dst }, src_sync = "Immediate", play_post_exit = true,
            fade_out = { time_ms = fade_ms, offset_ms = fade_ms, curve = "Linear" }, fade_in = { time_ms = 0, offset_ms = 0 } }
    end
    return { format = "dhw-music-1", title = title, type = "straight", rank_names = names,
        states = { pre_combat = 1, outro = 2, off = 2, silence = 3, combat_by_rank = ranks },
        switch = { meter = { tempo = 120, beats_per_bar = 4 }, props = {}, rules = { rule(-1, 0), rule(2, 5300), rule(3, 1500) } },
        nodes = {
            ["1"] = { type = "playlist", items = { { item_id = 1, segment = 10, loop = 0 } } },
            ["2"] = { type = "playlist", silent = true, items = {} },
            ["3"] = { type = "playlist", silent = true, items = {} },
            ["10"] = { type = "segment", entry_ms = 0, exit_ms = dur * 1000, duration_ms = dur * 1000, volume_db = M.OWN_DB,
                stems = { { file = "song", path = path, volume_db = 0 } } },
        } }
end

-- Loads the file (its length is only known then) and leaves the stream in P.streams for add_segment; nil + why if it can't play.
local function load_own(P, e)
    local a = A(P)
    local name, path = "dhw_music/" .. e.id .. "/song", M.OWN_DIR .. "/" .. e.own
    if not P.streams[name] then
        local ok, res, msg = pcall(a.load_stream, name, path, M.VOICES)
        P.stats.loads = P.stats.loads + 1
        if not ok or res ~= true then return nil, "can't play your song " .. e.own .. ": " .. tostring(ok and msg or res) end
        P.streams[name] = { refs = 0, loaded = true, failed = false, path = path }
        P.nstreams = P.nstreams + 1
    end
    local ok, dur = pcall(a.length, name)
    if not ok or type(dur) ~= "number" or not (dur >= M.OWN_MIN_S) then
        pcall(a.unload, name)
        P.streams[name] = nil; P.nstreams = P.nstreams - 1
        return nil, "can't play your song " .. e.own .. ": its length is " .. (type(dur) == "number" and ("%.1f s"):format(dur) or "unknown")
    end
    return own_manifest(e.title, path, dur)
end

local function build_track(P, id)
    local e = P.lib.by_id[id]
    local own = e ~= nil and e.own ~= nil
    local ok, m
    if own then
        local why
        m, why = load_own(P, e)
        if not m then return nil, why end
        ok = true
    else
        ok, m = pcall(P.load_json, M.DATA .. id .. "/manifest.json")
    end
    if not ok or type(m) ~= "table" or type(m.nodes) ~= "table" or type(m.states) ~= "table" or type(m.switch) ~= "table" then
        return nil, "manifest of " .. id .. " missing or unreadable"
    end
    -- mix_gain_db: the track's makeup gain from tools\music\normalize_music.py (DMC5's stems lack its bus gains and are
    -- ~10 dB quiet); clamped 0..24 dB, 0 when the tool hasn't run
    local gain = tonumber(m.mix_gain_db) or 0.0
    if gain ~= gain then gain = 0.0 end
    gain = max(0.0, min(24.0, gain))
    local T = { id = id, m = m, own = own, nodes = m.nodes, straight = track_type(m) == "straight", gain_db = gain,
        head_db = M.head_room(m), stream_prefix = "dhw_music/" .. id .. "/", files_prefix = M.FILES .. id .. "/" }
    local st = m.states
    T.pre_key, T.outro_key, T.off_key, T.silence_key = ik(st.pre_combat), ik(st.outro), ik(st.off), ik(st.silence)
    T.phase_driven = m.phase_driven == true
    T.combat_key = {}
    local names = m.rank_names or { "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" }
    for i = 1, 8 do T.combat_key[i] = ik((st.combat_by_rank or {})[names[i]]) or T.pre_key end
    if m.riser and not T.straight then
        T.riser_on_key = {}
        for i = 1, 8 do T.riser_on_key[i] = ik((m.riser.on_by_rank or {})[names[i]]) end
        T.riser_off = ik(m.riser.off)
    end
    return T
end

-- ------------------------------------------------------------------ streams (loaded ahead, unloaded when unused)

local function acquire(P, sr)
    local e = P.streams[sr.name]
    if not e then
        e = { refs = 0, loaded = false, failed = false, path = sr.path }
        P.streams[sr.name] = e
        P.nstreams = P.nstreams + 1
    end
    e.refs = e.refs + 1
    sr.ref = e
end

local function load_stem(P, sr)
    local e = sr.ref
    if e.loaded or e.failed then sr.ok = e.loaded; return end
    local ok, res, msg = pcall(A(P).load_stream, sr.name, e.path, M.VOICES)
    P.stats.loads = P.stats.loads + 1
    if ok and res == true then
        e.loaded, sr.ok = true, true
    else
        e.failed, sr.ok = true, false
        P.err = "load_stream failed for " .. sr.path .. ": " .. tostring(ok and msg or res)
        plog(P, "load:" .. sr.name, "music: " .. P.err)
    end
end

local function release_stems(P, inst)
    if inst.released then return end
    inst.released = true
    for i = 1, #inst.stems do
        local sr = inst.stems[i]
        local e = sr.ref
        e.refs = e.refs - 1
        if e.refs <= 0 then
            if e.loaded then
                pcall(A(P).unload, sr.name)
                P.stats.unloads = P.stats.unloads + 1
            end
            if P.streams[sr.name] == e then P.streams[sr.name] = nil; P.nstreams = P.nstreams - 1 end
        end
    end
end

-- ------------------------------------------------------------------ RTPC

local function curve_at(pts, x)
    local n = #pts
    if x <= pts[1][1] then return pts[1][2] end
    for i = 1, n - 1 do
        local a, b = pts[i], pts[i + 1]
        if x <= b[1] then
            if a[3] == "Constant" or b[1] == a[1] then return a[2] end
            return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
        end
    end
    return pts[n][2]
end
M.curve_at = curve_at

local function stem_gain(sr, p)
    local g = sr.base
    local c = sr.curves
    for i = 1, #c do g = g * curve_at(c[i], p) end
    return g
end

-- ------------------------------------------------------------------ segments (instances on the engine timeline)

local function tr(P, t) local tt = P.trace; if tt then tt[#tt + 1] = t end end

local function add_segment(P, L, segid, entry_abs, owner, fade_in)
    local T = L.T
    local s = T.nodes[segid]
    if not s then return nil end
    local entry = (s.entry_ms or 0) / 1000
    local dur = (s.duration_ms or 0) / 1000
    local exit_ = (s.exit_ms or s.duration_ms or 0) / 1000
    local inst = { layer = L, segid = segid, seg = s, start = entry_abs - entry, entry = entry, exit = exit_, dur = dur,
        owner = owner, state = 0, stems = {}, fade_in = fade_in and fade_in.time or nil }
    local pl = owner and T.nodes[owner] or nil
    if pl and pl.type ~= "playlist" then pl = nil end
    local base_db = L.props_db + (s.volume_db or 0) + (pl and pl.volume_db or 0) - T.head_db   -- <= 0 dB per voice
    local stems = s.stems or {}
    for i = 1, #stems do
        local st = stems[i]
        if st.file then
            local sr = { name = T.stream_prefix .. st.file, path = st.path or (T.files_prefix .. st.file),
                base = 10 ^ ((base_db + (st.volume_db or 0)) / 20), curves = {}, ok = true }
            local function add(list)
                for j = 1, #(list or {}) do
                    -- 2026-12-16 (0.2.1): a curve with no points is skipped (curve_at read pts[1] of nothing every frame)
                    local cg = list[j].curve_gain
                    if list[j].param == "Volume" and type(cg) == "table" and #cg > 0 then sr.curves[#sr.curves + 1] = cg end
                end
            end
            add(st.rtpc); add(pl and pl.rtpc); add(s.rtpc)
            acquire(P, sr)
            inst.stems[#inst.stems + 1] = sr
        end
    end
    L.queue[#L.queue + 1] = inst
    P.stats.segments = P.stats.segments + 1
    tr(P, { kind = "seg", layer = L.name, seg = segid, entry = entry_abs, start = inst.start, owner = owner })
    return inst
end

local function inst_end(inst)
    local e = inst.start + inst.dur
    if inst.cut and inst.cut < e then e = inst.cut end
    return e
end

local function apply_cut(P, inst)
    local a = A(P)
    for i = 1, #inst.stems do
        local h = inst.stems[i].handle
        if h then
            -- plugin 1.2.0: a hard stop can click, so every audible stop gets at least a short fade (it ends at the cut time)
            local f = inst.cut_fade
            if not f or f < M.MIN_STOP_FADE then f = M.MIN_STOP_FADE end
            pcall(a.stop_at, h, inst.cut, f)
        end
    end
end

-- stop the voices at t (fade ends at t); keeps an earlier cut that is already set
local function set_cut(P, inst, t, fade)
    if inst.cut and inst.cut <= t then return end
    inst.cut, inst.cut_fade = t, fade
    if inst.state == 2 then apply_cut(P, inst) end
end

local function drop_inst(P, inst, now)
    if inst.state == 2 then
        local a = A(P)
        for i = 1, #inst.stems do
            local h = inst.stems[i].handle
            if h then pcall(a.stop_at, h, now + M.MIN_STOP_FADE, M.MIN_STOP_FADE) end
        end
    end
    release_stems(P, inst)
end

local function current(L, now)
    local q = L.queue
    for i = 1, #q do
        local inst = q[i]
        if inst.start + inst.entry <= now and now < inst.start + inst.exit then return inst end
    end
    return nil
end

local function find_rule(L, src, dst)
    local best, bs = nil, -1
    local rules = L.rules
    for i = 1, #rules do
        local r = rules[i]
        local s = src ~= nil and r.src[src] == true
        local d = dst ~= nil and r.dst[dst] == true
        if (s or r.src_any) and (d or r.dst_any) then
            local score = (s and 2 or 0) + (d and 1 or 0)
            if score > bs then best, bs = r, score end
        end
    end
    return best
end

local function start_node(P, L, dst, entry_at, r, fade_in)
    local n = dst and L.T.nodes[dst] or nil
    L.node, L.cursor = dst, nil
    if not n or n.silent then return end
    if n.type == "segment" then
        add_segment(P, L, dst, entry_at, dst, fade_in)
        return
    end
    local cur = new_cursor(P, n.items or {}, r and r.jump or nil)
    local _, seg = cur()
    if seg then
        L.cursor = cur
        add_segment(P, L, seg, entry_at, dst, fade_in)
    end
end

local function bar_beat(L, inst)
    local mt = inst.seg.meter or L.meter or {}
    -- 2026-12-16 (0.2.1): a manifest segment meter without a tempo falls back to the layer's, then 120 (it divided by nil)
    local beat = 60.0 / (mt.tempo or (L.meter and L.meter.tempo) or 120)
    return beat * (mt.beats_per_bar or 4), beat
end
M.bar_beat, M.new_cursor = bar_beat, new_cursor   -- for the tests (0.2.1)

-- When a switch of layer L to `dst` would land if asked now (the rule's sync point); also the rule and the sounding segment.
local function sync_of(P, L, dst, now)
    local r = find_rule(L, L.node, dst)
    local cur = current(L, now)
    local sync = now + P.lead
    local mode = r and r.sync or "Immediate"
    local nd = L.node and L.T.nodes[L.node] or nil
    if cur and L.node ~= nil and not (nd and nd.silent) then
        local seg_entry, seg_exit = cur.start + cur.entry, cur.start + cur.exit
        if mode == "NextBar" or mode == "NextBeat" or mode == "NextGrid" then
            local bar, beat = bar_beat(L, cur)
            local step = (mode == "NextBeat") and beat or bar
            local k = ceil((now - seg_entry) / step - 1e-6)
            sync = min(seg_entry + k * step, seg_exit)
        elseif mode == "ExitMarker" then
            sync = seg_exit
        elseif mode == "NextUserMarker" or mode == "NextMarker" then
            local cues = cur.seg.cues_ms or {}
            local pick
            for i = 1, #cues do
                local c = cur.start + cues[i] / 1000
                if c > now + 0.001 and (pick == nil or c < pick) then pick = c end
            end
            sync = pick or seg_exit
        end
    else
        mode = "Immediate"
    end
    return sync, mode, r, cur
end

-- Move a layer to node `dst`: the sync point, the fade / cut of what sounds, the transition segment, the new node.
local function switch_to(P, L, dst, now)
    if dst == L.node then return end
    local sync, mode, r, cur = sync_of(P, L, dst, now)
    local fo_t = r and r.fo_t or 0
    local fo_off = r and r.fo_off or 0
    local q = L.queue
    local n, j = #q, 0
    for i = 1, n do
        local inst = q[i]
        if inst.start >= sync and inst ~= cur then
            drop_inst(P, inst, now)
        else
            if fo_t > 0 then
                set_cut(P, inst, sync + fo_off, fo_t)
            else
                local post = r and r.post and abs(sync - (inst.start + inst.exit)) < 0.001
                if not post then set_cut(P, inst, sync, nil) end
            end
            j = j + 1
            q[j] = inst
        end
    end
    for i = j + 1, n do q[i] = nil end
    P.stats.switches = P.stats.switches + 1
    tr(P, { kind = "switch", layer = L.name, from = L.node, to = dst, sync = sync, mode = mode, fade = fo_t,
        via = r and r.ts or nil })
    L.sync_until = sync
    local fade_in = nil
    if r and r.fi_t > 0 then fade_in = { time = r.fi_t, at = sync + r.fi_off } end
    local entry_at = sync
    if r and r.ts then
        local ti = add_segment(P, L, r.ts, sync, "transition", nil)
        if ti then entry_at = ti.start + ti.exit end
        L.node = nil
    end
    start_node(P, L, dst, entry_at, r, fade_in)
end

-- keep the playlist chained: the next segment's entry cue goes on the last one's exit cue
local function fill(P, L, now)
    local cur = L.cursor
    if not cur then return end
    local q = L.queue
    for _ = 1, 8 do
        local last = q[#q]
        if last and last.start + last.exit > now + P.fill_ahead then return end
        local _, seg = cur()
        if not seg then L.cursor = nil; return end
        local at = last and (last.start + last.exit) or now
        add_segment(P, L, seg, at, L.node, nil)
    end
end

local function start_inst(P, inst, now)
    local a = A(P)
    local tp, off = inst.start, 0.0
    if tp < now + M.MIN_AHEAD then off = now + M.MIN_AHEAD - tp; tp = now + M.MIN_AHEAD end
    inst.state = 2
    if off >= inst.dur - 0.05 then return end   -- already over (a long stall)
    for i = 1, #inst.stems do
        local sr = inst.stems[i]
        if sr.ok then
            local g = stem_gain(sr, P.pa)
            local ok, h, err = pcall(a.play_at, sr.name, tp, g, inst.fade_in, off)
            if ok and h then
                sr.handle, sr.last = h, g
                P.stats.plays = P.stats.plays + 1
            else
                P.stats.play_fail = P.stats.play_fail + 1
                P.err = "play_at " .. sr.path .. ": " .. tostring(ok and err or h)
                plog(P, "play:" .. sr.name, "music: " .. P.err)
            end
        end
    end
    if inst.cut then apply_cut(P, inst) end
end

local function service_layer(P, L, now)
    local q = L.queue
    -- release what is over
    local n, j = #q, 0
    for i = 1, n do
        local inst = q[i]
        if now >= inst_end(inst) + M.END_MARGIN then
            release_stems(P, inst)
        else
            j = j + 1
            q[j] = inst
        end
    end
    for i = j + 1, n do q[i] = nil end
    -- load ahead, then schedule
    for i = 1, #q do
        local inst = q[i]
        if inst.state < 2 then
            local lead = inst.start - now
            if inst.state == 0 and lead <= M.LOAD_AHEAD then
                -- a few stems a frame while there is time, the rest at once when it is due
                local need, k = #inst.stems, inst.loaded or 0
                while k < need and (P.loads_left > 0 or lead <= M.PLAN_AHEAD) do
                    k = k + 1
                    P.loads_left = P.loads_left - 1
                    load_stem(P, inst.stems[k])
                end
                inst.loaded = k
                if k == need then
                    inst.state = 1
                    if need > 0 and L.name == "music" then   -- (0.2.5) nothing of this segment could be loaded: M.update drops the track
                        local any = false
                        for s = 1, need do if inst.stems[s].ok then any = true; break end end
                        if not any then L.T.broken = true end
                    end
                end
            end
            if inst.state == 1 and lead <= M.PLAN_AHEAD then
                -- the clock is read again: loading just now took time, and every stem must get the same start
                local okt, t2 = pcall(A(P).time)
                start_inst(P, inst, okt and type(t2) == "number" and t2 or now)
            end
        end
    end
end

local function rtpc_layer(P, L, now, p)
    local a = A(P)
    local q = L.queue
    for i = 1, #q do
        local inst = q[i]
        if inst.state == 2 and now < inst_end(inst) then
            local stems = inst.stems
            for k = 1, #stems do
                local sr = stems[k]
                if sr.handle and #sr.curves > 0 then
                    local g = stem_gain(sr, p)
                    if abs(g - sr.last) > 0.001 then
                        sr.last = g
                        pcall(a.set_voice_volume, sr.handle, g)
                        P.stats.volume_calls = P.stats.volume_calls + 1
                    end
                end
            end
        end
    end
end

-- ------------------------------------------------------------------ track choice and engage

local function installed(P, id) return P.lib.by_id[id] ~= nil end
-- 2026-12-16 (0.2.1): installed and not marked bad (P.bad[id]: its manifest couldn't be built at an engage)
local function usable(P, id) return P.lib.by_id[id] ~= nil and not (P.bad and P.bad[id]) end

-- the theme setting -> a track id: a fixed track, or Random from the pool (never the previous pick if 2+ are ticked)
function M.pick_track(P)
    if not P.scan.done then M.scan_all(P) end
    local th = P.theme
    if th ~= "random" and installed(P, th) then
        -- a fixed track that can't be built: no track at all (M.can_play is false, Wilds' own music plays)
        if P.bad and P.bad[th] then return nil end
        return th
    end
    local cand = {}
    local pool = P.pool
    if type(pool) == "table" then
        local seen = {}
        for i = 1, #pool do
            local id = pool[i]
            if usable(P, id) and not seen[id] then seen[id] = true; cand[#cand + 1] = id end
        end
    end
    if #cand == 0 then
        for i = 1, #M.FOUR do if usable(P, M.FOUR[i]) then cand[#cand + 1] = M.FOUR[i] end end
    end
    -- none of those installed (e.g. the extractor didn't finish DMC5's bgm_ingame bank, which holds all four character
    -- themes): any installed track. Before 0.1.2 this took the first one found, so a player with only the boss and
    -- jukebox tracks always heard Silver Bullet (a Nexus comment, 2026-12-15).
    if #cand == 0 then
        for i = 1, #P.lib.list do
            local id = P.lib.list[i].id
            if usable(P, id) then cand[#cand + 1] = id end
        end
    end
    if #cand == 0 then return nil end
    if #cand >= 2 and P.last_random then
        local out = {}
        for i = 1, #cand do if cand[i] ~= P.last_random then out[#out + 1] = cand[i] end end
        cand = out
    end
    local id = cand[min(#cand, floor(P.rng() * #cand) + 1)]
    P.last_random = id
    return id
end

local function engage(P, resume_id)
    -- resume_id: a fight resuming after its outro (game.battle_signal's RESUME_S) keeps the track it had, even on Random
    local id = (resume_id and usable(P, resume_id)) and resume_id or M.pick_track(P)
    if not id then P.err = "no music tracks found: run \"Extract DMC5 Music.bat\" from the DHW Music Extractor, or put your own songs in reframework\\my_music"; plog(P, "none", "music: " .. P.err); return false end
    local T, why = build_track(P, id)
    if not T then
        -- 2026-12-16 (0.2.1): a track that can't be built is marked bad (once in the log) and one more pick is tried that
        -- skips it; before, the fight stayed silent with Wilds' own music muted
        P.bad = P.bad or {}
        P.bad[id] = true
        P.err = why; plog(P, "build:" .. id, "music: " .. why)
        local id2 = M.pick_track(P)
        if id2 and id2 ~= id then
            T, why = build_track(P, id2)
            if T then id = id2 else P.bad[id2] = true; P.err = why; plog(P, "build:" .. id2, "music: " .. why) end
        end
        if not T then return false end
    end
    P.T = T
    P.vol_dirty = true   -- the group gain carries this track's makeup gain and head room
    P.music = new_layer("music", T.m.switch, T)
    P.riser = (T.riser_on_key and T.m.riser) and new_layer("riser", T.m.riser, T) or nil
    if P.riser then P.riser.node = T.riser_off end   -- DMC5 starts with the riser silent: coming in later gets the 2 s fade-in rule
    P.err = ""
    P.riser_latch = false
    plog(P, nil, "music: track " .. id .. " (" .. ((P.lib.by_id[id] or {}).title or T.m.title or "?") .. ", " .. (T.straight and "straight" or "dynamic") .. ")")
    return true
end

-- one layer: what hasn't started is dropped, what sounds fades out over fade_s (0 = cut)
local function fade_layer(P, L, now, fade_s)
    local q = L.queue
    local n, j = #q, 0
    for i = 1, n do
        local inst = q[i]
        if inst.state < 2 then drop_inst(P, inst, now)
        else
            set_cut(P, inst, now + fade_s, fade_s > 0 and fade_s or nil)
            j = j + 1; q[j] = inst
        end
    end
    for i = j + 1, n do q[i] = nil end
    L.node, L.cursor = nil, nil
end

-- (0.2.5) The track gives way to another one: its layers fade out in P.ghosts while the next engages.
M.SWAP_FADE_S = 1.5     -- as DMC5's own cut at a cart / quest end
local function retire(P, now, fade_s)
    P.ghost_gain = M.group_gain(P.volume, P.T, P.own_volume)
    for i = 1, 2 do
        local L = (i == 1) and P.music or P.riser
        if L then
            fade_layer(P, L, now, fade_s)
            if #L.queue > 0 then P.ghosts[#P.ghosts + 1] = L end
        end
    end
    P.T, P.music, P.riser = nil, nil, nil
    P.drop_at = nil
end

-- the group's gain belongs to the new track now: the fading voices are scaled so they don't jump in level
local function match_ghosts(P)
    local g = M.group_gain(P.volume, P.T, P.own_volume)
    if g <= 0 or not P.ghost_gain then return end
    local k = P.ghost_gain / g
    for _, L in ipairs(P.ghosts) do
        for _, inst in ipairs(L.queue) do
            for _, sr in ipairs(inst.stems) do
                if sr.handle and sr.last then
                    sr.last = min(1.0, sr.last * k)
                    pcall(A(P).set_voice_volume, sr.handle, sr.last)
                end
            end
        end
    end
end

local function service_ghosts(P, now)
    local gs = P.ghosts
    local n, j = #gs, 0
    for i = 1, n do
        local L = gs[i]
        service_layer(P, L, now)
        if #L.queue > 0 then j = j + 1; gs[j] = L end
    end
    for i = j + 1, n do gs[i] = nil end
end

local function layers_empty(P)
    if P.music and (#P.music.queue > 0 or P.music.cursor) then return false end
    if P.riser and (#P.riser.queue > 0 or P.riser.cursor) then return false end
    return true
end

local function apply_state(P, now, rank)
    local want = P.want
    local T = P.T
    if want == "pre" and T and (P.state == "outro" or P.state == "off") then
        -- (0.2.5) a new fight while the last one's track still ends: it gets its own pick (a new Random one, or the theme
        -- changed meanwhile). The same track again restarts with its own rules below, as before.
        local id = M.pick_track(P)
        if not id then P.want = P.state; return end      -- nothing playable: the old track just ends
        if id ~= T.id then
            retire(P, now, M.SWAP_FADE_S)
            if not engage(P, id) then P.want, P.state, P.test = "off", "off", nil; return end
            match_ghosts(P)
            T = P.T
        end
    end
    if want == "pre" or want == "combat" then
        if not T then
            -- "combat" with nothing loaded only comes from a resume (a fresh fight starts with "pre")
            if not engage(P, want == "combat" and P.resume_id or nil) then
                P.want, P.state, P.test = "off", "off", nil   -- (0.2.4) the test too: left on, it blocked later fights' music
                return
            end
            T = P.T
        end
        if want == "pre" then P.riser_latch = false end
        -- a fresh start (engage, pre-combat -> combat, back from an outro) takes p as it is: no glide from 0
        if P.state ~= "combat" then P.pa = (M.THEME_MODE[T.id] == "boss" or T.phase_driven) and 0.0 or P.p end
        P.drop_at = nil
        local key = (want == "pre") and T.pre_key or T.combat_key[rank + 1]
        switch_to(P, P.music, key, now)
        P.state = want
        return
    end
    if not T then P.state, P.want = "off", "off"; return end
    -- outro / off / silence: only meaningful while something plays
    local key = (want == "outro") and T.outro_key or (want == "silence" and T.silence_key or T.off_key)
    switch_to(P, P.music, key, now)
    if P.riser then switch_to(P, P.riser, T.riser_off, now) end
    P.state = (want == "outro") and "outro" or "off"
    if want ~= "outro" then P.want = "off" end
end

-- ------------------------------------------------------------------ public control

-- state: "off" | "pre" | "combat" | "outro" | "silence" (silence = cart / quest end: a 1.5 s fade)
function M.set_battle(P, state)
    -- 2026-12-16 (0.2.1): an outro only follows a fight that is playing (or about to): after a cart / quest end (silence, off)
    -- the game's delayed outro (OUTRO_HOLD_S) would have played the stinger over nothing
    if state == "outro" and not (P.state == "pre" or P.state == "combat" or P.want == "pre" or P.want == "combat") then return end
    if state == "off" or state == "pre" or state == "combat" or state == "outro" or state == "silence" then P.want = state end
end

-- quest end / cart / script events: stop with the track's own fade
function M.end_battle(P)
    P.test = nil
    if P.state ~= "off" or P.want ~= "off" then P.want = "silence" end
end

function M.test_start(P)
    if P.bad and next(P.bad) ~= nil then clear_bad(P) end   -- (0.2.5) Play tries a broken track again
    P.test = { t0 = nil }
    P.want = "pre"
end

function M.test_stop(P)
    if not P.test then return end
    P.test = nil
    if P.state == "pre" or P.state == "combat" then P.want = "outro" end
end

-- everything fades out over fade_s (0 = cut) and is released as it ends
function M.stop_all(P, fade_s)
    P.test, P.want, P.state = nil, "off", "off"
    local ok, now = pcall(function() return A(P).time() end)
    if not ok or type(now) ~= "number" then now = 0.0 end
    fade_s = fade_s or 0.0
    for _, L in ipairs({ P.music or false, P.riser or false }) do
        if L then fade_layer(P, L, now, fade_s) end
    end
    for i = 1, #P.ghosts do fade_layer(P, P.ghosts[i], now, fade_s) end
end

-- script reset: stop and unload at once
function M.shutdown(P)
    P.test, P.want, P.state = nil, "off", "off"
    local a = A(P)
    if type(a) == "table" and type(a.unload) == "function" then
        for name in pairs(P.streams) do pcall(a.unload, name) end
    end
    P.streams, P.nstreams = {}, 0
    P.T, P.music, P.riser = nil, nil, nil
    P.ghosts = {}
end

function M.busy(P)
    return P.T ~= nil or P.want ~= "off" or P.test ~= nil or #P.ghosts > 0
end

-- ------------------------------------------------------------------ the frame

function M.update(P, t, rank, gauge)
    if P.T == nil and P.want == "off" and #P.ghosts == 0 then return end
    local ok_av = M.available(P)
    if not ok_av then P.want, P.state, P.test = "off", "off", nil; return end
    local a = A(P)
    local okt, now = pcall(a.time)
    if not okt or type(now) ~= "number" then
        P.err = "dhw_audio.time failed"; plog(P, "time", "music: " .. P.err)
        -- 2026-12-16 (0.2.1): stop what plays (a 0.5 s fade) instead of only clearing the fields, which left it unmanaged
        M.stop_all(P, 0.5)
        return
    end
    if rank == nil or rank < 0 then rank = 0 elseif rank > 7 then rank = 7 end
    rank = floor(rank)
    if gauge == nil or gauge < 0 then gauge = 0.0 elseif gauge > 1 then gauge = 1.0 end
    -- DMC5 (confirmed live): p = rank + fill, but S, SS and SSS share one 3000-point scale, so their fill counts a third
    local p = rank + gauge
    if rank >= 5 then p = rank + gauge / 3 end
    P.p, P.rank = p, rank
    P.fill_ahead = M.FILL_AHEAD
    P.loads_left = M.LOADS_PER_FRAME

    if P.vol_dirty and (P.T or P.want ~= "off") then
        P.vol_dirty = false
        pcall(a.set_group_volume, M.GROUP, M.group_gain(P.volume, P.T, P.own_volume))
    end
    local test = P.test
    if test then
        if test.t0 == nil then test.t0 = t end
        if P.want == "pre" and P.state == "pre" and t - test.t0 >= M.TEST_COMBAT_AFTER then P.want = "combat" end
    end
    if P.T and P.T.phase_driven and P.follow == "monster" then rank = M.PHASE_RANK[P.phase] or 0 end
    if #P.ghosts > 0 then service_ghosts(P, now) end
    if P.want ~= P.state then apply_state(P, now, rank) end
    local T = P.T
    if not T then return end
    if T.phase_driven and P.follow == "monster" then rank = M.PHASE_RANK[P.phase] or 0 end   -- engaged this frame
    local boss = M.THEME_MODE[T.id] == "boss" or T.phase_driven
    if boss then P.p = 0.0; p = 0.0 end   -- boss mode: the RTPC stays 0 (rank still switches low / high)
    -- the value the stems hear glides toward p (P_RISE / P_FALL units per second of the audio clock)
    local pa = P.pa
    if P.pa_t and pa ~= p then
        local dt = now - P.pa_t
        if dt > 0 then
            if p > pa then pa = min(p, pa + M.P_RISE * dt) else pa = max(p, pa - M.P_FALL * dt) end
        end
    else
        pa = p
    end
    P.pa, P.pa_t = pa, now
    local ML, RL = P.music, P.riser
    if P.state == "combat" and not T.straight then
        local tgt = T.combat_key[rank + 1]
        local high = T.combat_key[6]
        if tgt ~= ML.node and now >= ML.sync_until then
            if P.drop_at then
                -- a held drop: commit it DROP_HOLD before its sync point (same cue: nothing new has started since)
                if now >= P.drop_at - M.DROP_HOLD then P.drop_at = nil; switch_to(P, ML, tgt, now) end
            elseif ML.node == high and tgt ~= high and M.DROP_HOLD > 0 then
                local sync = sync_of(P, ML, tgt, now)
                if sync - now > M.DROP_HOLD then
                    P.drop_at = sync
                    P.stats.drops_held = (P.stats.drops_held or 0) + 1
                else
                    switch_to(P, ML, tgt, now)
                end
            else
                switch_to(P, ML, tgt, now)
            end
        elseif P.drop_at and tgt == ML.node then
            P.drop_at = nil     -- back at S before the drop was due: the high section carries on
            P.stats.drops_cancelled = (P.stats.drops_cancelled or 0) + 1
        end
    end
    if RL and P.state ~= "off" then
        -- Riser (DMC5, confirmed live): on from the start of full combat through A; off at the next bar once S is reached
        -- (the high playlist); it stays off through drops below S and comes back only when the first segment of the low
        -- playlist plays again (after the high -> low transition segment). RISER_WAIT_LOW: every theme, Subhuman too.
        if P.state == "combat" and (M.RISER_WAIT_LOW or (M.RISER_REARM[T.id] or "marker") == "marker") then
            if rank >= 5 then
                P.riser_latch = true
            elseif P.riser_latch then
                local cur = current(ML, now)
                if cur and ML.node == T.combat_key[rank + 1] and cur.owner == ML.node then P.riser_latch = false end
            end
        end
        local tgt = T.riser_off
        if P.riser_on and P.state == "combat" and rank >= 1 and not P.riser_latch and not boss then tgt = T.riser_on_key[rank + 1] or T.riser_off end
        if tgt ~= RL.node and now >= RL.sync_until then switch_to(P, RL, tgt, now) end
    end
    fill(P, ML, now)
    service_layer(P, ML, now)
    if RL then fill(P, RL, now); service_layer(P, RL, now) end
    if T.broken then
        -- (0.2.5) its audio can't be loaded: marked bad like a track that can't be built. Random picks another one next frame;
        -- a fixed theme leaves the fight to Wilds' own music (can_play is false now). Before, both stayed silent.
        P.bad = P.bad or {}
        P.bad[T.id] = true
        plog(P, "build:" .. T.id, "music: the audio files of " .. T.id .. " can't be loaded (" .. P.err .. "): track skipped")
        local again = P.state == "pre" or P.state == "combat"
        retire(P, now, 0.5)
        P.resume_id = nil
        P.state = "off"
        if not again then P.want = "off" end
        return
    end
    if now - P.rtpc_t >= M.RTPC_PERIOD or abs(pa - P.rtpc_p) > M.RTPC_DELTA then
        P.rtpc_t, P.rtpc_p = now, pa
        if not T.straight then
            rtpc_layer(P, ML, now, pa)
            if RL then rtpc_layer(P, RL, now, pa) end
        end
    end
    if (P.state == "outro" or P.state == "off") and layers_empty(P) then
        -- finished: free the manifest; an engage later loads again (a resume loads this track again)
        P.resume_id = T.id
        P.T, P.music, P.riser = nil, nil, nil
        P.state, P.want = "off", "off"
    end
end

-- text for the menu
function M.status(P)
    local ok, why = M.available(P)
    if not ok then return "unavailable: " .. why end
    local s = P.state
    if P.T then
        local nq = (P.music and #P.music.queue or 0) + (P.riser and #P.riser.queue or 0)
        s = s .. ", track " .. P.T.id .. ", " .. nq .. " segments queued, " .. P.nstreams .. " streams"
    end
    if P.err ~= "" then s = s .. " | " .. P.err end
    return s
end

return M
