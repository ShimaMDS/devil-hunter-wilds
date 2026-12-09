-- Devil Hunter - Wilds (build B2): DMC5-style rank, meters, HUD, rank voices and Turbo for Monster Hunter Wilds.
-- This file only wires the modules together; the rules are in DevilHunterWilds/dmc5rank.lua (DMC5) and style.lua (MHGU),
-- the engine access in game.lua, hit -> move classification in score.lua. Per frame: one action read, one Turbo read,
-- the core tick. No allocation in on_frame or the draw callback (events are small pooled tables from the core).

local VERSION = "B2 (2026-12-09)"

local function elog(msg) if log and log.error then log.error("[DHW] " .. msg) end end
local function ilog(msg) if log and log.info then log.info("[DHW] " .. msg) end end

local game = require("DevilHunterWilds.game")
local score = require("DevilHunterWilds.score")
local turbo = require("DevilHunterWilds.turbo")
local announcer = require("DevilHunterWilds.announcer")
local settings = require("DevilHunterWilds.settings")
local tune = require("DevilHunterWilds.tune")

-- the cores and the HUD are loaded defensively: a missing or broken one disables only itself
local cores = {}
do
    local ok, m = pcall(require, "DevilHunterWilds.dmc5rank")
    if ok then cores.dmc5 = m else elog("dmc5rank.lua did not load: " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.style")
    if ok then cores.mhgu = m else elog("style.lua did not load: " .. tostring(m)) end
end
local hud
do
    local ok, m = pcall(require, "DevilHunterWilds.hud")
    if ok then hud = m else elog("hud.lua did not load (no HUD): " .. tostring(m)) end
end

local music, MP   -- B4 music player (music.lua); a missing or broken module disables only the music
do
    local ok, m = pcall(require, "DevilHunterWilds.music")
    if ok then
        music = m
        local ok2, p = pcall(m.new, { log = ilog })
        if ok2 then MP = p else elog("music.new failed: " .. tostring(p)) end
    else
        elog("music.lua did not load (no music): " .. tostring(m))
    end
end

local S = settings.new()
settings.load(S)

-- ------------------------------------------------------------------ tuning (tune.json) and the active core

local tune_file = { heavy_mv = nil, ranged_heavy = nil, rest = nil, problems = {} }

local function read_tune_file()
    local raw
    if json and json.load_file then
        local ok, t = pcall(json.load_file, "DevilHunterWilds/tune.json")
        raw = ok and t or nil
    end
    tune_file.heavy_mv, tune_file.ranged_heavy, tune_file.rest, tune_file.problems = nil, nil, {}, {}
    if type(raw) ~= "table" then return end
    for k, v in pairs(raw) do
        if k == "heavy_mv" and type(v) == "table" then tune_file.heavy_mv = v
        elseif k == "ranged_heavy" and type(v) == "table" then tune_file.ranged_heavy = v
        else tune_file.rest[k] = v end
    end
end

local R = {  -- runtime state shared with the dev bridge as _G.DevilHunterWilds
    version = VERSION, core = nil, s = nil, rules = nil, settings = S, game = game, tune_problems = tune_file.problems,
    music = MP,
}
local sc  -- score state

local function build_core(rules)
    local core = cores[rules] or cores.dmc5 or cores.mhgu
    if not core then return nil, nil end
    local defaults = (rules == "dmc5" and tune.dmc5_defaults) or tune.defaults
    local rest = tune_file.rest
    if rules == "dmc5" then rest.penalty_mode = S.v.penalty end  -- the Penalty setting wins over tune.json (DMC5 core; MHGU ignores the key)
    local ok, t, problems = pcall(tune.merge, defaults, rest)
    if not ok then elog("tune merge failed: " .. tostring(t)); t, problems = nil, {} end
    R.tune_problems = problems or {}
    for i = 1, #R.tune_problems do ilog("tune.json: " .. R.tune_problems[i]) end
    local ok2, s = pcall(core.new, t)
    if not ok2 then elog("core.new failed: " .. tostring(s)); return nil, nil end
    return core, s
end

local function rebuild()
    read_tune_file()
    local core, s = build_core(S.v.rules)
    R.core, R.s, R.rules = core, s, S.v.rules
    if core == nil then return end
    if sc == nil then
        sc = score.new({ core = core, s = s, weapon_key = game.weapon_key })
    else
        sc.core, sc.s = core, s
        score.reset(sc)
    end
    score.set_thresholds(sc, tune_file.heavy_mv, tune_file.ranged_heavy)
    R.sc = sc
end

-- ------------------------------------------------------------------ events -> announcer + HUD

local ann = announcer.new()
local T = turbo.new()
local ev = {}                    -- core.take_events fills this (reused)
local ev_n = 0
local pend = { n = 0 }           -- events waiting for the next HUD draw
local PEND_MAX = 8
local cur_view = nil
local test_ev = { { type = "rank_up", from = 0, to = 0 } }
local last_t, penalty_text = nil, "-"
local took_total = 0
local charge_hold = { on = false, t = 0.0, scored = 0 }   -- a hit taken while charging, waiting for the trade

local function push_event(e)
    pcall(announcer.on_event, ann, e)
    if pend.n < PEND_MAX then pend.n = pend.n + 1; pend[pend.n] = e end
end

local function collect_events()
    local core, s = R.core, R.s
    local n = core.take_events(s, ev)
    for i = n + 1, ev_n do ev[i] = nil end  -- stale entries beyond this frame's count
    ev_n = n
    for i = 1, n do
        local e = ev[i]
        if e.type == "rank_down" and e.cause == "hit" then penalty_text = "hit: rank " .. tostring(e.from) .. " -> " .. tostring(e.to) end
        push_event(e)
    end
end

-- ------------------------------------------------------------------ game callbacks

local function on_hit(rec)
    if not S.v.enabled or not R.core then return end
    score.hit(sc, rec, rec.t)
end
local function on_action(id, name)
    if not S.v.enabled or not R.core then return end
    score.action_changed(sc, id, name, game.t)
end
local function on_cart()
    charge_hold.on = false
    if MP then music.end_battle(MP) end   -- the music fades out (1.5 s) even when the style rules are off
    if not S.v.enabled or not R.core then return end
    R.core.cart(R.s)
    score.reset(sc)
end
local function on_quest_edge()
    charge_hold.on = false
    if MP then music.end_battle(MP) end
    if not R.core then return end
    R.core.reset(R.s)
    score.reset(sc)
end

game.init({ hit = on_hit, action = on_action, cart = on_cart, quest_start = on_quest_edge, quest_end = on_quest_edge })
rebuild()
ilog("Devil Hunter - Wilds " .. VERSION .. " loaded; rules " .. tostring(R.rules) .. "; hooks " .. tostring(game.hooks_ok))

-- ------------------------------------------------------------------ HUD test
-- hud.lua draws the test itself (settings hud_test = false | "cycle" | rank, hud_test_fill). Here we only mirror the
-- cycle for the announcer, so the voices can be heard too (its clock starts with ours: the phase can differ a little).
local test_t0, test_rank = 0.0, -1
local function hud_test_frame(t)
    local test = S.test
    if test.mode == 2 then
        if test_rank < 0 then test_t0, test_rank = t, 0 end
        local r = math.floor((t - test_t0) / 2.0) % 8
        if r ~= test_rank then
            if r > test_rank then
                local e = test_ev[1]
                e.from, e.to = test_rank, r
                pcall(announcer.on_event, ann, e)
            end
            test_rank = r
        end
    else
        test_rank = -1
    end
end

-- ------------------------------------------------------------------ audio-reactive rings
-- Setting hud_fx_audio: DevilHunterWildsAudio.dll (1.1.0+) captures this process's own audio (loopback) and analyses it
-- into 16 bands. While it runs, each frame fills a reused 16-entry table and puts it on the view as `spectrum` (0..1 per
-- band) and `audio_level` (0..1); otherwise both are nil and the HUD falls back to its hit-driven energy.
-- Start is idempotent; a failed start is retried with a growing delay (10 s, 20 s ... 120 s) and the error logged once.
local spectrum = {}
for i = 1, 16 do spectrum[i] = 0.0 end
local cap = { started = false, next_try = 0.0, delay = 10.0, logged = "" }

local function audio_fx(t, active)
    local da = dhw_audio
    if type(da) ~= "table" or type(da.capture_start) ~= "function" then
        if cur_view then cur_view.spectrum, cur_view.audio_level = nil, nil end
        return
    end
    if not active then
        if cap.started then
            cap.started = false
            pcall(da.capture_stop)
        end
        if cur_view then cur_view.spectrum, cur_view.audio_level = nil, nil end
        return
    end
    if da.capture_state() ~= "running" then
        if t >= cap.next_try then
            local ok, a, b = pcall(da.capture_start)
            if ok and a == true then
                cap.started, cap.delay = true, 10.0
                ilog("audio-reactive HUD: loopback capture running")
            else
                cap.started = false
                local msg = tostring(ok and b or a)
                if msg ~= cap.logged then cap.logged = msg; elog("audio-reactive HUD: capture failed: " .. msg) end
                cap.next_try = t + cap.delay
                cap.delay = cap.delay * 2.0
                if cap.delay > 120.0 then cap.delay = 120.0 end
            end
        end
    end
    if cur_view then
        if da.capture_state() == "running" then
            local ok, level = pcall(da.spectrum, spectrum)
            if ok and type(level) == "number" then
                cur_view.spectrum, cur_view.audio_level = spectrum, level
                return
            end
        end
        cur_view.spectrum, cur_view.audio_level = nil, nil
    end
end

-- ------------------------------------------------------------------ music (B4)
-- music.update runs every frame while the feature is wanted (setting music_on, or the menu's Music test) and while a
-- stopped track is still draining; with the feature off and nothing playing this does no work (the library scan, 20
-- manifests one per frame, starts about 2 s after load). Battle signals: game.music_battle() (Wilds' own START / END),
-- and while our music can play, Wilds' battle music is muted (game.battle_music_silence; given back when turned off).
local scan_wait = 120

-- Output gain of everything DevilHunterWildsAudio plays (announcer and music), applied after mixing, before the plugin's
-- limiter (1.2.1+). The user, 2026-12-09, after a fight at volume 100: "both the announcer and the theme music need to
-- go up by 100%". Set once the plugin answers (it may load after this script); older plugins have no such call.
local OUTPUT_GAIN = 2.0
local out_gain_set = false
local function output_gain()
    if out_gain_set then return end
    local d = dhw_audio
    if type(d) ~= "table" then return end
    if type(d.set_output_gain) ~= "function" then out_gain_set = true; return end   -- 1.2.0: unity, nothing to do
    local ok, res = pcall(d.set_output_gain, OUTPUT_GAIN)
    out_gain_set = true
    if ok and res == true then ilog(("audio output gain x%.1f (limited at -1 dBFS)"):format(OUTPUT_GAIN))
    else elog("audio output gain failed: " .. tostring(ok and res or res)) end
end

local function music_frame(t, v, enabled)
    output_gain()
    if not MP then return end
    if not MP.scan.done then
        scan_wait = scan_wait - 1
        if scan_wait <= 0 then music.scan_step(MP) end
    end
    local testing = enabled and MP.test ~= nil
    local on = enabled and v.music_on
    game.battle_music_silence(on and music.can_play(MP))
    if not on and not testing then
        if music.busy(MP) then
            if MP.want ~= "off" or MP.state ~= "off" then music.stop_all(MP, 0.5) end
            music.update(MP, t, 0, 0.0)
        end
        return
    end
    music.configure(MP, v)
    if on then
        local b = game.music_battle()   -- called every frame while on (a gap re-syncs it)
        if b ~= nil and not testing then music.set_battle(MP, b) end
    end
    local rank, gauge = 0, 0.0
    if testing and not S.test.mfollow then
        rank, gauge = S.test.mrank, S.test.mfill
    elseif type(v.hud_test) == "number" then
        rank, gauge = v.hud_test, v.hud_test_fill or 0.0
    elseif cur_view then
        rank, gauge = cur_view.rank or 0, cur_view.fill or 0.0
    end
    music.update(MP, t, rank, gauge)
end

-- ------------------------------------------------------------------ frame

local function frame()
    local t = game.now()
    local dt = 0.0
    if last_t then
        dt = t - last_t
        if dt < 0.0 then dt = 0.0 elseif dt > 0.1 then dt = 0.1 end  -- a loading hitch must not skip timers
    end
    last_t = t
    settings.tick(S, t)

    local v = S.v
    if R.rules ~= v.rules then rebuild() end
    if not v.enabled or not R.core then
        if T.active then turbo.update(T, game.hunter, false, 1.0) end
        cur_view = nil
        pend.n = 0
        audio_fx(t, false)
        local okm, errm = pcall(music_frame, t, v, false)
        if not okm then game.warn_once("music", "music failed: " .. tostring(errm)) end
        return
    end
    announcer.configure(ann, v.announcer, v.volume, v.drop_lines)
    game.poll(t)
    turbo.update(T, game.hunter, v.turbo and game.turbo_allowed(game.others, v.turbo_mp_off), v.turbo_factor)

    local core, s = R.core, R.s
    local kind = game.reaction
    local dmg = game.take_damage()
    if dmg then took_total = took_total + 1 end
    -- Charge grace (the user, 2026-12-09): a damaging hit taken while charging that doesn't knock you out of it is held
    -- for charge_grace_s; landing a scoring hit in that time (the charged attack: a trade) cancels it, otherwise it
    -- pays as usual. A knockdown / caught reaction still pays at once.
    local grace = (s.tune and s.tune.charge_grace_s) or 1.5
    if dmg and (kind == nil or kind == "none") and grace > 0 and game.charging() then
        if not charge_hold.on then charge_hold.on, charge_hold.t, charge_hold.scored = true, t, sc.scored end
        dmg = false
    end
    if charge_hold.on then
        if sc.scored > charge_hold.scored then charge_hold.on = false              -- landed the attack: forgiven
        elseif t - charge_hold.t >= grace then charge_hold.on = false; dmg = true  -- no trade: the hit pays now
        end
    end
    -- a damaging hit reports "damage" for its landing frame only (nil after, so the next hit is a new charge); a
    -- knockdown / caught reaction action takes precedence. The core's penalty_mode decides whether "damage" pays.
    if dmg and (kind == nil or kind == "none") then kind = "damage" end
    if R.penalty ~= v.penalty then
        R.penalty = v.penalty
        pcall(function() s.tune.penalty_mode = v.penalty end)
    end
    core.react(s, kind, game.alive)
    core.tick(s, dt)
    collect_events()
    cur_view = core.view(s)
    cur_view.hit_seq = sc and sc.scored or 0  -- the HUD pulses its halo when this changes (one scoring hit = one pulse)
    audio_fx(t, v.hud_fx_audio and v.hud_show and v.hud_effects)
    hud_test_frame(t)
    local tm = S.test.mode
    -- cycle: this script drives the HUD with a forced rank and fill from the same clock that plays the voices, so
    -- letters and voices stay in step (in game 2026-12-09 the HUD's own cycle clock drifted against ours)
    if tm == 2 and test_rank >= 0 then
        v.hud_test = test_rank
        v.hud_test_fill = ((t - test_t0) % 2.0) / 2.0
    else
        v.hud_test = (tm == 1 and S.test.rank) or false
        v.hud_test_fill = S.test.fill
    end
    local okm, errm = pcall(music_frame, t, v, true)
    if not okm then game.warn_once("music", "music failed: " .. tostring(errm)) end
end
re.on_frame(function()
    local ok, err = pcall(frame)
    if not ok then
        game.warn_once("frame", "frame failed: " .. tostring(err))
    end
end)

-- ------------------------------------------------------------------ HUD (d2d)

if d2d and hud then
    d2d.register(function()
        if hud.init then
            local ok, err = pcall(hud.init)
            if not ok then elog("hud init failed: " .. tostring(err)); hud = nil end
        end
    end, function()
        if not hud or not cur_view or not S.v.hud_show then pend.n = 0; return end
        local ok, err = pcall(hud.draw, cur_view, pend, S.v)
        if not ok then game.warn_once("hud", "hud draw failed: " .. tostring(err)) end
        for i = 1, pend.n do pend[i] = nil end
        pend.n = 0
    end)
end

-- ------------------------------------------------------------------ menu

local L = { rank = 0, fill = 0.0, skill = 0.0, mp = 0.0, conc = 0.0 }
local ui = {
    live = L,
    reload_tuning = function()
        local was = S.v.rules
        R.rules = nil          -- forces a rebuild with the re-read tune.json on the next frame
        rebuild()
        ilog("tuning reloaded (" .. was .. ")")
    end,
    reset = function() if R.core then R.core.reset(R.s); score.reset(sc) end end,
    -- menu test: play the rank-drop line for a hit taken at rank r (5 S, 6 SS, 7 SSS); nothing else changes
    test_drop = function(r)
        local e = { type = "rank_down", from = r, to = r - 2, cause = "hit" }
        pcall(announcer.on_event, ann, e)
    end,
}
if MP then
    ui.music = {
        known = music.KNOWN_COUNT,
        list = function() return MP.lib.list end,
        status = function() return music.status(MP) end,
        start = function() music.test_start(MP) end,
        stop = function() music.test_stop(MP) end,
        stop_now = function() music.stop_all(MP, 0.3) end,
    }
end
re.on_draw_ui(function()
    if R.core and cur_view then
        local w = cur_view
        L.rank, L.fill, L.caution, L.skill, L.mp, L.conc = w.rank, w.fill, w.caution, w.skill, w.mp, w.conc
    end
    if sc then L.key, L.heavy, L.mv, L.scored = sc.last_key, sc.last_heavy, sc.last_sum, sc.scored end
    L.weapon = game.weapon_key and game.rec and game.weapon_key(game.rec.weapon) or "?"
    L.action, L.reaction, L.alive = game.action_name, game.reaction, game.alive
    L.penalty, L.taken, L.turbo_writes, L.others = penalty_text, took_total, T.writes, game.others
    L.sound = ann.name .. " " .. ann.nloaded .. " files, played " .. ann.played
    L.error = ann.err ~= "" and ann.err or (T.failed and T.err or "")
    if not R.core then L.error = "no rules core loaded (see the REFramework log)" end
    local ok, err = pcall(settings.draw_menu, S, ui)
    if not ok then game.warn_once("menu", "menu failed: " .. tostring(err)) end
end)

re.on_script_reset(function()
    if MP then pcall(music.shutdown, MP) end   -- stops and unloads every music stream
    pcall(game.battle_music_silence, false)    -- mid-fight: give Wilds its battle music back
    -- put the hunter's speed back when the scripts reload with Turbo running
    if T.active and game.hunter then pcall(turbo.update, T, game.hunter, false, 1.0) end
    if cap.started and type(dhw_audio) == "table" and dhw_audio.capture_stop then pcall(dhw_audio.capture_stop); cap.started = false end
end)

_G.DevilHunterWilds = R
