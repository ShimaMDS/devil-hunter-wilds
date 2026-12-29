-- Tests of the B4 music player (music.lua) against a fake dhw_audio 1.2.0 and a fake clock.
-- Uses the real manifests in ..\..\reframework\data\DevilHunterWilds\music\ (the extracted DMC5 tracks) when present, and
-- compares the scheduler with the reference log of tools\music\preview_mix.py (art\sound\dmc5-music\preview_nero.txt).
-- Run from .claude\dhw:  lua54 tests\music_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local music = require("DevilHunterWilds.music")
-- The cases below check the plain DMC5 port; the smoother blends of 2026-12-13 (P_RISE / P_FALL glide, RISER_WAIT_LOW,
-- DROP_HOLD) are switched off for them and tested on their own at the end ("smooth: ...").
local SMOOTH = { P_RISE = music.P_RISE, P_FALL = music.P_FALL, RISER_WAIT_LOW = music.RISER_WAIT_LOW, DROP_HOLD = music.DROP_HOLD }
local function dmc5_exact(on)
    if on then music.P_RISE, music.P_FALL, music.RISER_WAIT_LOW, music.DROP_HOLD = 1e9, 1e9, false, 0
    else for k, v in pairs(SMOOTH) do music[k] = v end end
end
dmc5_exact(true)

local cases, skipped = 0, 0
local function check(cond, what)
    if not cond then error("FAIL: " .. what, 2) end
end
local function eq(a, b, what)
    if a ~= b then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function near(a, b, tol, what)
    if type(a) ~= "number" or math.abs(a - b) > tol then error(("FAIL: %s (got %s, want %s +- %s)"):format(what, tostring(a), tostring(b), tostring(tol)), 2) end
end
local function case(name, fn)
    cases = cases + 1
    fn()
    print("  ok    " .. name)
end

-- ------------------------------------------------------------------ a small JSON reader (manifests are plain JSON)

local function decode(s)
    local i = 1
    local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
    local val
    local function str()
        local out, j = {}, i + 1
        while true do
            local c = s:sub(j, j)
            if c == '"' then i = j + 1; return table.concat(out) end
            if c == "\\" then
                local n = s:sub(j + 1, j + 1)
                if n == "u" then out[#out + 1] = utf8.char(tonumber(s:sub(j + 2, j + 5), 16)); j = j + 6
                else out[#out + 1] = ({ n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" })[n] or n; j = j + 2 end
            else out[#out + 1] = c; j = j + 1 end
        end
    end
    val = function()
        ws()
        local c = s:sub(i, i)
        if c == "{" then
            local t = {}
            i = i + 1; ws()
            if s:sub(i, i) == "}" then i = i + 1; return t end
            while true do
                ws(); local k = str(); ws(); i = i + 1  -- ':'
                t[k] = val(); ws()
                local d = s:sub(i, i); i = i + 1
                if d == "}" then return t end
            end
        elseif c == "[" then
            local t = {}
            i = i + 1; ws()
            if s:sub(i, i) == "]" then i = i + 1; return t end
            while true do
                t[#t + 1] = val(); ws()
                local d = s:sub(i, i); i = i + 1
                if d == "]" then return t end
            end
        elseif c == '"' then return str()
        elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
        elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
        elseif s:sub(i, i + 3) == "null" then i = i + 4; return nil
        else
            local num = s:match("^-?[%d.]+[eE]?[+-]?%d*", i)
            i = i + #num
            return math.tointeger(tonumber(num)) or tonumber(num)
        end
    end
    return val()
end

local DATA_ROOT = "../../reframework/data/"
local manifests = {}
local function load_manifest(rel)
    if manifests[rel] ~= nil then return manifests[rel] or nil end
    local f = io.open(DATA_ROOT .. rel, "rb")
    if not f then manifests[rel] = false; return nil end
    local s = f:read("a"); f:close()
    local m = decode(s)
    -- the level cases below check the mix math at gain 0; normalize_music.py's makeup gain has its own case
    if type(m) == "table" then m.mix_gain_db = nil end
    manifests[rel] = m
    return manifests[rel]
end
local HAVE_REAL = load_manifest("DevilHunterWilds/music/nero/manifest.json") ~= nil

local function deep_copy(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = deep_copy(v) end
    return c
end

-- ------------------------------------------------------------------ fakes

local function fake_api(env)
    local a = { calls = {}, handles = {}, nh = 0, loaded = {}, load_log = {}, unload_log = {}, vol_calls = 0, group = nil,
        bad_play = 0, stops = {} }
    a.time = function() return env.now end
    a.load_stream = function(name, path, voices)
        a.loaded[name] = path
        local l = a.load_log[name]; if not l then l = {}; a.load_log[name] = l end
        l[#l + 1] = { env.now, path, voices }
        return true
    end
    a.unload = function(name)
        local l = a.unload_log[name]; if not l then l = {}; a.unload_log[name] = l end
        l[#l + 1] = env.now
        a.loaded[name] = nil
        return true
    end
    a.play_at = function(name, t, vol, fade, off)
        if not a.loaded[name] then a.bad_play = a.bad_play + 1; return nil, "not loaded" end
        a.nh = a.nh + 1
        a.handles[a.nh] = { name = name, t = t, vol = vol, fade = fade, off = off or 0, call_time = env.now }
        return a.nh
    end
    a.stop_at = function(h, t, fade)   -- plugin 1.2.0: one fader slot (the latest command wins); a fade longer than the time left is shortened
        local hd = a.handles[h]
        if not hd then return false end
        if not fade or fade <= 0 then a.hard_stops = (a.hard_stops or 0) + 1 end
        hd.stop, hd.stop_fade, hd.stop_call = t, fade, env.now
        if fade and t - env.now < fade then hd.stop_fade = math.max(0, t - env.now) end
        return true
    end
    a.set_voice_volume = function(h, v)
        a.vol_calls = a.vol_calls + 1
        a.handles[h].vol = v
        return true
    end
    a.set_group_volume = function(n, v) a.group = v; return true end
    a.length_frames = function() return 48000 * 30 end
    return a
end

local function new_env(opts)
    opts = opts or {}
    local env = { now = 0.0, i = 0, rank = 0, gauge = 0.0, events = {}, ei = 1, trace = {}, logs = {} }
    env.api = opts.api or fake_api(env)
    local seed = opts.seed or 12345
    env.P = music.new({
        api = env.api,
        load_json = opts.load_json or function(rel) return load_manifest(rel) end,
        glob = opts.glob or false,
        rng = opts.rng or function() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end,
        log = function(m) env.logs[#env.logs + 1] = m end,
        trace = env.trace,
        lead = opts.lead,
    })
    env.P.glob = nil
    env.P.theme = opts.theme or "nero"
    return env
end

-- events: { {t, state, rank, gauge}, ... } sorted; frames at 60 Hz of the fake clock
local function run_until(env, t1, extra)
    local P = env.P
    while true do
        local t = env.i / 60
        if t > t1 + 1e-9 then break end
        env.now = t
        while env.events[env.ei] and env.events[env.ei][1] <= t + 1e-9 do
            local e = env.events[env.ei]
            if e[2] then music.set_battle(P, e[2]) end
            if e[3] then env.rank, env.gauge = e[3], e[4] or 0.0 end
            env.ei = env.ei + 1
        end
        if extra then extra(env, t) end
        music.update(P, t, env.rank, env.gauge)
        env.i = env.i + 1
    end
end

local function filter(trace, kind, layer)
    local out = {}
    for _, e in ipairs(trace) do
        if e.kind == kind and (layer == nil or e.layer == layer) then out[#out + 1] = e end
    end
    return out
end

local function handles_of(env, seg_file_pat)
    local out = {}
    for h = 1, env.api.nh do
        if env.api.handles[h].name:find(seg_file_pat, 1, true) then out[#out + 1] = env.api.handles[h] end
    end
    return out
end

-- ------------------------------------------------------------------ synthetic checks that need no extracted files

case("curve_at: Wwise curve points, Constant holds, Linear interpolates, clamps at both ends", function()
    local pts = { { 0, 1.0, "Constant" }, { 4.0, 1.0, "Linear" }, { 4.6, 0.3, "Linear" }, { 5.0, 0.0, "Constant" }, { 7.0, 0.0, "Linear" } }
    eq(music.curve_at(pts, -1), 1.0, "before the first point")
    eq(music.curve_at(pts, 2), 1.0, "constant stretch")
    near(music.curve_at(pts, 4.3), 0.65, 1e-9, "linear")
    eq(music.curve_at(pts, 9), 0.0, "after the last point")
    local step = { { 0, 0.0, "Constant" }, { 3, 1.0, "Constant" } }
    eq(music.curve_at(step, 2.9), 0.0, "constant holds the left value")
end)

case("ids: integer and float JSON ids give the same key", function()
    eq(music.ik(5), "5"); eq(music.ik(5.0), "5"); eq(music.ik(790600267.0), "790600267"); eq(music.ik(nil), nil, "nil")
end)

case("old plugin (no play_at / set_group_volume): the feature disables itself, one log line, no calls", function()
    local env = new_env({ api = { time = function() return 0 end, load_stream = function() return true end } })
    music.set_battle(env.P, "pre")
    run_until(env, 2)
    local ok, why = music.available(env.P)
    check(not ok and why:find("too old", 1, true), "reported: " .. tostring(why))
    eq(#env.logs, 1, "one log line"); check(env.logs[1]:find("music disabled", 1, true), env.logs[1])
    eq(env.P.want, "off", "stays off"); check(music.status(env.P):find("unavailable", 1, true), "status says unavailable")
    local env2 = new_env({ api = {} })
    music.set_battle(env2.P, "pre"); run_until(env2, 1)
    eq(#env2.logs, 1, "no table of functions: one line too")
end)

-- ------------------------------------------------------------------ library and Random

local function stub_lib()
    -- every known id installed, with stub manifests (enough for the scan)
    local env = new_env({ load_json = function(rel)
        local id = rel:match("music/([^/]+)/manifest.json")
        return { format = "dhw-music-1", title = "T " .. id, character = "C", nodes = {}, states = {}, type = (id == "nero" or id == "dante" or id == "v" or id == "vm") and "dynamic" or "straight",
            riser = (id == "nero") and {} or nil }
    end })
    music.scan_all(env.P)
    return env
end

case("library: scan finds the known ids, sorted in the known order; glob results are used when given", function()
    local env = stub_lib()
    eq(#env.P.lib.list, 21, "21 known tracks"); eq(env.P.lib.list[1].id, "nero", "Nero first"); eq(env.P.lib.list[4].id, "vm", "Bury the Light fourth")
    check(env.P.scan.done, "scan done")
    local probes = {}
    local env2 = new_env({ load_json = function(rel) probes[#probes + 1] = rel; return { format = "dhw-music-1", title = "X", nodes = {}, states = {} } end })
    env2.P.glob = function(pat) return { "DevilHunterWilds\\music\\mytrack\\manifest.json", "DevilHunterWilds\\music\\nero\\manifest.json" } end
    music.scan_all(env2.P)
    eq(#env2.P.lib.list, 2, "only the globbed ones are probed"); check(env2.P.lib.by_id.mytrack ~= nil, "an unknown extracted track is offered too")
    eq(env2.P.lib.list[1].id, "nero", "known order first")
end)

-- ------------------------------------------------------------------ 0.2.4: the player's own songs

local JP = utf8.char(0x6B8B, 0x9177) .. ".mp3"
local function own_env(files, opts)
    opts = opts or {}
    local env = new_env({ load_json = opts.load_json or function() return nil end, theme = opts.theme or "random" })
    env.files = files
    env.api.list_files = function(dir) env.dir = dir; if not env.files then return false, "no folder" end return env.files end
    env.api.length = function(name) return (opts.len and opts.len[env.api.loaded[name]:match("[^/]+$")]) or 30.0 end
    music.scan_all(env.P)
    return env
end

case("own songs: listed after DMC5's tracks with ids the settings keep; other files are left out", function()
    local settings = require("DevilHunterWilds.settings")
    local env = own_env({ "b.mp3", "Song.FLAC", "READ ME.txt", "Song.mp3", JP, "x.m4a", "noext", "a ## b.ogg" },
        { load_json = function(rel) return rel:find("music/nero/", 1, true) and { title = "N", nodes = {}, states = {} } or nil end })
    local L = env.P.lib.list
    eq(env.dir, "reframework/my_music", "the folder"); eq(env.P.own.count, 5, "five songs"); eq(env.P.own.skipped, 1, "the m4a is counted")
    eq(#L, 6, "and Nero"); eq(L[1].id, "nero", "DMC5 first")
    local pool, labels = {}, {}
    for i = 2, #L do
        check(L[i].own, "own"); check(not labels[L[i].label], "labels differ: " .. L[i].label); labels[L[i].label] = true
        check(not L[i].label:find("##", 1, true), "no imgui id marker in a label"); pool[#pool + 1] = L[i].id
    end
    local v = settings.sanitize({ music_theme = pool[1], music_random_pool = pool })
    eq(v.music_theme, pool[1], "saved as the theme"); eq(#v.music_random_pool, 5, "saved in the pool")
    eq(#music.missing_themes(env.P), 3, "with DMC5 tracks the missing-theme hint stays")
    eq(#music.missing_themes(own_env({ "b.mp3" }).P), 0, "only own songs: no hint about DMC5")
end)

case("own songs: starts with the fight, loops end to start with no gap at any rank, fades out over 5.3 s, stream released", function()
    local env = own_env({ JP })
    check(music.can_play(env.P), "one own song is enough to play")
    env.events = { { 0.0, "pre", 0, 0.0 }, { 4.0, "combat", 0, 0.0 }, { 20.0, nil, 5, 0.5 }, { 50.0, nil, 2, 0.5 }, { 70.0, "outro" } }
    run_until(env, 69.0)
    local h = env.api.handles
    eq(env.api.nh, 3, "three passes in 69 s, no restart at combat or at a rank change")
    near(h[2].t - h[1].t, 30, 1e-6, "second pass on the first one's end"); near(h[3].t - h[2].t, 30, 1e-6, "third")
    eq(h[1].off, 0.0, "from the start of the file"); near(h[1].vol, 10 ^ (music.OWN_DB / 20), 1e-9, "brought down to the DMC5 level")
    local name = "dhw_music/" .. music.own_id(JP) .. "/song"
    eq(env.api.loaded[name], "reframework/my_music/" .. JP, "path"); eq(#env.api.load_log[name], 1, "loaded once")
    run_until(env, 80.0)
    near(h[3].stop, 70 + music.LEAD + 5.3, 0.05, "faded out"); near(h[3].stop_fade, 5.3, 0.05, "over 5.3 s")
    eq(env.P.T, nil, "finished"); eq(env.P.nstreams, 0, "no stream left"); eq(env.api.loaded[name], nil, "unloaded")
    music.set_battle(env.P, "pre"); run_until(env, 82.0)
    eq(env.api.nh, 4, "the next fight plays it again"); eq(#env.api.load_log[name], 2, "loaded again")
    music.end_battle(env.P); run_until(env, 90.0); near(h[4].stop_fade, 1.5, 0.05, "a cart / quest end: 1.5 s")
end)

case("own songs: the own volume scales only them, at once", function()
    near(music.group_gain(100, { gain_db = 0, head_db = 0, own = true }, 50), 0.5, 1e-9, "own")
    near(music.group_gain(100, { gain_db = 0, head_db = 0 }, 50), 1.0, 1e-9, "DMC5's: untouched")
    local env = own_env({ "a.mp3" })
    local v = { music_volume = 100, music_own_volume = 100, music_theme = "random", music_random_pool = {} }
    music.configure(env.P, v); music.set_battle(env.P, "combat"); run_until(env, 1.0); near(env.api.group, 1.0, 1e-9, "100")
    v.music_own_volume = 40; music.configure(env.P, v); run_until(env, 1.1); near(env.api.group, 0.4, 1e-9, "moved while it plays")
end)

case("own songs: a broken or too short file is skipped, alone it leaves Wilds' music; a refresh tries it again", function()
    local env = own_env({ "bad.mp3", "good.mp3", "tiny.wav" }, { len = { ["tiny.wav"] = 0.4 } })
    local load0 = env.api.load_stream
    env.api.load_stream = function(name, path, ...) if path:find("bad", 1, true) then return false, "invalid file" end return load0(name, path, ...) end
    for _, f in ipairs({ "bad.mp3", "tiny.wav" }) do
        env.P.theme = music.own_id(f)
        music.set_battle(env.P, "pre"); run_until(env, env.now + 0.5)
        eq(env.api.nh, 0, f .. ": nothing played"); eq(env.P.nstreams, 0, f .. ": nothing left loaded")
        check(not music.can_play(env.P), f .. ": Wilds keeps its music"); check(env.P.err:find(f, 1, true), "the menu names it: " .. env.P.err)
    end
    env.P.theme = "random"
    music.set_battle(env.P, "pre"); run_until(env, env.now + 0.5)
    eq(env.P.T and env.P.T.id, music.own_id("good.mp3"), "Random plays the good one")
    env.api.load_stream = load0
    music.scan_own(env.P)
    env.P.theme = music.own_id("bad.mp3"); check(music.can_play(env.P), "after a refresh it may try again")
end)

case("own songs: refresh adds and removes without touching the song that plays; no folder and an old plugin are told apart", function()
    local env = own_env({ "a.mp3" })
    local list = env.P.lib.list
    music.set_battle(env.P, "combat"); run_until(env, 1.0)
    env.files = { "b.mp3", "c.mp3" }; music.scan_own(env.P)
    eq(env.P.lib.list, list, "the same table (the menu holds it)"); eq(#list, 2, "a out, b and c in")
    run_until(env, 40.0); eq(env.api.nh, 2, "a.mp3 keeps looping to the end of the fight")
    env.files = nil; eq(music.scan_own(env.P).state, "none", "no folder"); eq(#list, 0, "empty")
    env.api.list_files = nil; eq(music.scan_own(env.P).state, "old", "a plugin before 1.2.3")
end)

-- ------------------------------------------------------------------ 0.2.4 fixes (synthetic: no extracted files needed)

-- a straight track of 8 s segments with four stems each
local function four_stems()
    local function seg()
        local st = {}
        for i = 1, 4 do st[i] = { file = "audio/s_" .. i .. ".flac", volume_db = 0, rtpc = {} } end
        return { type = "segment", silent = false, duration_ms = 8000, entry_ms = 0, exit_ms = 8000, cues_ms = {}, volume_db = 0, rtpc = {}, stems = st }
    end
    local by_rank = {}
    for _, r in ipairs({ "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" }) do by_rank[r] = 10 end
    return { format = "dhw-music-1", title = "Four", character = "X", type = "straight",
        rank_names = { "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" },
        states = { pre_combat = 10, outro = 11, off = 11, silence = 11, combat_by_rank = by_rank },
        switch = { meter = { tempo = 120, beats_per_bar = 4 }, props = { Volume = 0 }, rules = { { src = { -1 }, dst = { -1 }, src_sync = "Immediate",
            fade_out = { time_ms = 0, offset_ms = 0 }, fade_in = { time_ms = 0, offset_ms = 0 }, play_post_exit = true } } },
        nodes = {
            ["10"] = { type = "playlist", silent = false, volume_db = 0, items = { { item_id = 1, mode = "ContinuousSequence", loop = 1,
                children = { { item_id = 2, segment = 20, loop = 0 }, { item_id = 3, segment = 21, loop = 0 } } } } },
            ["20"] = seg(), ["21"] = seg(),
            ["11"] = { type = "playlist", silent = true, volume_db = 0, items = {} },
        } }
end

case("0.2.4: slow file loading: every stem of a segment still gets the same start and the same place in the file", function()
    local env = new_env({ load_json = four_stems })
    music.scan_all(env.P)
    local load0 = env.api.load_stream
    env.api.load_stream = function(...) env.now = env.now + 0.05; return load0(...) end   -- 0.2 s for the four
    env.events = { { 0.0, "combat", 3, 0.5 } }
    run_until(env, 1.0)
    check(env.api.nh >= 4, "four stems play")
    local first = env.api.handles[1]
    for h = 1, 4 do
        local hd = env.api.handles[h]
        near(hd.t, first.t, 1e-9, "same start"); near(hd.off, first.off, 1e-9, "same place in the file")
        check(hd.t >= hd.call_time + music.MIN_AHEAD - 1e-9, "scheduled ahead of the clock, not in the past")
    end
end)

case("0.2.4: with time to spare a segment loads one stem per frame; a due one loads whole", function()
    local env = new_env({ load_json = four_stems })
    music.scan_all(env.P)
    local n, worst = 0, 0
    local load0 = env.api.load_stream
    env.api.load_stream = function(name, ...) n = n + 1; return load0(name, ...) end
    env.events = { { 0.0, "combat", 3, 0.5 } }
    run_until(env, 0.0); eq(n, 4, "the first segment is due: all four at once")
    local seen = n
    run_until(env, 30.0, function() worst = math.max(worst, n - seen); seen = n end)
    check(worst <= 1, "later ones: at most one a frame (" .. worst .. ")")
    eq(env.api.bad_play, 0, "never played before it was loaded")
end)

case("0.2.4: no clock from the plugin (no sound device): can_play is false; a test that can't start lets go", function()
    local env = new_env({ load_json = four_stems })
    music.scan_all(env.P)
    check(music.can_play(env.P), "with a device")
    local time0 = env.api.time
    env.api.time = function() return false, "no device" end
    check(not music.can_play(env.P), "without: Wilds keeps its own music")
    env.api.time = time0
    local env2 = new_env({ load_json = function() return nil end })
    music.scan_all(env2.P)
    music.test_start(env2.P); run_until(env2, 0.5)
    eq(env2.P.test, nil, "the test is over"); eq(env2.P.want, "off", "nothing wanted")
end)

-- ------------------------------------------------------------------ 0.2.1 fixes (synthetic: no extracted files needed)

case("0.2.1: an outro is ignored unless a fight is on (cart / quest end, silence, idle)", function()
    local P = new_env().P
    music.set_battle(P, "outro"); eq(P.want, "off", "idle: ignored")
    P.want, P.state = "silence", "off"
    music.set_battle(P, "outro"); eq(P.want, "silence", "after a cart / quest end: ignored")
    music.set_battle(P, "pre"); eq(P.want, "pre", "pre still works")
    music.set_battle(P, "outro"); eq(P.want, "outro", "an outro after a fight that was starting")
    P.want, P.state = "combat", "combat"
    music.set_battle(P, "outro"); eq(P.want, "outro", "an outro after combat")
end)

-- ------------------------------------------------------------------ 0.2.5: a new fight over a fading track; missing audio
-- two small straight tracks that need no extracted files
local function mini_env(opts)
    opts = opts or {}
    local function man(id)
        local function rule(dst, ms) return { src = { -1 }, dst = { dst }, src_sync = "Immediate", play_post_exit = true,
            fade_out = { time_ms = ms, offset_ms = ms, curve = "Linear" }, fade_in = { time_ms = 0, offset_ms = 0 } } end
        local ranks = {}
        for _, n in ipairs({ "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" }) do ranks[n] = 1 end
        return { format = "dhw-music-1", title = "T " .. id, type = "straight", mix_gain_db = id == "dante" and 6 or 0,
            states = { pre_combat = 1, outro = 2, off = 2, silence = 3, combat_by_rank = ranks },
            switch = { meter = { tempo = 120, beats_per_bar = 4 }, props = {}, rules = { rule(-1, 0), rule(2, 5300), rule(3, 1500) } },
            nodes = { ["1"] = { type = "playlist", items = { { item_id = 1, segment = 10, loop = 0 } } },
                ["2"] = { type = "playlist", silent = true, items = {} }, ["3"] = { type = "playlist", silent = true, items = {} },
                ["10"] = { type = "segment", entry_ms = 0, exit_ms = 60000, duration_ms = 60000, volume_db = -6,
                    stems = { { file = "audio/" .. id .. "_main.flac", volume_db = 0 }, { file = "audio/" .. id .. "_two.flac", volume_db = 0 } } } } }
    end
    opts.load_json = function(rel)
        local id = rel:match("music/([^/]+)/manifest.json")
        return (id == "nero" or id == "dante" or id == "v") and man(id) or nil
    end
    local env = new_env(opts)
    music.scan_all(env.P)
    local real = env.api.load_stream
    env.gone = {}      -- file name patterns that can't be loaded
    env.api.load_stream = function(name, path, voices)
        for pat in pairs(env.gone) do if path:find(pat, 1, true) then return false, "file not found" end end
        return real(name, path, voices)
    end
    return env
end

case("0.2.5: a new fight while the old track ends plays the new theme at once; the old one fades out and is released", function()
    for _, wait in ipairs({ 0.5, 2.0, 4.5 }) do
        local env = mini_env(); local P = env.P
        env.events = { { 0.0, "pre", 0, 0 }, { 4.0, "combat", 0, 0 }, { 20.0, "outro" } }
        run_until(env, 20.0 + wait)
        eq(P.T.id, "nero", "the old track still ends")
        local old = env.api.handles[1]
        music.configure(P, { music_theme = "dante", music_volume = 100 })
        music.set_battle(P, "pre")
        run_until(env, 20.1 + wait)
        eq(P.T.id, "dante", "new theme after " .. wait .. " s"); eq(P.state, "pre", "from the top")
        eq(#handles_of(env, "dante_main"), 1, "it plays")
        check(old.stop and old.stop <= 20.1 + wait + music.SWAP_FADE_S and old.stop_fade > 0, "the old one fades, no cut")
        near(old.vol, 10 ^ (-12 / 20), 0.001, "6 dB more gain on the group: the fading voice is 6 dB lower, so no jump")
        run_until(env, 24.0 + wait)
        eq(#P.ghosts, 0, "nothing left of it"); eq(P.nstreams, 2, "only the new track's files are open")
        eq(env.api.loaded["dhw_music/nero/audio/nero_main.flac"], nil, "unloaded")
        eq(env.api.bad_play, 0, "no play without a stream"); eq(env.api.hard_stops, nil, "no hard stop")
    end
end)

case("0.2.5: Random picks a new track there; a resumed fight and an unchanged theme keep theirs", function()
    local env = mini_env({ theme = "random" }); local P = env.P
    P.pool = { "nero", "dante" }
    env.events = { { 0.0, "pre", 0, 0 }, { 4.0, "combat", 0, 0 }, { 10.0, "outro" } }
    run_until(env, 12.0)
    local first = P.T.id
    music.set_battle(P, "combat"); run_until(env, 13.0); eq(P.T.id, first, "the same fight resumes: same track")
    music.set_battle(P, "outro"); run_until(env, 14.0)
    music.set_battle(P, "pre"); run_until(env, 15.0); check(P.T.id ~= first, "a new fight: another pick")
    local e2 = mini_env(); local Q = e2.P
    e2.events = { { 0.0, "pre", 0, 0 }, { 10.0, "outro" }, { 12.0, "pre" } }
    run_until(e2, 13.0)
    eq(Q.T.id, "nero", "the same theme"); eq(#Q.ghosts, 0, "no swap"); eq(Q.state, "pre", "starts again")
end)

case("0.2.5: stop_all and shutdown during a swap leave nothing behind", function()
    for _, how in ipairs({ "stop", "shutdown" }) do
        local env = mini_env(); local P = env.P
        env.events = { { 0.0, "pre", 0, 0 }, { 10.0, "outro" } }
        run_until(env, 11.0); P.theme = "dante"; music.set_battle(P, "pre"); run_until(env, 11.2)
        eq(#P.ghosts, 1, "fading"); check(music.busy(P), "busy")
        if how == "stop" then music.stop_all(P, 0.3); run_until(env, 14.0) else music.shutdown(P) end
        eq(P.nstreams, 0, how .. ": streams released"); eq(next(env.api.loaded), nil, how .. ": all unloaded"); check(not music.busy(P), how .. ": idle")
    end
end)

case("0.2.5: a track whose audio files are gone: fixed = Wilds' own music and a reason in the menu; Random = another one", function()
    local env = mini_env(); local P = env.P
    env.gone.nero_ = true
    check(music.can_play(P) and music.problem(P) == nil, "not known before the first try")
    music.set_battle(P, "pre"); run_until(env, 1.0)
    check(P.T == nil and not music.can_play(P), "given up: Wilds' music isn't muted"); eq(P.state, "off", "off"); eq(P.want, "off", "off for good")
    check(music.problem(P):find("can't be played", 1, true), "the menu's reason: " .. tostring(music.problem(P)))
    local n = 0
    for _, l in ipairs(env.logs) do if l:find("track skipped", 1, true) then n = n + 1 end end
    eq(n, 1, "one log line")
    env.gone = {}
    music.test_start(P); run_until(env, 2.0); eq(P.T and P.T.id, "nero", "Play tries it again, now it works")
    -- Random: the other track of the pool, in the same fight
    local e2 = mini_env({ theme = "random", rng = function() return 0.0 end }); local Q = e2.P
    Q.pool = { "nero", "dante" }; e2.gone.nero_ = true
    music.set_battle(Q, "pre"); run_until(e2, 1.0)
    eq(Q.T and Q.T.id, "dante", "the next pick"); eq(Q.state, "pre", "still at the start"); check(music.can_play(Q), "can play")
    -- every track broken: ends, no endless loop
    local e3 = mini_env({ theme = "random" }); local W = e3.P
    e3.gone["audio/"] = true
    music.set_battle(W, "pre"); run_until(e3, 2.0)
    check(W.T == nil and W.want == "off" and not music.can_play(W), "all broken: off"); check(W.stats.loads <= 6, "each file tried once: " .. W.stats.loads)
    -- one stem of two missing: still plays
    local e4 = mini_env(); e4.gone.nero_two = true
    music.set_battle(e4.P, "pre"); run_until(e4, 1.0); eq(e4.P.T and e4.P.T.id, "nero", "a part missing: the rest plays")
end)

case("0.2.5: reasons for the menu: plugin, tracks, sound device, a theme that isn't installed", function()
    local env = mini_env(); local P = env.P
    eq(music.problem(P), nil, "all fine"); check(not music.theme_missing(P), "installed")
    P.theme = "vergil"; check(music.theme_missing(P), "not installed")
    P.theme = "nero"
    local t = env.api.time; env.api.time = function() return nil end
    check(music.problem(P):find("sound device", 1, true), "no device"); env.api.time = t
    P.lib.list, P.lib.by_id = {}, {}; check(music.problem(P):find("no tracks found", 1, true), "no tracks")
    P.avail, P.api = nil, false
    local keep = dhw_audio; dhw_audio = nil
    check(music.problem(P):find("not loaded", 1, true), "no plugin: " .. tostring(music.problem(P))); dhw_audio = keep
end)

-- a library whose manifests pass the scan but only those with a `switch` can be built (build_track needs one)
local function build_env(good, opts)
    opts = opts or {}
    opts.load_json = function(rel)
        local id = rel:match("music/([^/]+)/manifest.json")
        local m = { format = "dhw-music-1", title = "T " .. id, nodes = {}, states = {}, type = "dynamic" }
        if good[id] then m.switch = {} end
        return m
    end
    opts.rng = opts.rng or function() return 0.0 end
    local env = new_env(opts)
    music.scan_all(env.P)
    return env
end

case("0.2.1: a track that can't be built is marked bad, logged once, and Random picks another", function()
    local env = build_env({ dante = true })
    local P = env.P
    P.theme, P.pool = "random", { "nero", "dante" }
    music.set_battle(P, "pre")
    run_until(env, 0.5)
    check(P.T ~= nil and P.T.id == "dante", "engaged on the other track: " .. tostring(P.T and P.T.id))
    eq(P.bad.nero, true, "nero marked bad")
    local n = 0
    for _, l in ipairs(env.logs) do if l:find("manifest of nero", 1, true) then n = n + 1 end end
    eq(n, 1, "logged once")
    eq(music.pick_track(P), "dante", "pick_track skips the bad id from now on")
    check(music.can_play(P), "Random with one good track: can play")
end)

case("0.2.1: a fixed track that can't be built: no music, can_play false (Wilds' own music stays)", function()
    local env = build_env({ dante = true })
    local P = env.P
    P.theme = "nero"
    check(music.can_play(P), "can play before the first try")
    music.set_battle(P, "pre")
    run_until(env, 0.5)
    check(P.T == nil, "nothing engaged")
    eq(P.bad.nero, true, "marked bad")
    check(not music.can_play(P), "can_play false: the game's battle music is not muted")
    P.theme = "dante"
    check(music.can_play(P), "another fixed track: can play")
    P.theme = "random"; P.pool = { "nero" }
    check(music.can_play(P), "Random still has a good track")
    for _, e in ipairs(P.lib.list) do P.bad[e.id] = true end
    check(not music.can_play(P), "every installed track bad: false")
end)

case("0.2.1: a failed audio clock stops what plays (0.5 s fade) instead of leaving it unmanaged", function()
    local env = new_env()
    local P = env.P
    local stops = {}
    env.api.stop_at = function(h, t, fade) stops[#stops + 1] = { h, t, fade }; return true end
    local inst = { state = 2, stems = { { handle = 7 } }, start = 0, entry = 0, exit = 10, dur = 10 }
    P.T = { id = "x", nodes = {}, head_db = 0 }
    P.music = { queue = { inst }, name = "music" }
    P.want, P.state = "combat", "combat"
    env.api.time = function() error("clock gone") end
    music.update(P, 1.0, 0, 0.0)
    eq(P.want, "off", "want off"); eq(P.state, "off", "state off")
    eq(#stops, 1, "the playing voice got a stop command")
    near(stops[1][3], 0.5, 1e-9, "0.5 s fade")
    check(inst.cut ~= nil, "the playing instance is cut (it ends as its voices fade)")
end)

case("0.2.1: playlist cursor: a group without item_id works (it raised every frame)", function()
    local P = new_env().P
    local items = { { mode = "StepSequence", loop = 2, children = { { segment = 5, item_id = 11, loop = 1 }, { segment = 6, item_id = 12, loop = 1 } } },
        { mode = "StepRandom", avoid_repeat = true, loop = 1, children = { { segment = 7, item_id = 13, loop = 1 }, { segment = 8, item_id = 14, loop = 1 } } } }
    local cur = music.new_cursor(P, items)
    local _, s1 = cur(); local _, s2 = cur(); local _, s3 = cur()
    eq(s1, "5", "the sequence group's first step"); eq(s2, "6", "its second step")
    check(s3 == "7" or s3 == "8", "then the random group gave a segment")
    eq(cur(), nil, "and the playlist is over")
end)

case("0.2.1: the playlist loop stops when a whole pass yields no segment (no hang)", function()
    local P = new_env().P
    -- jumping into a parent whose children are all empty groups: nothing ever yields, so the infinite "keep visiting the
    -- enclosing group" loop must end after one pass (it spun forever before)
    local parent = { item_id = 10, children = { { item_id = 11, children = {} }, { item_id = 12, children = {} } } }
    local cur = music.new_cursor(P, { parent }, "11")
    eq(cur(), nil, "the cursor is over")
    eq(cur(), nil, "and stays over")
end)

case("0.2.1: bar_beat: a tempo-less meter falls back to the layer's tempo, then 120", function()
    local L = { meter = { beats_per_bar = 4 } }
    local bar, beat = music.bar_beat(L, { seg = { meter = {} } })
    near(beat, 0.5, 1e-9, "no tempo anywhere: 120 bpm"); near(bar, 2.0, 1e-9, "a bar of 4")
    L.meter.tempo = 90
    bar, beat = music.bar_beat(L, { seg = { meter = {} } })
    near(beat, 60 / 90, 1e-9, "the layer's tempo when the segment's meter has none")
    bar, beat = music.bar_beat(L, { seg = {} })
    near(beat, 60 / 90, 1e-9, "no segment meter: the layer's")
end)

case("library: titles, games and types from the real manifests", function()
    if not HAVE_REAL then skipped = skipped + 1; print("        (skipped: no extracted music)"); return end
    local env = new_env()
    music.scan_all(env.P)
    eq(#env.P.lib.list, 21, "21 tracks"); check(env.P.lib.by_id.nero.type == "dynamic" and env.P.lib.by_id.vergil.type == "straight", "types inferred")
    eq(env.P.lib.by_id.nero.label, "Nero - Devil Trigger", "character theme label")
    -- the Special Edition jukebox tracks: ids keep their old wrong names, the labels are the real ones
    eq(env.P.lib.by_id.vergil.label, "Vergil Battle-1 (DMC3 SE)", "jukebox 13")
    eq(env.P.lib.by_id.dmc3se_vergil_battle_1.label, "Beowulf Battle (DMC3)", "jukebox 14")
    eq(env.P.lib.by_id.dmc3_beowulf_battle.label, "Let's Just See (DMC4 SE)", "jukebox 15")
    eq(env.P.lib.by_id.dmc4se_lets_just_see.label, "Devils Never Cry HR/HM Ver. (DMC5 SE)", "jukebox 16")
    eq(env.P.lib.by_id.vm.label, "Vergil - Bury the Light (rank-driven)", "vm = Vergil's rank-driven Bury the Light")
    eq(env.P.lib.by_id.dmc1_public_enemy.label, "Public Enemy (DMC1)", "DMC1")
    eq(env.P.lib.by_id.dmc4_the_time_has_come.label, "The Time Has Come (DMC4)", "DMC4")
end)

case("names: old and new manifests of a Special Edition jukebox track get the same, real name; others keep theirs", function()
    local titles = { vergil = "Bury the Light", dmc3_battle_1 = "Battle-1" }
    local env
    local function load_json(rel)
        local id = rel:match("music/([^/]+)/manifest.json")
        if not titles[id] then return nil end
        return { format = "dhw-music-1", title = titles[id], character = "Devil May Cry 5 SE / Vergil combat music", nodes = {}, states = {},
            source = { event = id == "vergil" and "play_jukebox_13_battle" or "play_jukebox_07_battle" } }
    end
    for _, t in ipairs({ "Bury the Light", "Vergil Battle-1" }) do
        titles.vergil = t
        env = new_env({ load_json = load_json }); music.scan_all(env.P)
        eq(env.P.lib.by_id.vergil.label, "Vergil Battle-1 (DMC3 SE)", "manifest says " .. t)
        eq(env.P.lib.by_id.vergil.title, "Vergil Battle-1", "title too")
        eq(env.P.lib.by_id.dmc3_battle_1.title, "Battle-1", "another jukebox track is untouched")
    end
end)

case("names: settings saved with the wrong name move to the real Bury the Light once, later picks stick", function()
    local settings = dofile("src/reframework/autorun/DevilHunterWilds/settings.lua")
    local disk = { music_on = true, music_theme = "vergil", music_random_pool = { "nero", "vm", "vergil", "dmc3_battle_1" } }
    local io_ = { load = function() return disk end, dump = function(_, t) disk = t end }
    local S = settings.new(io_); settings.load(S)
    eq(S.v.music_theme, "vm", "theme moved"); eq(S.v.music_on, true, "the rest is kept")
    eq(table.concat(S.v.music_random_pool, ","), "nero,vm,dmc3_battle_1", "pool moved, no double")
    S.v.music_theme = "vergil"; settings.save(S)      -- the player now picks Vergil Battle-1 on purpose
    eq(disk.music_names, 2, "marker saved")
    local S2 = settings.new(io_); settings.load(S2)
    eq(S2.v.music_theme, "vergil", "a later pick is not moved again")
    disk = { music_theme = "dante", music_random_pool = { "nero" } }
    local S3 = settings.new(io_); settings.load(S3)
    eq(S3.v.music_theme, "dante", "other themes stay"); eq(#S3.v.music_random_pool, 1, "other pools stay")
    disk = nil
    local S4 = settings.new(io_); settings.load(S4)
    eq(table.concat(S4.v.music_random_pool, ","), "nero,dante,v,vm", "new install: the four character themes")
end)

case("Random: never the same twice with 2+ ticked, pool of one, empty pool = the four, unknown ids ignored, fixed theme wins", function()
    local env = stub_lib()
    local P = env.P
    P.theme, P.pool = "random", { "nero", "dante" }
    local last, seen = nil, {}
    for _ = 1, 60 do
        local id = music.pick_track(P)
        check(id ~= last, "no repeat: " .. tostring(id)); last = id; seen[id] = true
    end
    check(seen.nero and seen.dante and not seen.v, "both ticked tracks come up, nothing else")
    P.pool = { "v" }
    for _ = 1, 5 do eq(music.pick_track(P), "v", "pool of one repeats (nothing else to pick)") end
    P.pool = {}
    local four = {}
    for _ = 1, 80 do four[music.pick_track(P)] = true end
    check(four.nero and four.dante and four.v and four.vm and not four.vergil, "empty pool = the four character themes")
    P.pool = { "not_installed", "dmc3_battle_1", "dmc3_battle_1" }
    for _ = 1, 5 do eq(music.pick_track(P), "dmc3_battle_1", "uninstalled and duplicate ids ignored") end
    P.theme = "vm"; eq(music.pick_track(P), "vm", "fixed theme")
    P.theme = "gone"; check(music.pick_track(P) ~= nil, "a fixed theme that is not installed falls back to Random")
    P.theme, P.pool = "random", nil
    check(music.pick_track(P) ~= nil, "no pool at all: the four")
end)

case("Random without the character themes (bgm_ingame not extracted): any installed track, not always the first (Silver Bullet)", function()
    local env = new_env({ load_json = function(rel)
        if rel:find("/nero/") or rel:find("/dante/") or rel:find("/v/") or rel:find("/vergil/") or rel:find("/vm/") then return nil end
        return { format = "dhw-music-1", title = "X", nodes = {}, states = {} }
    end })
    local P = env.P
    music.scan_all(P)
    eq(P.lib.list[1].id, "silver_bullet", "Silver Bullet sorts first once the four and vm are missing")
    check(music.missing_four(P), "menu hint: the character themes are missing")
    P.theme, P.pool = "random", { "nero", "dante", "v", "vm" }   -- the default pool, none installed
    local seen, n = {}, 0
    for _ = 1, 200 do local id = music.pick_track(P); if not seen[id] then seen[id] = true; n = n + 1 end end
    check(n >= 10, "Random spreads over the installed tracks (" .. n .. " different)")
    local full = stub_lib()
    check(not music.missing_four(full.P), "no hint with the themes installed")
end)

case("missing character themes: warning fires for any one missing and names them; nothing when all are there", function()
    local full = stub_lib()
    eq(music.missing_warning(full.P), nil, "all installed: no warning")
    eq(#music.missing_themes(full.P), 0, "all installed: nothing missing")
    local env = new_env({ load_json = function(rel)
        if rel:find("/nero/") or rel:find("/dante/") then return nil end
        return { format = "dhw-music-1", title = "X", nodes = {}, states = {} }
    end })
    check(not music.missing_four(env.P), "no hint before the scan is done")
    music.scan_all(env.P)
    check(music.missing_four(env.P), "two of four missing: the hint fires")
    eq(music.missing_warning(env.P),
        "Not extracted: Devil Trigger, Subhuman. Verify DMC5's files in Steam (Bury the Light needs its latest update; a DMC5 music mod can also be in the way), then run the extractor again.",
        "the warning names the two")
    local one = new_env({ load_json = function(rel)
        if rel:find("/vm/") then return nil end
        return { format = "dhw-music-1", title = "X", nodes = {}, states = {} }
    end })
    music.scan_all(one.P)
    check(music.missing_warning(one.P):find("Not extracted: Bury the Light (Vergil).", 1, true), "one missing is enough")
    local none = new_env({ load_json = function() return nil end })
    music.scan_all(none.P)
    eq(music.missing_warning(none.P), nil, "nothing extracted at all: no theme warning (the 'no music tracks' message covers it)")
end)

case("scan: a globbed manifest that fails to load or lacks nodes / states is logged once, not dropped silently", function()
    local env = new_env({ load_json = function(rel)
        if rel:find("/bad/") then error("parse boom") end
        if rel:find("/nonodes/") then return { format = "x", states = {} } end
        if rel:find("/nostates/") then return { format = "x", nodes = {} } end
        return { format = "dhw-music-1", title = "X", nodes = {}, states = {} }
    end })
    env.P.glob = function() return { "DevilHunterWilds/music/bad/manifest.json", "DevilHunterWilds/music/nonodes/manifest.json",
        "DevilHunterWilds/music/nostates/manifest.json", "DevilHunterWilds/music/nero/manifest.json" } end
    music.scan_all(env.P)
    eq(#env.P.lib.list, 1, "only the good one is listed")
    local joined = table.concat(env.logs, "\n")
    check(joined:find("manifest skipped (bad): load failed", 1, true), "load failure logged")
    check(joined:find("manifest skipped (nonodes): no nodes", 1, true), "missing nodes logged")
    check(joined:find("manifest skipped (nostates): no states", 1, true), "missing states logged")
    eq(#env.logs, 3, "one line per bad file")
    -- without a glob (fallback over the known ids) absent files are expected: silent
    local env2 = new_env({ load_json = function() return nil end })
    music.scan_all(env2.P)
    eq(#env2.logs, 0, "fallback scan logs nothing")
end)

if not HAVE_REAL then
    print("music_test: extracted tracks not found under " .. DATA_ROOT .. "DevilHunterWilds/music; the scheduler cases are skipped")
    print(("music_test: %d cases ok (%d skipped)"):format(cases, skipped + 1))
    os.exit(0)
end

-- ------------------------------------------------------------------ the preview fight (Devil Trigger)

local DEFAULT = {   -- tools\music\preview_mix.py SCRIPTS['default']: time, battle state, rank param (rank + gauge)
    { 0, "on", 0.0 }, { 8, "on_fc", 1.0 }, { 30, "on_fc", 2.5 }, { 50, "on_fc", 3.6 }, { 65, "on_fc", 4.3 }, { 75, "on_fc", 4.9 },
    { 78, "on_fc", 5.0 }, { 100, "on_fc", 6.2 }, { 118, "on_fc", 3.0 }, { 140, "on_fc", 4.6 }, { 150, "on_fc", 5.1 },
    { 172, "off_outro", 5.1 },
}
local STATE = { on = "pre", on_fc = "combat", off_outro = "outro" }

local fight = new_env({ lead = 0 })   -- lead 0: sync points exactly as the offline preview computes them
for _, e in ipairs(DEFAULT) do
    local rank = math.floor(e[3])
    fight.events[#fight.events + 1] = { e[1], STATE[e[2]], rank, e[3] - rank }
end
run_until(fight, 195)
local FA = fight.api

case("preview fight: switches and segment entry times equal the offline preview's log (preview_nero.txt)", function()
    local f = io.open("art/sound/dmc5-music/preview_nero.txt", "r")
    if not f then skipped = skipped + 1; print("        (skipped: no preview log)"); return end
    local want_sw, want_seg = {}, { music = {}, riser = {} }
    for line in f:lines() do
        local layer, from, to, at, mode, fade = line:match("^%s*[%d.]+ s%s+(%a+)%s+switch (%S+) %-> (%S+) at ([%d.]+) s %((%a+), fade%-out (%d+) ms")
        if layer then
            if from ~= "None" then
                local sy = tonumber(at)
                -- the log predates the riser rule confirmed in DMC5: after a drop it returns with the first low segment
                -- (144.5 here: 141.5 cue + the 3 s transition), not at the hit (118)
                if layer == "riser" and sy == 118.0 then sy = 144.5 end
                if layer == "riser" and sy == 151.0 then sy = 150.5 end   -- its riser segment now enters at 144.5, so its bars fall 0.5 s earlier
                want_sw[#want_sw + 1] = { layer = layer, to = to, sync = sy, mode = mode, fade = tonumber(fade) / 1000 }
            end
        else
            local l2, entry = line:match("^%s*[%d.]+ s%s+(%a+)%s+seg %d+ %(%S+%) entry at ([%d.]+) s")
            if l2 and tonumber(entry) <= (l2 == "riser" and 117 or 172.5) then local t = want_seg[l2]; t[#t + 1] = tonumber(entry) end
        end
    end
    f:close()
    local got_sw = {}
    for _, e in ipairs(filter(fight.trace, "switch")) do
        if e.from ~= nil then got_sw[#got_sw + 1] = e end
    end
    eq(#got_sw, #want_sw, "number of switches (not counting the first of each layer)")
    for i = 1, #want_sw do
        local w, g = want_sw[i], got_sw[i]
        eq(g.layer, w.layer, "switch " .. i .. " layer"); eq(g.to, w.to, "switch " .. i .. " target")
        near(g.sync, w.sync, 0.02, "switch " .. i .. " sync time"); eq(g.mode, w.mode, "switch " .. i .. " sync mode"); near(g.fade, w.fade, 1e-9, "switch " .. i .. " fade")
    end
    for _, layer in ipairs({ "music", "riser" }) do
        local got = {}
        for _, e in ipairs(filter(fight.trace, "seg", layer)) do if e.entry <= (layer == "riser" and 117 or 172.5) then got[#got + 1] = e.entry end end
        table.sort(got); table.sort(want_seg[layer])
        eq(#got, #want_seg[layer], layer .. ": number of segments")
        for i = 1, #got do near(got[i], want_seg[layer][i], 0.011, layer .. " segment " .. i .. " entry time") end
    end
end)

case("chaining: the next segment's entry cue sits on the previous exit cue; pre-entry overlaps the old tail", function()
    -- the low loop's first segment 752481705 (entry 1.5 s, exit 25.5 s) follows the 15 s intro (exit 12 s) that began at 11.0
    local segs = filter(fight.trace, "seg", "music")
    local intro, nxt
    for i, e in ipairs(segs) do
        if e.seg == "545517580" then intro, nxt = e, segs[i + 1] end
    end
    near(intro.entry, 11.0, 0.011, "intro entry"); near(nxt.entry, 11.0 + 12.0, 0.011, "next entry = intro entry + (exit - entry)")
    near(nxt.start, nxt.entry - 1.5, 1e-6, "its start is 1.5 s (pre-entry) earlier")
    local h = handles_of(fight, "audio/752481705_")
    check(#h >= 3, "three stems scheduled: " .. #h)
    near(h[1].t, 21.5, 0.02, "scheduled on the audio clock at entry - pre-entry"); check(h[1].call_time < h[1].t - 2.0, "planned ahead of its start")
    local intro_h = handles_of(fight, "audio/545517580_")
    near(intro_h[1].t + 15.0, 26.0, 0.02, "the intro's tail (its 3 s post-exit) runs to 26.0, past the next start at 21.5")
end)

case("climb A -> S: the low playlist switches to the high one at the next bar, 1 s fade, stinger entry on the bar", function()
    local sw
    for _, e in ipairs(filter(fight.trace, "switch", "music")) do
        if e.to == "243959345" and e.from == "790600267" and e.sync < 100 then sw = e; break end
    end
    check(sw, "switch found")
    near(sw.sync, 78.5, 0.011, "next bar after 78.0 on the 1.5 s grid"); eq(sw.mode, "NextBar", "sync mode"); eq(sw.fade, 1.0, "fade")
    local faded = 0
    for h = 1, FA.nh do
        local hd = FA.handles[h]
        if hd.stop and math.abs(hd.stop - 79.5) < 0.02 and hd.stop_fade == 1.0 then faded = faded + 1 end
    end
    eq(faded, 3, "the three low stems playing at the switch fade out, the fade ending 1 s after the sync point")
    local stingers = 0
    for _, e in ipairs(filter(fight.trace, "seg", "music")) do
        if math.abs(e.entry - 78.5) < 0.011 then stingers = stingers + 1 end
    end
    eq(stingers, 1, "one high-playlist stinger enters at the bar")
end)

case("drop SS -> B (hit): waits for the next custom cue (141.5), plays the transition segment, then the low loop's first segment", function()
    local sw
    for _, e in ipairs(filter(fight.trace, "switch", "music")) do
        if e.to == "790600267" and e.from == "243959345" then sw = e; break end
    end
    check(sw, "switch found")
    near(sw.sync, 141.5, 0.011, "next custom cue"); eq(sw.mode, "NextUserMarker", "mode"); eq(sw.via, "198926516", "via the transition segment")
    local segs = filter(fight.trace, "seg", "music")
    local ti
    for i, e in ipairs(segs) do
        if e.seg == "198926516" then ti = i end
    end
    near(segs[ti].entry, 141.5, 0.011, "transition enters at the cue")
    eq(segs[ti + 1].seg, "752481705", "then the jump target (the low loop's first item)")
    near(segs[ti + 1].entry, 141.5 + 3.0, 0.011, "after the transition's 3 s exit")
    for h = 1, FA.nh do
        local hd = FA.handles[h]
        if hd.name:find("audio/598807467_", 1, true) then check(hd.stop == nil, "the high segment ending on the cue is not cut (post-exit plays out)") end
    end
    -- the 118 s hit did not cut the music at once: nothing was stopped between 118 and 141.5 by that switch
    for h = 1, FA.nh do
        local hd = FA.handles[h]
        if hd.stop_call and hd.stop_call >= 118 and hd.stop_call < 141 and hd.stop and hd.stop < 141.4 then
            check(hd.name:find("riser", 1, true) == nil and false, "unexpected early stop of " .. hd.name)
        end
    end
end)

case("riser: muted unless full combat with a rank; on at D with a 2 s fade-in, off at the next bar when S arrives", function()
    local sw = filter(fight.trace, "switch", "riser")
    near(sw[1].sync, 8.0, 0.011, "riser comes in with full combat"); eq(sw[1].mode, "Immediate", "immediately")
    local riser_h = handles_of(fight, "audio/636976620_")
    near(riser_h[1].fade, 2.0, 1e-9, "2 s fade-in")
    near(sw[2].sync, 78.5, 0.011, "off at the bar where S arrives"); eq(sw[2].fade, 3.0, "3 s fade")
    local pre_riser = 0
    for _, e in ipairs(filter(fight.trace, "seg", "riser")) do if e.entry < 7.9 then pre_riser = pre_riser + 1 end end
    eq(pre_riser, 0, "no riser segment before full combat")
end)

case("outro: at the next bar, 3 s fade of the battle music, outro segment plays; then everything is released", function()
    local sw
    for _, e in ipairs(filter(fight.trace, "switch", "music")) do if e.to == "219654574" then sw = e end end
    near(sw.sync, 173.0, 0.011, "next bar after 172"); eq(sw.fade, 3.0, "fade")
    eq(fight.P.state, "off", "state back to off after the outro"); eq(fight.P.T, nil, "manifest released")
    eq(fight.P.nstreams, 0, "no stream left")
    local n = 0
    for _ in pairs(FA.loaded) do n = n + 1 end
    eq(n, 0, "every stream unloaded")
    eq(FA.bad_play, 0, "every play_at found its stream loaded first")
end)

case("streams: loaded 5 s before a segment starts, unloaded right after it ends", function()
    local name = "dhw_music/nero/audio/752481705_0.flac"
    local l = FA.load_log[name]
    check(l and #l >= 1, "loaded")
    near(21.5 - l[1][1], 5.0, 0.03, "first load 5 s ahead of the start (21.5)")
    eq(l[1][2], "reframework/data/DevilHunterWilds/music/nero/audio/752481705_0.flac", "path handed to the plugin")
    eq(l[1][3], 3, "voices")
    local u = FA.unload_log[name]
    check(u and #u >= 1, "unloaded")
    check(u[1] >= 21.5 + 28.5 and u[1] < 21.5 + 28.5 + 1.0, "unloaded just after it ended (50.0): " .. tostring(u[1]))
    -- never more than ~10 streams at once
    local peak, cur = 0, 0
    local evs = {}
    for nm, ll in pairs(FA.load_log) do for _, x in ipairs(ll) do evs[#evs + 1] = { x[1], 1 } end end
    for nm, ll in pairs(FA.unload_log) do for _, x in ipairs(ll) do evs[#evs + 1] = { x, -1 } end end
    table.sort(evs, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] > b[2] end)
    for _, e in ipairs(evs) do cur = cur + e[2]; if cur > peak then peak = cur end end
    check(peak <= 12, "stream count stays small: peak " .. peak)
end)

-- ------------------------------------------------------------------ RTPC volumes

local function db(x) return 10 ^ (x / 20) end

case("RTPC: p = 3.5 and p = 4.6 give the manifest's layer volumes (main, build, swell, riser)", function()
    local env = new_env()
    env.events = { { 0.0, "combat", 3, 0.5 } }
    run_until(env, 1.0)
    local main = handles_of(env, "audio/545517580_1.flac")[1]
    local build = handles_of(env, "audio/545517580_0.flac")[1]
    local swell = handles_of(env, "audio/545517580_2.flac")[1]
    check(main and build and swell, "the first low segment started")
    -- every stem plays under the track's head room (the highest stem gain: riser layer +1.5 dB plus a +2 dB playlist),
    -- so no voice passes 1.0; the head room goes on the music group (checked at the end)
    local H = music.head_room(load_manifest("DevilHunterWilds/music/nero/manifest.json"))
    near(H, 3.5, 1e-9, "Nero head room 3.5 dB")
    local function db(x) return 10 ^ ((x - H) / 20) end
    near(main.vol, db(1.0 - 3.0), 1e-4, "main at p 3.5: switch +1 dB, playlist -3 dB, curve 1.0")
    near(build.vol, 0.0, 1e-9, "build loop silent below 4.23")
    near(swell.vol, 0.0, 1e-9, "swell silent below 3.76")
    local riser = handles_of(env, "audio/636976620_0.flac")[1]
    near(riser.vol, db(1.5 - 15.0) * (0.50912 * (3.5 - 3.48846) / (4.10571 - 3.48846)), 1e-4, "riser at p 3.5: playlist curve just off zero")
    near(riser.fade, 2.0, 1e-9, "riser fades in over 2 s")
    env.events[#env.events + 1] = { 1.5, nil, 4, 0.6 }
    run_until(env, 2.0)
    near(main.vol, db(1.0 - 3.0) * 0.31623, 1e-4, "main at p 4.6 (curve 0.31623)")
    near(build.vol, db(1.0 - 3.0 - 3.0), 1e-4, "build loop fully in at 4.6")
    near(swell.vol, db(1.0 - 3.0 - 2.0) * (0.00699 * (1 - (4.6 - 4.51538) / (7 - 4.51538))), 1e-4, "swell nearly gone at 4.6")
    near(riser.vol, db(1.5 - 15.0) * (0.87989 + 0.12011 * (4.6 - 4.50962) / (4.8 - 4.50962)), 1e-4, "riser at p 4.6")
    env.api.vol_calls = 0
    run_until(env, 2.5)
    eq(env.api.vol_calls, 0, "no volume calls while p does not move")
    near(env.api.group, 0.7 * 10 ^ (H / 20), 1e-9, "the music group: volume setting (70%) x head room")
end)

case("makeup gain: mix_gain_db goes on the music group (clamped 0..24 dB); stems never pass 1.0", function()
    local function run_with(gain)
        local m = deep_copy(load_manifest("DevilHunterWilds/music/nero/manifest.json"))
        m.mix_gain_db = gain
        local env = new_env({ load_json = function(rel) if rel:find("nero", 1, true) then return m end return load_manifest(rel) end })
        env.events = { { 0.0, "combat", 3, 0.5 } }
        run_until(env, 1.0)
        local main = handles_of(env, "audio/545517580_1.flac")[1]
        local riser = handles_of(env, "audio/636976620_0.flac")[1]
        local top = 0
        for _, hs in pairs(env.api.handles or {}) do if type(hs) == "table" and (hs.vol or 0) > top then top = hs.vol end end
        return main.vol, riser.vol, env.api.group, top
    end
    local m0, r0, g0 = run_with(nil)
    local m9, r9, g9, top9 = run_with(9.0)
    near(m9, m0, 1e-9, "the main stem's own volume doesn't carry the gain")
    near(r9, r0, 1e-9, "nor the riser's")
    near(g9 / g0, db(9.0), 1e-6, "+9 dB on the music group")
    check(top9 <= 1.0 + 1e-9, "no voice above 1.0: " .. tostring(top9))
    local _, _, gbig = run_with(60.0)
    near(gbig / g0, db(24.0), 1e-6, "clamped at 24 dB")
    local _, _, gneg = run_with(-10)
    near(gneg, g0, 1e-9, "never below 0 dB")
    local _, _, gbad = run_with("loud")
    near(gbad, g0, 1e-9, "junk = 0")
    near(music.group_gain(200, { gain_db = 6, head_db = 0 }), 2 * db(6), 1e-9, "volume 200 x makeup")
    near(music.group_gain(100, nil), 1.0, 1e-9, "no track: the volume alone")
end)

case("riser rules (DMC5, live): on through A, off at the next bar in S, stays off through a drop, back at the first low segment", function()
    local sw = filter(fight.trace, "switch", "riser")
    eq(#sw, 4, "on at 8, off at 78.5, on again, off at 151")
    near(sw[3].sync, 144.5, 0.02, "back on only at the first low segment (141.5 cue + 3 s transition), not at the 118 s hit")
    eq(sw[3].mode, "Immediate", "immediately"); near(sw[4].sync, 150.5, 0.02, "off again at the bar after S at 150")
    for h = 1, fight.api.nh do
        local hd = fight.api.handles[h]
        if hd.name:find("audio/636976620_", 1, true) then
            check(not (hd.t > 79 and hd.t < 144), "no riser voice scheduled while latched off: " .. hd.t)
        end
    end
    local riser_second = {}
    for _, e in ipairs(filter(fight.trace, "seg", "riser")) do if e.entry > 100 and e.entry < 150 then riser_second[#riser_second + 1] = e end end
    near(riser_second[1].entry, 144.5, 0.02, "first riser segment of the second spell at 144.5")
    -- a drop that never reaches the low playlist's first segment keeps it off: SS -> B and back to S within the wait
    local env = new_env({ lead = 0 })
    env.events = { { 0.0, "combat", 5, 0.0 }, { 40.0, nil, 3, 0.0 }, { 44.0, nil, 6, 0.0 } }
    run_until(env, 60.0)
    local rs = filter(env.trace, "switch", "riser")
    eq(#rs, 0, "riser never came on: it was latched off from the start in S, and the low playlist never played")
end)

case("riser re-arm per theme: Subhuman (curve_only) comes back as soon as the rank is below S, no marker wait", function()
    local env = new_env({ lead = 0, theme = "dante" })
    env.events = { { 0.0, "combat", 3, 0.0 }, { 20.0, nil, 5, 0.0 }, { 60.0, nil, 3, 0.0 } }
    run_until(env, 80.0)
    eq(env.P.T and env.P.T.id or "dante", "dante", "Subhuman played")
    local rs = filter(env.trace, "switch", "riser")
    eq(#rs, 3, "on, off at S, on again")
    near(rs[2].sync > 20 and rs[2].sync or 0, rs[2].sync, 0, "off after S")
    check(rs[2].sync >= 20 and rs[2].sync < 30, "off at the next bar after S at 20: " .. rs[2].sync)
    eq(rs[3].mode, "Immediate", "back on at once"); near(rs[3].sync, 60.0, 0.03, "at the drop (60 s), not at the first low segment")
    local music_sw = filter(env.trace, "switch", "music")
    check(music_sw[#music_sw].sync > 60.5, "the music itself still waits for its phrase end (" .. music_sw[#music_sw].sync .. ")")
    -- the same drop on Devil Trigger waits for the low playlist
    local env2 = new_env({ lead = 0, theme = "nero" })
    env2.events = env.events
    run_until(env2, 80.0)
    local r2 = filter(env2.trace, "switch", "riser")
    check(#r2 == 2 or r2[3].sync > 62, "Devil Trigger: riser not back at the drop")
    eq(music.RISER_REARM.dante, "curve_only"); eq(music.RISER_REARM.nero, "marker")
end)

case("boss mode (a theme set to \"boss\"): rank still switches low / high, p stays 0 (no build / swell), riser never on", function()
    eq(music.THEME_MODE.vm, nil, "vm is a normal rank theme (it is Bury the Light, not Silver Bullet)")
    music.THEME_MODE.vm = "boss"
    local env = new_env({ lead = 0, theme = "vm" })
    env.events = { { 0.0, "combat", 4, 0.9 }, { 40.0, nil, 6, 0.5 }, { 80.0, nil, 2, 0.0 } }
    run_until(env, 20.0)
    eq(env.P.p, 0.0, "p fixed at 0 although the rank is A")
    for h = 1, env.api.nh do
        local hd = env.api.handles[h]
        check(not hd.name:find("riser", 1, true), "no riser stem")
    end
    eq(#filter(env.trace, "seg", "riser"), 0, "riser never set up")
    run_until(env, 120.0)
    local hi, lo = false, false
    local first = env.P.T.combat_key
    for _, e in ipairs(filter(env.trace, "switch", "music")) do
        if e.from and e.to == first[7] and e.sync > 40 then hi = true end
        if e.from == first[7] and e.to == first[3] then lo = true end
    end
    check(hi, "S+ switched to the high playlist"); check(lo, "the drop switched back to the low playlist")
    eq(env.P.p, 0.0, "p still 0"); eq(#filter(env.trace, "seg", "riser"), 0, "no riser segment, whole fight")
    music.THEME_MODE.vm = nil
end)

case("Silver Bullet (phase-driven): follows the monster's phase or the style rank; p stays 0, no riser", function()
    if not HAVE_REAL then skipped = skipped + 1; print("        (skipped: no extracted music)"); return end
    local ok, m = pcall(load_manifest, "DevilHunterWilds/music/silver_bullet/manifest.json")
    if not ok or type(m) ~= "table" then skipped = skipped + 1; print("        (skipped: Silver Bullet not extracted)"); return end
    local start, dt, rush = m.phases.start, m.phases.dt, m.phases.rush
    -- the monster: rank SSS changes nothing; enrage -> DT, low HP -> rush
    local env = new_env({ lead = 0, theme = "silver_bullet" })
    env.P.follow = "monster"
    env.events = { { 0.0, "combat", 7, 0.9 } }
    run_until(env, 10.0)
    eq(env.P.music.node, music.ik(start), "monster phase 0: the opening section although the rank is SSS")
    eq(env.P.p, 0.0, "p fixed at 0")
    music.set_phase(env.P, 1); run_until(env, 20.0)
    eq(env.P.music.node, music.ik(dt), "enraged: the Devil Trigger section")
    music.set_phase(env.P, 2); run_until(env, 30.0)
    eq(env.P.music.node, music.ik(rush), "low HP: the rush")
    eq(#filter(env.trace, "seg", "riser"), 0, "no riser")
    -- the style rank: A = opening, S = DT, SS = rush, back to B = opening
    env = new_env({ lead = 0, theme = "silver_bullet" })
    env.P.follow = "rank"
    music.set_phase(env.P, 2)   -- ignored when following the rank
    env.events = { { 0.0, "combat", 4, 0.5 }, { 10.0, nil, 5, 0.2 }, { 20.0, nil, 6, 0.2 }, { 30.0, nil, 2, 0.0 } }
    run_until(env, 9.0); eq(env.P.music.node, music.ik(start), "A: opening")
    run_until(env, 19.0); eq(env.P.music.node, music.ik(dt), "S: Devil Trigger")
    run_until(env, 29.0); eq(env.P.music.node, music.ik(rush), "SS: rush")
    run_until(env, 45.0); eq(env.P.music.node, music.ik(start), "B: back to the opening")
    eq(env.P.p, 0.0, "p still 0")
end)

case("RTPC value: rank + fill below S, rank + fill / 3 for S, SS and SSS (one 3000-point scale)", function()
    local env = new_env()
    env.events = { { 0.0, "combat", 4, 0.5 } }
    run_until(env, 0.5); near(env.P.p, 4.5, 1e-9, "A half full")
    env.rank, env.gauge = 5, 0.6; run_until(env, 1.0); near(env.P.p, 5.2, 1e-9, "S at 0.6")
    env.rank, env.gauge = 6, 0.3; run_until(env, 1.5); near(env.P.p, 6.1, 1e-9, "SS at 0.3")
    env.rank, env.gauge = 7, 1.0; run_until(env, 2.0); near(env.P.p, 7 + 1 / 3, 1e-9, "SSS full = 7.333")
    env.rank, env.gauge = 1, 1.0; run_until(env, 2.5); near(env.P.p, 2.0, 1e-9, "D full = 2")
end)

case("riser setting off: no riser layer sound at all; rank 0 in combat: riser muted", function()
    local env = new_env()
    env.P.riser_on = false
    env.events = { { 0.0, "combat", 3, 0.5 } }
    run_until(env, 3.0)
    eq(#handles_of(env, "audio/636976620_"), 0, "no riser stems with the setting off")
    local env2 = new_env()
    env2.events = { { 0.0, "combat", 0, 0.5 } }
    run_until(env2, 3.0)
    eq(#handles_of(env2, "audio/636976620_"), 0, "no riser without a rank")
end)

-- ------------------------------------------------------------------ straight tracks

case("straight (Bury the Light): intro once, loop forever chained exit -> entry, no riser / RTPC, 5.3 s fade out, restart without fade", function()
    local env = new_env({ theme = "vergil" })
    env.events = { { 0.0, "combat", 5, 0.5 }, { 130.0, "outro", 5, 0.5 } }
    run_until(env, 125.0)
    eq(env.P.T.straight, true, "straight")
    local segs = filter(env.trace, "seg", "music")
    eq(segs[1].seg, "92089441", "intro first"); eq(segs[2].seg, "14583906", "then the loop"); eq(segs[3].seg, "14583906", "then the loop again")
    local intro_dur, intro_exit = 10.397573899, 10.397573899
    near(segs[2].entry, segs[1].start + intro_exit, 1e-3, "loop entry = intro exit")
    near(segs[3].entry, segs[2].entry + 102.376112240477, 1e-3, "loop again after its own length")
    local ih = handles_of(env, "audio/92089441_")[1]
    near(ih.off, 0.8 - (music.LEAD - music.MIN_AHEAD), 0.01, "the intro's 0.8 s lead-in (before its entry cue) is skipped, not played late")
    eq(#filter(env.trace, "seg", "riser"), 0, "no riser layer"); eq(env.api.vol_calls, 0, "no RTPC volume calls")
    eq(ih.fade, nil, "no fade-in at the start")
    run_until(env, 130.0)
    local sw
    for _, e in ipairs(filter(env.trace, "switch", "music")) do if e.sync > 129 then sw = e end end
    check(sw, "outro switch"); near(sw.fade, 5.3, 1e-9, "5.3 s fade")
    local stopped = 0
    for h = 1, env.api.nh do
        local hd = env.api.handles[h]
        if hd.stop and hd.stop_fade == 5.3 then stopped = stopped + 1; near(hd.stop, sw.sync + 5.3, 0.01, "fade ends 5.3 s after the sync point") end
    end
    check(stopped >= 1, "voices stopped with the fade")
    run_until(env, 138.0)
    eq(env.P.state, "off", "off after the fade"); eq(env.P.nstreams, 0, "streams released")
    -- re-engage: restarts at the intro's entry, no fade
    music.set_battle(env.P, "pre")
    run_until(env, 140.0)
    local again = handles_of(env, "audio/92089441_")
    eq(#again, 2, "intro played again"); eq(again[2].fade, nil, "no fade on restart"); near(again[2].off, 0.8 - (music.LEAD - music.MIN_AHEAD), 0.01, "from its entry")
    eq(env.api.bad_play, 0, "no play_at without a stream")
end)

case("a 100 s straight stream is streamed: one load for the whole loop, never decoded whole; later loop instances share it", function()
    local env = new_env({ theme = "vergil" })
    env.events = { { 0.0, "combat", 0, 0.0 } }
    run_until(env, 215.0)
    local name = "dhw_music/vergil/audio/14583906_0.flac"
    local nl = env.api.load_log[name] and #env.api.load_log[name] or 0
    eq(nl, 1, "the loop file loaded once while it keeps playing")
    local plays = handles_of(env, "audio/14583906_")
    check(#plays >= 2, "second pass scheduled: " .. #plays)
    near(plays[2].t - plays[1].t, 102.376112240477, 1e-3, "back to back on the audio clock")
end)

-- ------------------------------------------------------------------ manifests with .ogg files

case("an .ogg manifest (compressed copy): file names are taken from the manifest, nothing assumes .flac", function()
    local m = deep_copy(load_manifest("DevilHunterWilds/music/nero/manifest.json"))
    local n = 0
    for _, node in pairs(m.nodes) do
        for _, st in ipairs(node.stems or {}) do
            if st.file then st.file = st.file:gsub("%.flac$", ".ogg"); n = n + 1 end
        end
    end
    check(n > 20, "rewrote " .. n .. " stems")
    local env = new_env({ load_json = function(rel) if rel:find("nero", 1, true) then return m end return load_manifest(rel) end })
    env.P.theme = "nero"
    env.events = { { 0.0, "combat", 4, 0.3 }, { 40.0, "outro", 4, 0.3 } }
    run_until(env, 60.0)
    check(env.api.nh > 6, "played")
    for name, ll in pairs(env.api.load_log) do
        check(name:find("%.ogg$"), "stream name keeps .ogg: " .. name)
        check(ll[1][2]:find("^reframework/data/DevilHunterWilds/music/nero/audio/%d+_%d%.ogg$"), "path as the manifest says: " .. ll[1][2])
    end
    for h = 1, env.api.nh do check(env.api.handles[h].name:find("%.ogg$"), "played an .ogg stream") end
    eq(env.api.bad_play, 0, "all played streams were loaded")
end)

-- ------------------------------------------------------------------ stopping

case("plugin 1.2.0 rules: no hard stops (every audible stop fades), RTPC only through set_voice_volume, stop_at never needs a fader to exist", function()
    local env = new_env({ lead = 0 })
    env.events = { { 0.0, "combat", 4, 0.5 }, { 40.0, nil, 6, 0.0 } }
    run_until(env, 90.0)
    music.stop_all(env.P, 0.0)
    run_until(env, 92.0)
    eq(env.api.hard_stops or 0, 0, "every stop_at carried a fade (switches, drops, stop_all with 0 s)")
    for h = 1, env.api.nh do
        local hd = env.api.handles[h]
        if hd.stop_fade then check(hd.stop_fade >= 0, "fade is never negative") end
    end
end)

case("disable / script reset: stop_all fades out and releases everything; shutdown unloads at once", function()
    local env = new_env()
    env.events = { { 0.0, "combat", 4, 0.5 } }
    run_until(env, 30.0)
    check(env.P.nstreams > 0, "something is loaded")
    local live = {}
    for _, inst in ipairs(env.P.music.queue) do for _, sr in ipairs(inst.stems) do if sr.handle then live[sr.handle] = true end end end
    for _, inst in ipairs(env.P.riser.queue) do for _, sr in ipairs(inst.stems) do if sr.handle then live[sr.handle] = true end end end
    check(next(live) ~= nil, "voices are live")
    music.stop_all(env.P, 0.5)
    local cut_by = env.now + 0.5 + 1e-6
    for h = 1, env.api.nh do
        local hd = env.api.handles[h]
        if live[h] then check(hd.stop ~= nil, "live voice has a stop: " .. hd.name) end
        if hd.stop then check(hd.stop <= cut_by, "stop within the fade: " .. hd.stop) end
    end
    eq(env.P.state, "off", "state off")
    run_until(env, 32.0)
    eq(env.P.T, nil, "released after the fade"); eq(env.P.nstreams, 0, "no streams"); eq(next(env.api.loaded), nil, "all unloaded")
    eq(music.busy(env.P), false, "idle")
    local calls = env.api.nh
    run_until(env, 40.0)
    eq(env.api.nh, calls, "nothing more scheduled")
    -- shutdown (script reset)
    local env2 = new_env()
    env2.events = { { 0.0, "combat", 4, 0.5 } }
    run_until(env2, 20.0)
    music.shutdown(env2.P)
    eq(next(env2.api.loaded), nil, "shutdown unloaded every stream"); eq(env2.P.T, nil, "no track"); eq(music.busy(env2.P), false, "idle")
    -- quest end / cart: the track's silence rule (1.5 s)
    local env3 = new_env()
    env3.events = { { 0.0, "combat", 4, 0.5 } }
    run_until(env3, 20.0)
    music.end_battle(env3.P)
    run_until(env3, 20.5)
    local sw = filter(env3.trace, "switch", "music")
    eq(sw[#sw].to, env3.P.T.silence_key, "switched to the silence node")
    near(sw[#sw].fade, 1.5, 1e-9, "1.5 s fade")
    run_until(env3, 32.0)
    eq(env3.P.T, nil, "released")
end)

case("Music test: Play = pre-combat, full combat after 4 s, Stop = outro", function()
    local env = new_env()
    env.P.theme = "nero"
    env.rank, env.gauge = 2, 0.0
    music.test_start(env.P)
    run_until(env, 3.0)
    eq(env.P.state, "pre", "pre-combat first")
    run_until(env, 4.2)
    eq(env.P.state, "combat", "full combat after 4 s")
    music.test_stop(env.P)
    run_until(env, 6.0)
    eq(env.P.state, "outro", "outro after Stop"); eq(env.P.test, nil, "test over")
end)

-- ------------------------------------------------------------------ allocation

case("no allocation in steady frames: 3000 straight frames and 290 dynamic frames with the gauge moving", function()
    local env = new_env({ theme = "vergil" })
    env.events = { { 0.0, "combat", 0, 0.0 } }
    run_until(env, 15.0)
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    run_until(env, 15.0 + 3000 / 60)
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 1.0, ("3000 steady straight frames allocated %.2f KB"):format(grown))
    print(("        (3000 straight frames: %.3f KB)"):format(grown))
    local env2 = new_env()
    env2.P.theme = "nero"
    env2.P.riser_on = false   -- keeps the quiet stretch free of riser loads
    env2.events = { { 0.0, "combat", 3, 0.0 } }
    run_until(env2, 27.0)
    local g = 0.0
    local sweep = function(e) g = g + 0.0008; e.gauge = g; e.rank = 4 end
    run_until(env2, 34.0, sweep)   -- warm-up: the first RTPC updates (the Lua stack grows once); segments load at 31.05, play at 33.55
    local calls0 = env2.api.vol_calls
    collectgarbage("collect"); collectgarbage("stop")
    before = collectgarbage("count")
    run_until(env2, 38.8, sweep)   -- quiet stretch of the low playlist: nothing is created, loaded or released until 39.3
    grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(env2.api.vol_calls > calls0, "the gauge moved volumes")
    check(grown < 1.0, ("290 dynamic frames allocated %.2f KB"):format(grown))
    print(("        (290 dynamic frames with RTPC updates: %.3f KB)"):format(grown))
end)

-- ------------------------------------------------------------------ smoother blends (2026-12-13)
dmc5_exact(false)

case("smooth: the stems' RTPC value glides to p (rise 1 / s, fall 2 / s); a fresh combat start takes p at once", function()
    local env = new_env({ lead = 0 })
    env.events = { { 0.0, "combat", 3, 0.5 }, { 1.5, nil, 4, 0.6 }, { 4.0, nil, 1, 0.0 } }
    run_until(env, 0.5)
    near(env.P.pa, 3.5, 1e-9, "combat start: no glide from 0")
    run_until(env, 2.0)
    near(env.P.pa, 4.0, 0.04, "half a second after the jump to 4.6: 3.5 + 0.5")
    run_until(env, 3.0)
    near(env.P.pa, 4.6, 1e-9, "arrived")
    run_until(env, 4.5)
    near(env.P.pa, 3.6, 0.04, "falling at 2 / s from 4.6")
    run_until(env, 6.0)
    near(env.P.pa, 1.0, 1e-9, "arrived at 1.0")
    local main = handles_of(env, "audio/545517580_1.flac")[1]
    check(main and main.vol > 0, "main stem playing")
end)

case("smooth: an SSS -> B drop is held until DROP_HOLD before its cue; back at S in time = no drop at all", function()
    local function run(events)
        local env = new_env({ lead = 0 })
        env.events = events
        run_until(env, 75.0)
        return env
    end
    -- the plain port, for the cue the drop lands on
    dmc5_exact(true)
    local exact = run({ { 0.0, "combat", 5, 0.0 }, { 40.0, nil, 3, 0.0 } })
    dmc5_exact(false)
    local function drops(env)
        local out = {}
        for _, e in ipairs(filter(env.trace, "switch", "music")) do
            if e.from == env.P.T.combat_key[6] and e.to == env.P.T.combat_key[4] then out[#out + 1] = e end
        end
        return out
    end
    local ex = drops(exact)
    eq(#ex, 1, "the plain port drops once")
    local held = run({ { 0.0, "combat", 5, 0.0 }, { 40.0, nil, 3, 0.0 } })
    local hd = drops(held)
    eq(#hd, 1, "held drop still lands"); near(hd[1].sync, ex[1].sync, 1e-6, "on the same cue")
    check(ex[1].sync - 40.0 > music.DROP_HOLD, "this cue is far enough away to be held (" .. ex[1].sync .. ")")
    eq(held.P.stats.drops_held, 1, "counted as held")
    local back = run({ { 0.0, "combat", 5, 0.0 }, { 40.0, nil, 3, 0.0 }, { 42.0, nil, 5, 0.2 } })
    eq(#drops(back), 0, "back at S 2 s later: the high section never left")
    eq(back.P.stats.drops_cancelled, 1, "counted as cancelled")
end)

case("smooth: after the high section the riser waits for the low music on Subhuman too (no riser over the vocals)", function()
    local env = new_env({ lead = 0, theme = "dante" })
    env.events = { { 0.0, "combat", 3, 0.0 }, { 20.0, nil, 5, 0.0 }, { 60.0, nil, 3, 0.0 } }
    run_until(env, 100.0)
    local music_sw = filter(env.trace, "switch", "music")
    local low_at
    for _, e in ipairs(music_sw) do if e.from == env.P.T.combat_key[6] then low_at = e.sync end end
    check(low_at, "the music went back to the low section")
    local rs = filter(env.trace, "switch", "riser")
    check(#rs >= 3, "on, off at S, on again (" .. #rs .. ")")
    check(rs[3].sync >= low_at, ("riser back at %.2f, not before the low music at %.2f"):format(rs[3].sync, low_at))
end)

print(("music_test: %d cases ok"):format(cases))
