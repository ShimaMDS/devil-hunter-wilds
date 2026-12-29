-- Devil Hunter - Wilds (build B2): DMC5-style rank, meters, HUD, rank voices and Turbo for Monster Hunter Wilds.
-- This file only wires the modules together; the rules are in DevilHunterWilds/dmc5rank.lua (DMC5) and style.lua (MHGU),
-- the engine access in game.lua, hit -> move classification in score.lua. Per frame: one action read, one Turbo read,
-- the core tick. No allocation in on_frame or the draw callback (events are small pooled tables from the core).

local VERSION = "0.2.5"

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
-- 0.2.2 (2026-12-16): the image manager. The HUD modules register their images as sets; image_wants (below) says each
-- frame which sets are wanted, and the d2d callback loads / frees them (images.lua).
local IM
do
    local ok, m = pcall(require, "DevilHunterWilds.images")
    if ok then IM = m else elog("images.lua did not load (no HUD images): " .. tostring(m)) end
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

-- B3: DMC5 health and stamina bars. Each part is optional: a missing or broken one disables only the bars.
local BM, BG, HB   -- model (pure), engine access, d2d drawing
do
    local ok, m = pcall(require, "DevilHunterWilds.bars_model")
    if ok then BM = m else elog("bars_model.lua did not load (no bars): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.bars_game")
    if ok then BG = m else elog("bars_game.lua did not load (no bars): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.hud_bars")
    if ok then HB = m else elog("hud_bars.lua did not load (no bars): " .. tostring(m)) end
end

-- B3 add-on: party health bars (support hunters, online players). Same rule: a missing part disables only these bars.
local PG   -- engine access (the model and the drawing are bars_model / hud_bars)
do
    local ok, m = pcall(require, "DevilHunterWilds.party_game")
    if ok then PG = m else elog("party_game.lua did not load (no party bars): " .. tostring(m)) end
end

-- B3 part 2: the monster's DMC5 boss bar. Same rule: a missing or broken part disables only the monster bar.
local KM, KG, KH   -- model (pure), engine access, d2d drawing
do
    local ok, m = pcall(require, "DevilHunterWilds.boss_model")
    if ok then KM = m else elog("boss_model.lua did not load (no monster bar): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.boss_game")
    if ok then KG = m else elog("boss_game.lua did not load (no monster bar): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.hud_boss")
    if ok then KH = m else elog("hud_boss.lua did not load (no monster bar): " .. tostring(m)) end
end

-- Fair multi-hits (multihit.lua): every frame rate gets the 240 fps multi-hit tick count on average
local MH
do
    local ok, m = pcall(require, "DevilHunterWilds.multihit")
    if ok then MH = m else elog("multihit.lua did not load (no fair multi-hits): " .. tostring(m)) end
end
local mh_apply = MH and MH.apply or nil

-- Frame generation watch (fgwatch.lua, setting diag_fg_watch): a [DHW-FG] trail in the REFramework log for the endless
-- loading screens; runs whether the mod is enabled or not
local FW
do
    local ok, m = pcall(require, "DevilHunterWilds.fgwatch")
    if ok then FW = m else elog("fgwatch.lua did not load (no frame generation trail): " .. tostring(m)) end
end
local FW_UP = sdk.find_type_definition("via.Application"):get_method("get_UpTimeSecond()")
local fw_started = false

-- B5.1: Devil Trigger level 1 (state, input, sounds, HUD gauge; docs\spec-b5-1-level1.md). A missing or broken part disables
-- only Devil Trigger (or its sounds / its drawing).
local DT, DI, DS, HDT, DE, DP   -- effects (dt_effects), profiles (dt_profiles); state (pure), input (pure), sounds, d2d drawing
local DA                        -- the look on the hunter (dt_aura: the DMC5 flame aura)
local DW                        -- per-weapon effects (dt_weapons, B5.5)
do
    local ok, m = pcall(require, "DevilHunterWilds.devil_trigger")
    if ok then DT = m else elog("devil_trigger.lua did not load (no Devil Trigger): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_input")
    if ok then DI = m else elog("dt_input.lua did not load (no Devil Trigger button): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_sound")
    if ok then DS = m else elog("dt_sound.lua did not load (no Devil Trigger sounds): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.hud_dt")
    if ok then HDT = m else elog("hud_dt.lua did not load (no Devil Trigger gauge): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_effects")
    if ok then DE = m else elog("dt_effects.lua did not load (Devil Trigger has no effects): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_aura")
    if ok then DA = m else elog("dt_aura.lua did not load (no Devil Trigger look): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_weapons")
    if ok then DW = m else elog("dt_weapons.lua did not load (no per-weapon Devil Trigger effects): " .. tostring(m)) end
    ok, m = pcall(require, "DevilHunterWilds.dt_profiles")
    if ok then DP = m else elog("dt_profiles.lua did not load (default drain): " .. tostring(m)) end
end

local S = settings.new()
settings.load(S)

-- the Devil Trigger state; declared here because the cart / quest callbacks below end it
local dts, dti, dsnd   -- state, input, sound
local dtv = {          -- the view hud_dt.lua draws (times on the frame clock, -1000 = never)
    visible = false, now = 0.0, gauge = 0.0, on = false, need = DT and DT.NEED or 30.0,
    t_on = -1000.0, t_off = -1000.0, t_ready = -1000.0, t_empty = -1000.0,   -- (ready / empty: kept for the tests, not drawn)
}
local dt_last = "-"    -- the last DT event, for the menu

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
local counter_hold = { on = false, t = 0.0 }   -- a hit taken in a counter stance, waiting for the success action
local counter_ok_t = -100.0                    -- game.t when the last counter success action began
local block_hold = { on = false, t = 0.0 }     -- a hit taken while guarding, waiting to see whether the guard failed
local guard_react_t, damage_react_t = -100.0, -100.0   -- game.t when the last guard / damage reaction action began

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
    if type(name) == "string" then
        if name:find(score.COUNTER_SUCCESS) then counter_ok_t = game.t end
        if name:find(score.GUARD_REACTION) then guard_react_t = game.t end
        if score.is_damage_reaction(name) then damage_react_t = game.t end
    end
    if not S.v.enabled or not R.core then return end
    score.action_changed(sc, id, name, game.t)
end
local function on_cart()
    charge_hold.on = false
    if dts and dts.on then DT.stop(dts, "cart") end   -- the gauge is kept (the core's cart keeps the meters)
    if MP then music.end_battle(MP) end   -- the music fades out (1.5 s) even when the style rules are off
    -- 2026-12-16 (after 0.2.1): remember the cart; music_frame re-engages only once the hunter is back on their feet and
    -- Wilds still reports the fight (CART_REENGAGE_S). 0.2.1 forgot the battle state at once, so the music restarted from
    -- its intro during the cart animation, and Wilds' own END (0.24 s after the cart, the user's log 11:40) then played
    -- the outro over it.
    if game.bgm then game.bgm.cart_t = game.t end
    if not S.v.enabled or not R.core then return end
    R.core.cart(R.s)
    score.reset(sc)
end
local phase_of, phase_n = {}, 0   -- Silver Bullet: monster id -> fight phase (0 opening, 1 enraged, 2 low HP), sticky
-- The music follows the highest phase any monster reached this quest, not the selected monster's: with two monsters,
-- switching the lock-on between an enraged and a calm one flipped the sections back and forth and restarted them (the
-- user, 2026-12-13). Cleared at quest edges with phase_of.
local fight_phase = 0

local function on_quest_edge(kind)
    -- 2026-12-16: a quest that STARTS while a fight is already on (a field hunt becomes a quest mid-fight) leaves the fight
    -- alone. Before, this silenced the music for the rest of the fight (Wilds' battle never ended, so nothing re-engaged
    -- it: the user, Tempered Hirabami, 11:35) and reset the style rank and Devil Trigger mid-fight.
    local fighting = kind == "start" and game.bgm ~= nil and game.bgm.battle == true
    ilog("quest " .. tostring(kind) .. (fighting and " during a fight: music, rank and Devil Trigger kept" or ""))
    if fighting then return end
    if game.bgm then game.bgm.cart_t = nil end   -- a pending after-cart re-engage belongs to the old quest
    charge_hold.on = false
    phase_of, phase_n, fight_phase = {}, 0, 0
    -- 2026-12-16 (0.2.1): the monster bar's state (cache, selection, last hit) does not carry over between quests
    if KG then pcall(KG.reset) end
    game.boss_hit, game.boss_hit_t = nil, nil
    if dts and dts.on then DT.stop(dts, "quest") end   -- before the meters reset
    if MP then music.end_battle(MP) end
    if not R.core then return end
    R.core.reset(R.s)
    score.reset(sc)
end

local function on_counter()
    if not S.v.enabled or not R.core then return end
    score.bonus_event(sc, "counter", game.t)
end

local function on_offset(state)
    if not S.v.enabled or not R.core then return end
    score.bonus_event(sc, "offset", game.t)
end

game.init({ hit = on_hit, action = on_action, cart = on_cart,
    quest_start = function() on_quest_edge("start") end, quest_end = function() on_quest_edge("end") end,
    counter = on_counter, offset = on_offset })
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
-- Start is idempotent; a failed start is retried with a growing delay (10 s, 20 s ...) and the error logged once.
-- 0.2.5: plugin 1.2.4's capture_begin starts it in the background (capture_start blocks the game for up to 5 s when Windows
-- doesn't answer); after CAP_TRIES failures, or one slow capture_start of an older plugin, it stays off until the setting
-- is cycled. Before, it was tried every 2 minutes for ever.
local CAP_TRIES, CAP_SLOW_S = 5, 1.0
local spectrum = {}
for i = 1, 16 do spectrum[i] = 0.0 end
local cap = { started = false, next_try = 0.0, delay = 10.0, logged = "", fails = 0, waiting = false }
R.cap = cap
local function cap_failed(t, msg, slow)
    cap.started, cap.waiting = false, false
    cap.fails = slow and CAP_TRIES or cap.fails + 1
    if msg ~= cap.logged then cap.logged = msg; elog("audio-reactive HUD: capture failed: " .. msg) end
    if cap.fails >= CAP_TRIES then ilog("audio-reactive HUD: capture given up (the rings follow your hits instead)") end
    cap.next_try = t + cap.delay
    cap.delay = math.min(120.0, cap.delay * 2.0)
end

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
        cap.waiting, cap.fails, cap.next_try, cap.delay = false, 0, 0.0, 10.0
        if cur_view then cur_view.spectrum, cur_view.audio_level = nil, nil end
        return
    end
    local st = da.capture_state()
    if st == "running" then
        if cap.waiting then
            cap.waiting, cap.delay, cap.fails, cap.next_try = false, 10.0, 0, t + 10.0   -- one that dies again waits 10 s
            ilog("audio-reactive HUD: loopback capture running")
        end
    elseif st == "starting" then
        -- nothing to do yet
    elseif cap.waiting then
        cap_failed(t, (tostring(st):gsub("^failed: ", "")))
    elseif cap.fails < CAP_TRIES and t >= cap.next_try then
        if type(da.capture_begin) == "function" then
            local ok, a, b = pcall(da.capture_begin)
            if ok and a == true then cap.started, cap.waiting = true, true
            else cap_failed(t, tostring(ok and b or a)) end
        else
            local c0 = os.clock()
            local ok, a, b = pcall(da.capture_start)
            if ok and a == true then
                cap.started, cap.delay, cap.fails = true, 10.0, 0
                ilog("audio-reactive HUD: loopback capture running")
            else
                cap_failed(t, tostring(ok and b or a), os.clock() - c0 >= CAP_SLOW_S)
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
local out_gain_retry_t = nil   -- 2026-12-16 (0.2.1): after a failed call, the earliest time to try again (10 s)
local audio_old = false   -- the plugin has no set_output_gain (< 1.2.1): music and announcer at half level, no limiter
local function output_gain()
    if out_gain_set then return end
    local d = dhw_audio
    if type(d) ~= "table" then return end
    if type(d.set_output_gain) ~= "function" then   -- 1.2.0: unity, nothing to do but warn in the menu
        out_gain_set, audio_old = true, true
        ilog("DevilHunterWildsAudio.dll is older than 1.2.1 (no set_output_gain): music and announcer play at half level")
        return
    end
    local now = os.clock()
    if out_gain_retry_t and now < out_gain_retry_t then return end
    local ok, res = pcall(d.set_output_gain, OUTPUT_GAIN)
    if ok and res == true then
        out_gain_set = true
        ilog(("audio output gain x%.1f (limited at -1 dBFS)"):format(OUTPUT_GAIN))
    else
        -- 2026-12-16 (0.2.1): marked done only on success (one failure left the music at half level for the session): retry in 10 s
        out_gain_retry_t = now + 10.0
        game.warn_once("out_gain", "audio output gain failed (tried again every 10 s): " .. tostring(res))
    end
end

local after_test = false     -- the Music test ran and its track is still ending (music_frame)
local MUSIC_RUSH_HP = 0.30   -- Silver Bullet's final rush below this share of the monster's health
local CART_REENGAGE_S = 3.0  -- after a cart, the music may come back only this long after it, with the hunter alive again
-- The selected monster's input, filled by boss_frame (monster bar section below) and read here for the music phase. It
-- must be declared before music_frame: declared below it (until 2026-12-13), music_frame read an undefined global and
-- raised every frame while the music was on ("music failed: attempt to index a nil value (global 'kinp')").
local kinp = {
    ok = false, on = false, game_shows = true, id = 0, hp = 0.0, hp_max = 1.0, dead = false, has_st = false,
    st = 0.0, st_max = 1.0, tired = false, tired_left = 0.0, tired_len = 0.0, name = "", angry = false,
    cap_on = false, cap_t = 0.0,
}

local function music_frame(t, v, enabled)
    output_gain()
    if not MP then return end
    if not MP.scan.done then
        scan_wait = scan_wait - 1
        if scan_wait <= 0 then music.scan_step(MP) end
    end
    local testing = enabled and MP.test ~= nil
    local on = enabled and v.music_on
    -- After a cart: once the hunter is alive again (and CART_REENGAGE_S have passed), a fight Wilds still reports gets
    -- its music back (battle_signal re-engages when `reported` is cleared); if Wilds ended the fight, nothing happens and
    -- the next START engages as usual. Checked before the music-off return so the mark never goes stale.
    local bg = game.bgm
    if bg and bg.cart_t and game.alive and (game.t or 0) - bg.cart_t >= CART_REENGAGE_S then
        if on and bg.battle and MP.state == "off" and MP.want == "off" then bg.reported = nil end
        bg.cart_t = nil
    end
    game.battle_music_silence(on and music.can_play(MP))
    -- (0.2.4) while the music is off, the mod is disabled, or the test plays and fades out, forget what our music was told,
    -- so a fight that is still on engages again. Before, Stop on the Music test, or the mod switched off and on, left the
    -- rest of that fight without any music (Wilds' own muted too).
    if testing then after_test = true elseif after_test and not music.busy(MP) then after_test = false end
    if not on or testing or after_test then game.music_resync() end
    if not on and not testing then
        if music.busy(MP) then
            if MP.want ~= "off" or MP.state ~= "off" then music.stop_all(MP, 0.5) end
            music.update(MP, t, 0, 0.0)
        end
        return
    end
    music.configure(MP, v)
    if on and not testing and not after_test then
        local b = game.music_battle()   -- called every frame while on (a gap re-syncs it)
        if b == "pre" and not game.in_quest then
            -- (0.2.4) a new fight out in the field: Silver Bullet starts from its opening. Quest edges clear this too,
            -- but between field fights there may be none.
            phase_of, phase_n, fight_phase = {}, 0, 0
        end
        if b ~= nil then music.set_battle(MP, b) end
    end
    -- a monster down (dead / captured): its fight won't resume after the outro (game.battle_signal's RESUME_S)
    if on and not testing and kinp.ok and kinp.dead then game.music_no_resume() end
    if on and not testing and kinp.ok and not S.test.boss then
        -- Silver Bullet's phase: enraged -> Devil Trigger, below MUSIC_RUSH_HP -> rush; neither goes back this fight
        local id = kinp.id
        local ph = phase_of[id]
        if ph == nil then
            phase_n = phase_n + 1
            if phase_n > 32 then phase_of, phase_n = {}, 1 end
            ph = 0
        end
        if kinp.angry and ph < 1 then ph = 1 end
        if kinp.hp_max > 0 and kinp.hp < kinp.hp_max * MUSIC_RUSH_HP and not kinp.dead then ph = 2 end
        if ph > fight_phase then
            ilog(("music phase %s: %s at %.1f %% HP"):format(ph == 1 and "Devil Trigger (enraged)" or "rush (low HP)",
                tostring(kinp.name), kinp.hp_max > 0 and 100 * kinp.hp / kinp.hp_max or 0))
        end
        phase_of[id] = ph
        if ph > fight_phase then fight_phase = ph end
        music.set_phase(MP, fight_phase)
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

-- ------------------------------------------------------------------ bars (B3)
-- Per frame: read the hunter's values and Wilds' panels into binp, then the model makes the view the d2d callback draws.
-- `active` = the mod is enabled and bars_on. Off (or the feature failed): Wilds' own bars come back at once and ours fade out.
-- The Bars test ignores the game and never touches Wilds' panels.
local binp = {
    ok = false, on = false, game_shows = true, hp = 0.0, red = 0.0, max = 100.0, max_nom = 100.0,
    st = 0.0, st_max = 100.0, tough = 0.0, tough_max = 0.0, heat = false, cold = false, danger = false, low_pct = 25,
}
local bst = BM and BM.new() or nil
local bars_was_on = false
R.bars, R.bars_input = bst, binp   -- for the dev bridge

-- Watchdog (review 2026-12-13): Wilds' bars are hidden only while ours are really being drawn. The d2d callback counts
-- each pass that drew the bars without an error (or had nothing to draw); if that count stops moving for DRAW_GRACE_S (no
-- d2d plugin, a failed image init, a draw that keeps throwing), Wilds' own bars come back. In seconds, not frames: d2d
-- redraws at most max_update_rate times a second (60 by default), so at a high fps several game frames pass per draw.
R.bars_drawn = 0
local DRAW_GRACE_S = 0.25
local drawn_seen, drawn_t = -1, -1000.0
local function drawing_live(t)
    if R.bars_drawn ~= drawn_seen then drawn_seen, drawn_t = R.bars_drawn, t end
    return HB ~= nil and R.bars_drawn > 0 and t - drawn_t <= DRAW_GRACE_S
end

local function bars_frame(t, active)
    if not bst or not BG then return end
    local v = S.v
    if active and not bars_was_on then pcall(BG.retry) end   -- turned on again: try again after a failure
    bars_was_on = active
    binp.low_pct = v.bars_low_hp
    local live = drawing_live(t)
    if active and S.test.bars then
        BM.test_inputs(binp, t)
        binp.on = true
    elseif active and not BG.failed then
        binp.on = true
        BG.read(binp, game.hunter, game.addr)
        if binp.ok then
            BG.panels(binp, live)
            if not live and BG.hidden then pcall(BG.restore) end      -- ours aren't drawing: never leave the player without bars
        else
            binp.game_shows = false
            if BG.hidden then pcall(BG.restore) end   -- no hunter (loading, a cart): the game's own bars are not ours to hide
        end
    else
        binp.on, binp.ok = false, false
        if BG.hidden then pcall(BG.restore) end
        if active and BG.failed and not R.bars_failed_logged then
            R.bars_failed_logged = true
            elog("bars: feature disabled after repeated failures (" .. tostring(BG.err) .. "); Wilds' bars restored")
        end
    end
    BM.update(bst, binp, t)
end

local function bars_safe(t, active)
    local ok, err = pcall(bars_frame, t, active)
    if not ok then
        game.warn_once("bars", "bars failed: " .. tostring(err))
        if BG and BG.hidden then pcall(BG.restore) end
    end
end

-- ------------------------------------------------------------------ party bars (B3 add-on, docs\spec-b3-party.md)
-- Per frame: party_game reads up to 4 member rows into pin[i] (which are the models' input tables), one bars_model state per
-- row makes its view, and the d2d callback draws them after the player's bars. Wilds' party gauges are hidden only while the
-- d2d callback has drawn the party bars within DRAW_GRACE_S (own counter, same rule as the player's bars).
local HUD_FULL_RATE = 1000    -- d2d max_update_rate while hud_full_rate is on: in effect, every frame
local D2D_DEFAULT_RATE = 60   -- the d2d plugin's default; only this is lifted (any other value is the player's choice)
local d2d_rate = nil          -- the d2d script's own Max Update Rate, as last read
local PARTY_ROWS = 4
local pin, pst, pkey = {}, {}, {}
for i = 1, PARTY_ROWS do
    pin[i] = {
        ok = false, on = false, game_shows = true, shown = false, hp = 0.0, red = 0.0, max = 100.0, max_nom = 100.0,
        st = 100.0, st_max = 100.0, tough = 0.0, tough_max = 0.0, heat = false, cold = false, danger = false, low_pct = 25,
        x = 0.0, y = 0.0, key = nil,
    }
    pst[i] = BM and BM.new() or nil
end
local party_was_on = false
R.party, R.party_input = pst, pin    -- for the dev bridge
R.party_drawn = 0
local pdrawn_seen, pdrawn_t = -1, -1000.0
local function party_drawing_live(t)
    if R.party_drawn ~= pdrawn_seen then pdrawn_seen, pdrawn_t = R.party_drawn, t end
    return HB ~= nil and R.party_drawn > 0 and t - pdrawn_t <= DRAW_GRACE_S
end

local function party_frame(t, active)
    if not (BM and PG and HB and pst[1]) then return end
    if active and not party_was_on then pcall(PG.retry) end   -- turned on again: try again after a failure
    party_was_on = active
    if active and not PG.failed then
        PG.read(pin)
        local low = S.v.bars_low_hp
        for i = 1, PARTY_ROWS do
            local p = pin[i]
            if p.key ~= pkey[i] then BM.forget(pst[i]); pkey[i] = p.key end   -- another hunter in this row: no hit from the jump
            p.on, p.game_shows, p.low_pct = true, p.shown, low
        end
        if party_drawing_live(t) then PG.hide(true) else PG.restore() end
    else
        for i = 1, PARTY_ROWS do pin[i].on, pin[i].ok = false, false end
        PG.restore()
        if active and PG.failed and not R.party_failed_logged then
            R.party_failed_logged = true
            elog("party bars: feature disabled after repeated failures (" .. tostring(PG.err) .. "); Wilds' gauges restored")
        end
    end
    for i = 1, PARTY_ROWS do BM.update(pst[i], pin[i], t) end
end

local function party_safe(t, active)
    local ok, err = pcall(party_frame, t, active)
    if not ok then
        game.warn_once("party", "party bars failed: " .. tostring(err))
        if PG then pcall(PG.restore) end
        for i = 1, PARTY_ROWS do if pst[i] then pst[i].view.visible = false end end
    end
end

-- ------------------------------------------------------------------ monster bar (B3 part 2)
-- Per frame: boss_game picks the monster and reads it into kinp, then boss_model makes the view the d2d callback draws.
-- The bar hides whenever Wilds hides its HUD (part 1's rule, BG's shows()): bars_frame has just read it when the bars are
-- live, otherwise we ask BG.panels ourselves (hide = false: never touches Wilds' panels).
-- (kinp, the monster's input, is declared above music_frame, which reads it for Silver Bullet's phases)
local pinp = { game_shows = true }
local kst = KM and KM.new() or nil
local boss_was_on = false
local last_boss_hit_t = -100.0
R.boss, R.boss_input = kst, kinp

-- read_only: the bar is off but the music follows the monster (Silver Bullet): read it without drawing
local function boss_frame(t, active, read_only)
    if not kst or not KG then return end
    -- turned on again: try again after a failure (0.2.4: also when only the reading for the music had stayed on)
    if (active and boss_was_on ~= "bar") or (read_only and not boss_was_on) then pcall(KG.retry) end
    boss_was_on = active and "bar" or (read_only and "read") or false
    if active and S.test.boss then
        KM.test_inputs(kinp, t, S.test.boss_low)
        kinp.on = true
    elseif read_only and not active and not KG.failed then
        kinp.on = false
        if game.boss_hit and game.boss_hit_t ~= last_boss_hit_t then
            last_boss_hit_t = game.boss_hit_t
            KG.note_hit(game.boss_hit, last_boss_hit_t)
        end
        KG.read(kinp, t)
    elseif active and not KG.failed then
        kinp.on = true
        local bars_live = S.v.bars_on and BG and not S.test.bars and not BG.failed and binp.ok
        if bars_live then
            kinp.game_shows = binp.game_shows
        elseif BG then
            pcall(BG.panels, pinp, false)
            kinp.game_shows = pinp.game_shows ~= false
        else
            kinp.game_shows = true
        end
        if game.boss_hit and game.boss_hit_t ~= last_boss_hit_t then
            last_boss_hit_t = game.boss_hit_t
            KG.note_hit(game.boss_hit, last_boss_hit_t)
        end
        KG.read(kinp, t)
    else
        kinp.on, kinp.ok = false, false
        if active and KG.failed and not R.boss_failed_logged then
            R.boss_failed_logged = true
            elog("monster bar: feature disabled after repeated failures (" .. tostring(KG.err) .. ")")
        end
    end
    KM.update(kst, kinp, t)
end

local function boss_safe(t, active, read_only)
    local ok, err = pcall(boss_frame, t, active, read_only)
    if not ok then game.warn_once("boss", "monster bar failed: " .. tostring(err)) end
end

local wh_cache = { t = -100.0, v = false }
local function wildshud_warning()
    local now = game.now()
    if now - wh_cache.t > 3.0 then
        wh_cache.t = now
        wh_cache.v = KG and KG.wildshud_on() or false
    end
    return wh_cache.v
end

-- ------------------------------------------------------------------ Devil Trigger (B5.1)
-- Per frame (dt_frame, after the core's tick): the button's press edge, the state's tick (drain, cooldown, ready), the sound
-- settings and the HUD view. Events go to the sounds and to the view's times; the effects (dt_effects, dt_weapons) and the look run from here too.
local function dt_event(kind, cause)
    local t = dtv.now
    if kind == "dt_on" then dtv.t_on = t
    elseif kind == "dt_off" then dtv.t_off = t
    elseif kind == "dt_ready" then dtv.t_ready = t
    elseif kind == "dt_empty" then dtv.t_empty = t end
    dtv.on = dts.on
    dt_last = cause and (kind .. " (" .. cause .. ")") or kind
    if DS then
        local ok, err = pcall(DS.on_event, dsnd, kind, cause)
        if not ok then game.warn_once("dt_sound", "Devil Trigger sound failed: " .. tostring(err)) end
    end
end
if DT then dts = DT.new(dt_event) end
local dfx = DE and DE.new() or nil   -- Devil Trigger's effects on the hunter (speed factor, regen, armour)
R.dt_fx = dfx
local daura = DA and DA.new() or nil  -- Devil Trigger's look (the flame aura effect)
R.dt_aura = daura
local dwp = DW and DW.new() or nil     -- the per-weapon effects' state (hooks gated by it)
R.dt_weapons = dwp
if dwp and DW.install_hooks then   -- gated hooks (stamina, sharpness, timers, fire rate, guard reaction); they do nothing until DT runs
    local ok, res = pcall(DW.install_hooks, dwp)
    if not ok then elog("Devil Trigger weapon effects: hooks not installed: " .. tostring(res)) end
end
if daura and DA.install_equip_hook then   -- the aura lets go of the hunter during a gear change (dt_aura.lua)
    local ok, res = pcall(DA.install_equip_hook, daura)
    if not ok or not res then elog("Devil Trigger look: gear-change hook not installed: " .. tostring(res)) end
end
if game.install_pad_block then   -- the DT pad combo is kept from the game (game.lua; setting dt_pad_block)
    local ok, res, why = pcall(game.install_pad_block)
    if not ok or (not res and why) then
        elog("Devil Trigger button: the game will still see the combo: " .. tostring(why or res))
    end
end
if game.install_key_block then   -- the DT keyboard key, the same way (game.lua; the same setting)
    local ok, res, why = pcall(game.install_key_block)
    if not ok or (not res and why) then
        elog("Devil Trigger key: the game will still see the key: " .. tostring(why or res))
    end
end
-- our window's Cinzel lettering (settings.lua's DMC5 theme): fonts must be loaded at script load
if settings.load_fonts then
    local ok, res = pcall(settings.load_fonts)
    if not ok or not res then ilog("window font not loaded (plain font used): " .. tostring(res)) end
end
if dfx and DE.install_roar_hook then   -- DT negates roars (dt_effects.lua); a failed hook only loses that
    local ok, res = pcall(DE.install_roar_hook, dfx)
    if not ok or not res then elog("Devil Trigger roar hook not installed: " .. tostring(res)) end
end
if DI then dti = DI.new() end
if DS then dsnd = DS.new() end
R.dt, R.dt_input, R.dt_sound, R.dt_view = dts, dti, dsnd, dtv   -- for the dev bridge and the tests

local dt_addr = nil                                 -- the master hunter's address last frame
local dt_shows = { t = -100.0, v = true }
local dt_cap_msg = ""

-- does Wilds show its HUD now (the bars' rule: bars_game's panel check)
local function dt_game_shows(t, v)
    if v.bars_on and BG and not S.test.bars and not BG.failed and binp.ok then return binp.game_shows ~= false end
    if kinp.on and not S.test.boss then return kinp.game_shows ~= false end
    if t - dt_shows.t > 0.2 then
        dt_shows.t = t
        if BG then
            pcall(BG.panels, pinp, false)
            dt_shows.v = pinp.game_shows ~= false
        else
            dt_shows.v = true
        end
    end
    return dt_shows.v
end

-- the binding capture's result into the settings
local function dt_capture_done(v)
    local r = dti.cap_result
    if not r then return end
    dti.cap_result = nil
    if r == "pad" then v.dt_pad_combo = dti.cap_value; settings.touch(S); dt_cap_msg = "Controller combo set: " .. DI.combo_name(dti.cap_value)
    elseif r == "key" then v.dt_key = dti.cap_value; settings.touch(S); dt_cap_msg = "Keyboard key set: " .. DI.key_name(dti.cap_value)
    else dt_cap_msg = "Nothing was captured; the old binding is kept." end
end

-- active = the mod is on with a rules core
-- The DT gauge's anchor in Wilds' GUI space (hud_dt.lua M.anchor, 2026-12-16): the game's health panel (GUI020003)
-- position and its view's ScreenSize, read once a second; a failed read keeps the last anchor (or none: the old % formula).
local dt_anchor = { vw = 0, vh = 0, dx = 0, dy = 0, next_t = -1, SM = nil, SMT = nil, GUI_T = nil }
local function read_dt_anchor()
    local a = dt_anchor
    a.SM = a.SM or sdk.get_native_singleton("via.SceneManager")
    a.SMT = a.SMT or sdk.find_type_definition("via.SceneManager")
    a.GUI_T = a.GUI_T or sdk.typeof("via.gui.GUI")
    local scene = sdk.call_native_func(a.SM, a.SMT, "get_CurrentScene()")
    local go = scene and scene:call("findGameObject(System.String)", "GUI020003")
    local gui = go and go:call("getComponent(System.Type)", a.GUI_T)
    local view = gui and gui:call("get_View")
    if not view then return end
    local size = view:call("get_ScreenSize")
    local root = view:call("get_Child")
    local gp = root and root:call("get_GlobalPosition")
    if not (size and gp) then return end
    a.vw, a.vh = size.w, size.h
    a.dx, a.dy = gp.x - HDT.HP_BASE_X, gp.y - HDT.HP_BASE_Y
    HDT.anchor = a
end

local function dt_frame(t, dt, active)
    if not (DT and dts) then return end
    local v = S.v
    dtv.now = t
    if not (active and v.dt_on) then
        -- 2026-12-16 (0.2.1): the button blocks are released here too; they were only set below, so the last combo / key
        -- stayed blocked after DT or the mod was switched off (RB+X never used an item).
        if game.pad_block then game.pad_block.combo = 0 end
        if game.key_block then game.key_block.vk = 0 end
        if dts.on then DT.stop(dts, "disabled") end
        if dfx then DE.update(dfx, game.hunter, false, false, t, 0, false, DE.ARMOUR_ROUTE) end   -- every effect off, this frame
        if daura then DA.update(daura, game.hunter, v.dt_look == "dmc5", false, t, v.dt_colour) end   -- the aura off
        if dwp then DW.update(dwp, game.hunter, nil, nil, false, dt, nil, v, nil) end   -- the weapon effects off
        dtv.visible, dtv.on = false, false
        return
    end
    -- 2026-12-16 (0.2.1): the anchor read (a findGameObject once a second) only runs while DT is active, not in menus / the hub
    if HDT and HDT.place and t >= dt_anchor.next_t then
        dt_anchor.next_t = t + 1.0
        local ok = pcall(read_dt_anchor)
        if not ok then dt_anchor.next_t = t + 10.0 end   -- try again later; the old anchor (or the % formula) stays
    end
    local s = R.s
    if game.addr ~= dt_addr then
        if dts.on then DT.stop(dts, "hunter") end
        dt_addr = game.addr
    end
    if dsnd then DS.configure(dsnd, v.dt_sound_set, v.dt_volume) end
    if dti then
        local combo, key = v.dt_pad_combo, v.dt_key
        -- keep the combo from the game (not while a new combo is being chosen, nor with Devil Trigger off)
        if game.pad_block then
            game.pad_block.combo = (v.dt_pad_block and v.dt_on and dti.cap ~= "pad") and combo or 0
        end
        if game.key_block then
            game.key_block.vk = (v.dt_pad_block and v.dt_on and dti.cap ~= "key") and key or 0
        end
        local pad = nil
        if combo ~= 0 or dti.cap == "pad" then pad = game.pad_bits(t) end
        local blocked = (combo ~= 0 or key ~= 0) and (S.win_open or game.ui_open())   -- REFramework's menu or our window
        local pressed = DI.poll(dti, t, combo, key, pad, game.key_down, blocked)
        if dti.cap_result then dt_capture_done(v) end
        if pressed and game.alive and game.hunter then DT.press(dts, s) end   -- (0.2.4) not while carted: it cost 1.5 bars
    end
    -- "drain only in combat": the monster bar's read (boss_game's selection, already made this frame) says whether a large
    -- monster is in combat; if that read is unavailable the gauge drains as usual
    local paused = false
    if v.dt_drain_combat_only and KG and not KG.failed then paused = not (kinp.ok and not kinp.dead) end
    -- Test switch (2026-12-15, the user): the gauge stays full and DT is started again whenever it is off and its cooldown
    -- is over (so a press or any end only interrupts it for a second). 2026-12-16 (the user: keep its code for later, and
    -- for a full always-on hunt to see the performance): DEV ONLY, active only when the dev script (DevilHunterWilds_dev.lua,
    -- never in the release zip) has defined DHW_DEV; a public install ignores a saved true.
    if v.dt_debug_always and s and rawget(_G, "DHW_DEV") then
        s.mp = 100.0
        if not dts.on and dts.cool <= 0.0 then DT.press(dts, s); s.mp = 100.0 end
        paused = true
    end
    local prof = DP and DP.for_weapon(game.rec and game.weapon_key and game.weapon_key(game.rec.weapon) or nil) or nil
    DT.tick(dts, s, dt, paused, prof and prof.drain or nil)
    local fx_on = dts.on and game.turbo_allowed(game.others, v.dt_mp_off)
    if dfx then
        -- the effects run while DT is on (and, with dt_mp_off, no real other player is in the session); any end clears them now
        DE.update(dfx, game.hunter, true, fx_on, t, v.dt_regen, v.dt_armour and (prof == nil or prof.armour == "flinch"), DE.ARMOUR_ROUTE)
    end
    -- B5.5: the weapon's own effect, with the same `on`; skill moves come from score's counters (the master's only)
    if dwp then
        local ok, err = pcall(DW.update, dwp, game.hunter, nil, nil, fx_on, dt, sc and sc.bonus_n or nil, v, game.action_name)
        if not ok then game.warn_once("dt_weapons", "Devil Trigger weapon effects failed: " .. tostring(err)) end
    end
    -- the look is only drawn on this PC, so it shows in multiplayer too
    if daura then DA.update(daura, game.hunter, v.dt_look == "dmc5", dts.on, t, v.dt_colour) end
    dtv.gauge, dtv.on = s.mp, dts.on
    -- no hunter (title screen, loading): nothing to show; the panel fallback in dt_game_shows says "shown" there
    -- (0.2.4) its own thing: "Show the style rank" off hides the letter only (it used to hide this gauge as well)
    dtv.visible = game.hunter ~= nil and dt_game_shows(t, v)
end

-- ------------------------------------------------------------------ image sets (0.2.2, docs\spec-0.2.2-vram.md)
-- Which HUD image sets are wanted this frame. images.lua loads wanted sets in the d2d callback (a few images per draw)
-- and frees a set FREE_AFTER_S (30 s) after it stops being wanted. Measured 2026-12-16: every image loaded at startup
-- held ~1.9 GB of VRAM, which ran 8 GB cards out in the busy Grand Hub; now the hub keeps only what it shows (the bars,
-- the DT gauge). "fight" = a quest, Wilds' battle music, a rank on screen, or a monster selected by the monster bar;
-- the HUD, bars and monster bar tests want what they draw.
-- Step 2 (2026-12-16, measured: a fight still held all 7 ranks, ~830 images, and rank D showed ~5 s late because sets
-- loaded in registration order at about one 512 px image a frame): one set per rank. Wanted: the current rank r (D while
-- there is no rank, ready for the first hits), r + 1 (a climb), r - 1 (a decay drop) and where a paying hit lands (two
-- ranks down, S and above land on B: dmc5rank.lua react, tune pen_ranks / pen_cap_rank: that letter shows at once); the
-- current rank's dissolve while its caution countdown runs; the next rank's landing art. Urgent (loaded first, with
-- IM.URGENT_MS a draw) = what the HUD needs now: the current rank, its dissolve, bars, DT gauge, monster bar.
-- Priorities (lower loads first): bars 1, DT gauge 2, monster bar 3, ranks 4 (the current one is urgent, so it loads
-- before its neighbours), dissolve 6, style_fx 7, landing art 8, DT effects 9, the rest 10.
-- Step 3 (2026-12-16, measured: from 2 bars all the DT effect art loaded, ~1,230 images, and ranks left behind after a
-- climb to SSS and a drop stayed for their 30 s; worst moment 5.96 GB): the DT outline and lightning per bar count, and
-- the per-rank and per-bar-count sets freed 10 s (IM.FREE_SHORT_S) after they stop being wanted.
local SET_R, SET_DIS, SET_RANKUP = {}, {}, {}      -- the names hud_dmc5.lua registers (built once: no strings per frame)
for r = 1, 7 do SET_R[r], SET_DIS[r], SET_RANKUP[r] = "style_r" .. r, "style_dis_r" .. r, "style_rankup_r" .. r end
local DT_POS = (HDT and HDT.SET_POSSIBLE) or {}    -- (step 3) [3..10] / [1..10]: the names hud_dt.lua registers
local DT_LT = (HDT and HDT.SET_LIGHTNING) or {}
local IMAGE_SETS = { "style_fx", "style_halo_pink", "bars", "bars_glass", "boss", "dt_gauge", "dt_ready_break" }
for r = 1, 7 do
    IMAGE_SETS[#IMAGE_SETS + 1] = SET_R[r]
    IMAGE_SETS[#IMAGE_SETS + 1] = SET_DIS[r]
    IMAGE_SETS[#IMAGE_SETS + 1] = SET_RANKUP[r]
end
for n = 3, 10 do if DT_POS[n] then IMAGE_SETS[#IMAGE_SETS + 1] = DT_POS[n] end end
for b = 1, 10 do if DT_LT[b] then IMAGE_SETS[#IMAGE_SETS + 1] = DT_LT[b] end end
local function image_wants(v, on)
    if not IM then return end
    local W = IM.want
    if not on then
        IM.set_hold(false)                           -- (0.2.3) disabled: nothing held, everything unwanted
        for i = 1, #IMAGE_SETS do W(IMAGE_SETS[i], false) end
        return
    end
    local bg = game.bgm
    local fight = game.in_quest or (bg ~= nil and bg.battle == true) or (cur_view ~= nil and (cur_view.rank or 0) > 0)
        or kinp.ok or (v.hud_test and true or false)
    -- (0.2.3, 2026-12-16) nothing is freed in a quest or a fight (spec-0.2.3-images.md): rank sets freed 10 s after use and
    -- decoded again cost 13 % of the main thread's samples in a fight. The hub (no quest, no fight) frees as in 0.2.2.
    -- Setting images_keep (default on) = this hold + the preload below; off = exactly 0.2.2 (less VRAM in quests, up to
    -- ~1.2 GB measured, for 8 GB cards that need it).
    -- (0.2.3, 2026-12-16, spec-0.2.3-images.md part 2) lean only in the Grand Hub (game.in_hub, stage 502): anywhere else
    -- (field, base camps, arena, training area) nothing is freed and the fight sets preload while calm, in a quest or
    -- not, so a field fight start loads nothing. Keep off: exactly 0.2.2.
    local keep = v.images_keep and true or false
    local away = not game.in_hub
    IM.set_hold(keep and (fight or away))
    local style = v.hud_show and fight
    -- the rank the HUD shows: the HUD test's forced rank, else the core's
    local test = type(v.hud_test) == "number"
    local rk = test and v.hud_test or (cur_view ~= nil and cur_view.rank) or 0
    -- (0.2.3) the calm window of a quest: in the quest, no battle yet, rank 0. Every set the settings can draw in a fight
    -- is also wanted (never urgent), so the fight finds them loaded. Out of the window the extra wants stop; hold keeps
    -- what was loaded.
    -- (0.2.3) the calm window is anywhere away from the hub, not only in a quest
    local pre = keep and away and not (bg ~= nil and bg.battle == true) and rk == 0
        and not v.hud_test
    local pre_hud = pre and v.hud_show
    local pre_fx = pre_hud and v.hud_effects
    local pre_bars = pre and (v.bars_on or v.party_bars_on)   -- (0.2.4) the party bars use the same art
    local pre_dt = pre and v.dt_on
    local r = rk < 1 and 1 or (rk > 7 and 7 or rk)
    local hit_to = 0                                 -- where a paying hit at rank r lands (0: none / not known)
    local tn = R.s and R.s.tune
    if rk >= 1 and tn and type(tn.pen_ranks) == "number" then
        hit_to = rk - tn.pen_ranks
        local cap = tn.pen_cap_rank
        if rk >= 5 and type(cap) == "number" and hit_to > cap then hit_to = cap end
    end
    local caution = style and not test and rk >= 1 and cur_view ~= nil and cur_view.caution_left ~= nil
    local fx = style and v.hud_effects
    local short = IM.FREE_SHORT_S                    -- (step 3) per-rank / per-bar-count sets: freed 10 s after use
    for i = 1, 7 do
        local now_r = style and i == r
        W(SET_R[i], now_r or (style and (i == r + 1 or i == r - 1 or i == hit_to)) or pre_hud, now_r, 4, short)
        W(SET_DIS[i], (caution and i == r) or pre_hud, caution and i == r, 6, short)
        W(SET_RANKUP[i], (fx and i == r + 1) or pre_fx, false, 8, short)
    end
    W("style_fx", fx or pre_fx, false, 7)
    W("style_halo_pink", (fx and v.hud_caution_halo) or (pre_fx and v.hud_caution_halo), false, 10)  -- drawn among the effects
    -- the bars: while Wilds' own bars would show (their game_shows), or ours still show / fade
    local bars = v.bars_on and ((binp.ok and binp.game_shows ~= false) or S.test.bars or (bst ~= nil and bst.view.visible))
    if not bars and v.party_bars_on then
        for i = 1, PARTY_ROWS do
            local p = pin[i]
            if (p.ok and p.shown) or (pst[i] ~= nil and pst[i].view.visible) then bars = true break end
        end
    end
    W("bars", bars or pre_bars, bars, 1)             -- (0.2.3) urgent only by today's rule, never because of the preload
    W("bars_glass", v.bars_glass and (bars or (pre and v.bars_on)), false, 10)
    local boss = v.boss_on and (fight or S.test.boss or (kst ~= nil and kst.view.visible))
    W("boss", boss or (pre and v.boss_on), boss, 3)
    -- the DT gauge while it shows; its effects from 2 bars on (preloaded before the 3-bar point) or while DT runs
    local dtg = v.dt_on and dtv.visible
    local g = dtv.gauge or 0
    local two = dtg and g >= 20
    W("dt_gauge", dtg or pre_dt, dtg, 2)
    W("dt_ready_break", two or pre_dt, false, 9)
    -- (step 3) per bar count, the count hud_dt draws (HDT.possible_n / lightning_n). DT off, from 2 bars: the outline of
    -- the current count (urgent once drawn, from 3) and the next one (the gauge only fills while DT is off), and the strip a
    -- trigger would show: a trigger pays DT.COST (1.5 bars) first, so it is lightning_n(gauge - COST) at the trigger point
    -- (e.g. 3.0 bars -> 2, 3.7 -> 3), not the outline's count. DT on: the strip drawn now (urgent) and the next one down
    -- (DT drains it; a hit that lifts the gauge again finds the strip above still held for its 10 s).
    local dton = dtg and dtv.on
    local pn, ln, lt = -1, 0, 0                      -- outline drawn (or next) / strip drawn now / strip at a trigger
    if HDT and dtg then
        if dton then
            ln = HDT.lightning_n(g)
        elseif two then
            pn = HDT.possible_n(g)
            local need, cost = DT and DT.NEED or 30.0, DT and DT.COST or 15.0
            lt = HDT.lightning_n((g > need and g or need) - cost)
        end
    end
    -- (2026-12-16, the user saw the DT art pop in 0.2-0.5 s late in a field fight: a 114-image outline takes ~15-30
    -- draws at the 3 ms budget, behind rank sets reloading at priority 4-8) the outline 2 ahead is preloaded too, the
    -- next outline loads at priority 5 (right after the ranks), and the trigger's strip is urgent once DT can trigger.
    local ready = two and g >= (DT and DT.NEED or 30.0)
    for n = 3, 10 do
        if DT_POS[n] then
            -- (0.2.4) 5 only for the outline drawn now and the next one. It was 5 for all but one, so the calm preload
            -- loaded every outline before the dissolves, bursts and landing art a fight needs first.
            W(DT_POS[n], n == pn or n == pn + 1 or n == pn + 2 or pre_dt, n == pn, (n == pn or n == pn + 1) and 5 or 9, short)
        end
    end
    for b = 1, 10 do
        if DT_LT[b] then
            W(DT_LT[b], (ln > 0 and (b == ln or b == ln - 1)) or b == lt or pre_dt, b == ln or (ready and b == lt),
              (b == ln or b == lt) and 5 or 9, IM.FREE_STRIP_S)
        end
    end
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
    game.active = (v.enabled and R.core) and true or false   -- 2026-12-16 (0.2.1): the hit hooks do nothing while the mod is disabled
    if not v.enabled or not R.core then
        game.multihit = nil
        cur_view = nil
        pend.n = 0
        bars_safe(t, false)   -- the mod is off: Wilds' own bars come back
        party_safe(t, false)
        boss_safe(t, false)
        audio_fx(t, false)
        local okd, errd = pcall(dt_frame, t, dt, false)   -- ends a running Devil Trigger ("disabled")
        if not okd then game.warn_once("dt", "Devil Trigger failed: " .. tostring(errd)) end
        if T.active then turbo.update(T, game.hunter, false, 1.0) end   -- after the Devil Trigger end: speed back in the same frame
        local okm, errm = pcall(music_frame, t, v, false)
        if not okm then game.warn_once("music", "music failed: " .. tostring(errm)) end
        image_wants(v, false)   -- nothing drawn: every image set is freed after its grace
        return
    end
    announcer.configure(ann, v.announcer, v.volume, v.drop_lines)
    game.poll(t)
    -- d2d redraws at most max_update_rate times a second (60 unless the player raised it in reframework-d2d.json), so above
    -- 60 fps the HUD only moved every other frame. The d2d script resets the rate inside its own draw, i.e. after the
    -- plugin's rate check, so setting it here every frame wins at the next check (the user's ask 2026-12-14: make the
    -- README's "smoother HUD" tip automatic). Off: we stop setting it and the d2d script's own value is back at its next draw.
    -- The limit is shared by every d2d mod, so only the default 60 is lifted: the d2d script re-applies its slider value in
    -- every draw, so reading it here sees the player's choice live, and any other value (raised or lowered) is left alone.
    -- Only while our HUD has something to show (a quest, a rank, Devil Trigger): in the hub the lift made every d2d mod
    -- redraw every frame for nothing (render thread; a player reported hub fps loss, 2026-12-16). Not lifting = the
    -- d2d script's own rate is back at its next draw.
    local hud_busy = game.in_quest or (cur_view and (cur_view.rank or 0) > 0) or (dts and dts.on)
    if v.hud_full_rate and hud_busy then
        local det = d2d and d2d.detail
        if det and det.set_max_updaterate and det.get_max_updaterate then
            local ok, cur = pcall(det.get_max_updaterate)
            if ok and type(cur) == "number" and cur ~= HUD_FULL_RATE then d2d_rate = cur end
            if d2d_rate and math.abs(d2d_rate - D2D_DEFAULT_RATE) < 0.5 then pcall(det.set_max_updaterate, HUD_FULL_RATE) end
        end
    end
    R.d2d_rate = d2d_rate
    bars_safe(t, v.bars_on)
    party_safe(t, v.party_bars_on)
    boss_safe(t, v.boss_on, v.music_on or (v.dt_on and v.dt_drain_combat_only))   -- music: phases, and a kill ends resumes
    game.multihit = v.multihit_fair and mh_apply or nil

    local core, s = R.core, R.s
    local kind = game.reaction
    local dmg = game.take_damage()
    if dmg then took_total = took_total + 1 end
    -- Counter grace (2026-12-14): a counter that takes the hit (SA Counter Rising Slash) is a success, not a penalty.
    -- A damaging hit in the stance is held until the success action begins (forgiven) or COUNTER_GRACE_S passes (pays).
    local cgr = score.COUNTER_GRACE_S
    if dmg and (t - counter_ok_t <= cgr or score.is_counter_stance(game.action_name)) then
        if t - counter_ok_t <= cgr then dmg = false
        elseif not counter_hold.on then counter_hold.on, counter_hold.t = true, t; dmg = false
        else dmg = false end   -- a second hit while one is held: the held one decides for both
    end
    if counter_hold.on then
        if counter_ok_t >= counter_hold.t - cgr then counter_hold.on = false      -- the counter succeeded: forgiven
        elseif t - counter_hold.t >= cgr then counter_hold.on = false; dmg = true  -- no success: the hit pays now
        end
    end
    -- Blocked hits are free (2026-12-14, score.GUARD_ACTIONS): a damaging hit while guarding (chip damage) is held
    -- BLOCK_HOLD_S; a damage reaction in that time means the guard failed (pays), otherwise it was blocked (forgiven).
    local bh = score.BLOCK_HOLD_S
    if dmg and (score.is_guarding(game.action_name) or t - guard_react_t <= bh) then
        if not block_hold.on then block_hold.on, block_hold.t = true, t end
        dmg = false
    end
    if block_hold.on then
        if damage_react_t >= block_hold.t - 0.05 then block_hold.on = false; dmg = true  -- the guard failed: pays
        elseif t - block_hold.t >= bh then block_hold.on = false                         -- blocked: free
        end
    end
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
    local okd, errd = pcall(dt_frame, t, dt, true)
    if not okd then game.warn_once("dt", "Devil Trigger failed: " .. tostring(errd)); dtv.visible = false end
    -- Turbo after Devil Trigger: the combined factor (Turbo x DT, cap 1.33) while DT's effects run, Turbo alone the frame they end
    do
        local ton, tf, tcap = v.turbo and game.turbo_allowed(game.others, v.turbo_mp_off), v.turbo_factor, nil
        if dfx then ton, tf, tcap = DE.speed(dfx, ton, tf, v.dt_speed) end
        turbo.update(T, game.hunter, ton, tf, tcap)
    end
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
    local oki, erri = pcall(image_wants, v, true)
    if not oki then game.warn_once("image_wants", "image sets failed: " .. tostring(erri)) end
end
re.on_frame(function()
    local ok, err = pcall(frame)
    if not ok then
        game.warn_once("frame", "frame failed: " .. tostring(err))
        -- the views would freeze at their last values: blank ours and give Wilds its bars back (review 2026-12-13)
        if BG and BG.hidden then pcall(BG.restore) end
        if PG and PG.hidden then pcall(PG.restore) end
        for i = 1, PARTY_ROWS do if pst[i] then pst[i].view.visible = false end end
        if bst then bst.view.visible = false end
        if kst then kst.view.visible = false end
    end
    if FW and S.v.diag_fg_watch ~= false then
        if not fw_started then
            fw_started = true
            local okh, hooked = pcall(FW.init)
            FW.write(FW_UP:call(nil), "watch started (hook " .. tostring(okh and hooked) .. ")")
        end
        local okw, errw = pcall(FW.frame, FW_UP:call(nil), game.action_name)
        if not okw then game.warn_once("fgwatch", "frame generation watch failed: " .. tostring(errw)); FW = nil end
    end
end)

-- ------------------------------------------------------------------ HUD (d2d)

-- 0.2.5: without the d2d plugin nothing of ours is drawn, and nothing said so (a Nexus comment, 2026-12-28: "the UI is still
-- the old one", while Devil Trigger and the music worked). Now the log and the top of the menu do.
R.d2d_calls = 0
local D2D_STUCK_S = 5.0
local dw = { seen = -1, seen_t = 0.0, last_t = -1000.0, stuck = false, logged = false }
R.d2d_watch = dw
if not d2d then
    elog("the REFramework d2d plugin (reframework-d2d) isn't loaded: no style rank, bars or Devil Trigger gauge can be drawn")
end
re.on_frame(function()
    if not d2d or not hud then return end
    local t = game.now()
    -- a load can stop the frames for a while: that time doesn't count
    if R.d2d_calls ~= dw.seen or t - dw.last_t > 1.0 then dw.seen, dw.seen_t = R.d2d_calls, t end
    dw.last_t = t
    dw.stuck = t - dw.seen_t >= D2D_STUCK_S
    if dw.stuck and not dw.logged then
        dw.logged = true
        elog("the d2d plugin is loaded but hasn't drawn for " .. D2D_STUCK_S .. " s: nothing of the HUD shows")
    end
end)
local function hud_notice()
    if not d2d then
        return "the HUD can't be shown, because REFramework's d2d plugin isn't loaded.\n"
            .. "It is a separate download (reframework-d2d, linked on the mod's page). These two files must exist:\n"
            .. "reframework\\plugins\\reframework-d2d.dll and reframework\\autorun\\reframework-d2d.lua. Then restart the game."
    end
    if not hud then return "the HUD did not load (see the REFramework log). Install the mod's files again." end
    if dw.stuck then
        return "the HUD isn't being drawn, although the d2d plugin is loaded.\nRestart the game; if that doesn't help, install reframework-d2d again."
    end
    if IM and IM.missing_total then
        local n, first = IM.missing_total()
        if n > 0 then
            return ("%d HUD image(s) are missing (first: reframework\\images\\%s).\nCopy the mod's reframework\\images folder again, then Reset scripts."):format(n, tostring(first))
                .. ((HB and HB.broken and HB.broken()) and "\nUntil then Wilds' own health bars stay." or "")
        end
    end
    return hud.problem and hud.problem() or nil
end

if d2d and hud then
    d2d.register(function()
        -- the init callback runs at start and again after a d2d device reset: the old images belong to the old device
        -- (0.2.2: the module inits below only register their image sets; images.lua loads them in the draw callback)
        if IM then pcall(IM.reset) end
        if hud.init then
            local ok, err = pcall(hud.init)
            if not ok then elog("hud init failed: " .. tostring(err)); hud = nil end
        end
        if HB and bst then
            local ok, loaded, missing = pcall(HB.init)
            if not ok then elog("bars init failed (no bars): " .. tostring(loaded)); HB = nil
            elseif missing and missing > 0 then
                elog("bars: " .. missing .. " image(s) missing under reframework\\images\\DevilHunterWilds\\bars (loaded " .. loaded .. ")")
            end
        end
        if HDT then
            local ok, loaded, missing = pcall(HDT.init)
            if not ok then elog("Devil Trigger gauge init failed (no gauge): " .. tostring(loaded)); HDT = nil
            elseif missing and missing > 0 then
                elog("Devil Trigger gauge: " .. missing .. " image(s) missing under reframework\\images\\DevilHunterWilds\\bars\\dt (loaded " .. loaded .. ")")
            end
        end
        if KH and kst then
            local ok, loaded, missing = pcall(KH.init)
            if not ok then elog("monster bar init failed (no monster bar): " .. tostring(loaded)); KH = nil
            elseif missing and missing > 0 then
                elog("monster bar: " .. missing .. " image(s) missing under reframework\\images\\DevilHunterWilds\\bars\\boss (loaded " .. loaded .. ")")
            end
        end
    end, function()
        R.d2d_calls = R.d2d_calls + 1
        -- 0.2.2: the only place images are created (and freed): d2d's draw thread, never re.on_frame (d2d isn't thread-safe)
        if IM then
            local ok, err = pcall(IM.step, game.now())
            if not ok then game.warn_once("images", "image loading failed: " .. tostring(err)) end
        end
        -- 0.2.2: while the bar images are still loading (about a second after they are first wanted), ours neither draw
        -- nor count as drawn, so the watchdog keeps Wilds' own bars on screen instead of half-drawn ones
        local bars_ready = HB ~= nil and (HB.ready == nil or HB.ready())
        if HB and bst and bst.view.visible and S.v.bars_glass and bars_ready then   -- first: Vergil's glass is behind everything (as in DMC5)
            local ok, err = pcall(HB.draw_glass, bst.view, S.v)
            if not ok then game.warn_once("glass_draw", "glass draw failed: " .. tostring(err)) end
        end
        if HDT and dtv.visible then   -- then the DT screen effects and gauge, over the glass, under the bars
            local ok, err = pcall(HDT.draw, dtv, S.v)
            if not ok then game.warn_once("dt_draw", "Devil Trigger draw failed: " .. tostring(err)) end
        end
        if KH and kst and kst.view.visible then
            local ok, err = pcall(KH.draw, kst.view, S.v)
            if not ok then game.warn_once("boss_draw", "monster bar draw failed: " .. tostring(err)) end
        end
        if HB and bst then
            if bst.view.visible then
                if bars_ready then
                    local ok, err = pcall(HB.draw, bst.view, S.v)
                    if ok then R.bars_drawn = R.bars_drawn + 1
                    else game.warn_once("bars_draw", "bars draw failed: " .. tostring(err)) end
                end
            elseif not (HB.broken and HB.broken()) then
                R.bars_drawn = R.bars_drawn + 1      -- nothing to draw is still a working draw path
            end
        end
        if HB and pst[1] then
            local any = false
            for i = 1, PARTY_ROWS do if pst[i].view.visible then any = true end end
            if any and not bars_ready then
                -- (0.2.2) images still loading: neither drawn nor counted, Wilds' gauges stay
            elseif any then
                local ok, err = pcall(HB.draw_party, pst, pin, PARTY_ROWS, S.v)
                if ok then R.party_drawn = R.party_drawn + 1
                else game.warn_once("party_draw", "party bars draw failed: " .. tostring(err)) end
            elseif not (HB.broken and HB.broken()) then
                R.party_drawn = R.party_drawn + 1    -- nothing to draw is still a working draw path
            end
        end
        if not hud or not cur_view or not S.v.hud_show then
            pend.n = 0
            if hud and hud.theme and hud.theme.reset then pcall(hud.theme.reset) end   -- (0.2.4) shown again: no old rank's exit
            return
        end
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
    notice = hud_notice,
    bars_status = function()
        if not BM or not BG or not HB then return "Bars: not loaded (see the REFramework log)." end
        local loaded, missing = HB.counts()
        local v = bst.view
        return string.format("Bars: %s%s. Images %d loaded, %d missing. Draws %d. Hunter %s, Wilds' bars %s.",
            S.test.bars and "test" or (v.visible and "showing" or "hidden"), BG.failed and " (failed, see log)" or "",
            loaded, missing, HB.draws, binp.ok and "read" or "not read", BG.hidden and "hidden" or "shown")
    end,
    boss_status = function()
        if not KM or not KG or not KH then return "Monster bar: not loaded (see the REFramework log)." end
        local loaded, missing = KH.counts()
        local v = kst.view
        return string.format("Monster bar: %s%s. Monster: %s. Images %d loaded, %d missing. Draws %d.",
            S.test.boss and "test" or (v.visible and "showing" or "hidden"), KG.failed and " (failed, see log)" or "",
            S.test.boss and "test" or KG.status(), loaded, missing, KH.draws)
    end,
    party_status = function()
        if not BM or not PG or not HB then return "Party bars: not loaded (see the REFramework log)." end
        local shown = 0
        for i = 1, PARTY_ROWS do if pst[i].view.visible then shown = shown + 1 end end
        return string.format("Party bars: %d member(s) read, %d showing%s. Wilds' gauges %s.",
            PG.rows, shown, PG.failed and " (failed, see log)" or "", PG.hidden and "hidden" or "shown")
    end,
    boss_wilds_warning = wildshud_warning,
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
if DT and DI then
    ui.dt = {
        status = function()
            if not R.s then return "Devil Trigger: no rules core loaded." end
            return DT.status_text(dts, R.s) .. (dt_last ~= "-" and ("  Last event: " .. dt_last .. ".") or "")
        end,
        -- (0.2.5) parts switched off by an error (dt_effects, dt_aura, dt_weapons), or nil
        problem = function()
            local n = {}
            if dfx and dfx.f_regen then n[#n + 1] = "health" end
            if dfx and (dfx.f_armour or dfx.f_act) then n[#n + 1] = "armour" end
            if daura and daura.failed then n[#n + 1] = "look" end
            if dwp and next(dwp.failed) ~= nil then n[#n + 1] = "weapon effect" end
            if #n == 0 then return nil end
            return "Switched off by an error (see the REFramework log): " .. table.concat(n, ", ") .. ".\n"
                .. "Tried again at the next Devil Trigger; after three errors, untick and tick its setting."
        end,
        press = function() if R.s and S.v.dt_on then DT.press(dts, R.s) end end,
        fill = function() if R.s then R.s.mp = 100.0 end end,
        empty = function() if R.s then R.s.mp = 0.0 end end,
        pad_text = function() return DI.combo_name(S.v.dt_pad_combo) end,
        key_text = function() return DI.key_name(S.v.dt_key) end,
        capture_pad = function() dt_cap_msg = ""; DI.start_capture(dti, "pad", game.now()) end,
        capture_key = function() dt_cap_msg = ""; DI.start_capture(dti, "key", game.now()) end,
        clear_pad = function() S.v.dt_pad_combo = 0; settings.touch(S); dt_cap_msg = "Controller combo cleared." end,
        clear_key = function() S.v.dt_key = 0; settings.touch(S); dt_cap_msg = "Keyboard key cleared." end,
        capture_text = function()
            if dti.cap == "pad" then return "Waiting... hold the buttons you want together, then let go." end
            if dti.cap == "key" then return "Waiting... press the key." end
            return dt_cap_msg ~= "" and dt_cap_msg or nil
        end,
    }
end
if MP then
    -- (0.2.4) Stop and Stop now belong to the Music test (its fade out included). Without a test, Stop did nothing and Stop now
    -- cut a real fight's music for the rest of that fight, Wilds' own still muted (the user, 2026-12-24).
    local function testing() return MP.test ~= nil or after_test end
    ui.music = {
        testing = testing,
        known = music.KNOWN_COUNT,
        own = function() return MP.own end,
        own_refresh = function() if MP.scan.done then music.scan_own(MP) end end,
        list = function() return MP.lib.list end,
        problem = function()
            local why = music.problem(MP)
            if why then return why end
            if game.bgm and not game.bgm.hooked then return "Wilds' battle signal wasn't found (a game update?). See the REFramework log." end
        end,
        theme_missing = function() return music.theme_missing(MP) end,
        status = function() return music.status(MP) end,
        warn = function()
            if audio_old then
                return "Warning: DevilHunterWildsAudio.dll is older than 1.2.1, so music and announcer play at half level.\n"
                    .. "Replace it with the one from this release (with the game closed)."
            end
            -- 2026-12-16 (docs\research-music-missing-themes.md): names each missing theme and the real cause (DMC5's
            -- latest update file missing); fires when ANY of them is missing
            if music.missing_warning then return music.missing_warning(MP) end
        end,
        start =function() music.test_start(MP) end,
        stop = function() music.test_stop(MP) end,
        stop_now = function() if testing() then music.stop_all(MP, 0.3) end end,
    }
end
local function fill_live()
    if R.core and cur_view then
        local w = cur_view
        L.rank, L.fill, L.caution, L.skill, L.mp, L.conc = w.rank, w.fill, w.caution, w.skill, w.mp, w.conc
    end
    if sc then L.key, L.heavy, L.mv, L.scored = sc.last_key, sc.last_heavy, sc.last_sum, sc.scored end
    L.weapon = game.weapon_key and game.rec and game.weapon_key(game.rec.weapon) or "?"
    L.action, L.reaction, L.alive = game.action_name, game.reaction, game.alive
    L.penalty, L.taken, L.turbo_writes, L.others = penalty_text, took_total, T.writes, game.others
    L.mh_credits, L.mh_last = MH and MH.stats.credits or 0, MH and MH.stats.last or 0.0
    if sc then
        local n = sc.bonus_n
        L.bonus_evade, L.bonus_guard, L.bonus_counter, L.bonus_offset = n.evade or 0, n.guard or 0, n.counter or 0, n.offset or 0
        L.bonus_clash, L.bonus_guardpoint = n.clash or 0, n.guardpoint or 0
    end
    L.dt = (DT and dts and R.s) and DT.status_text(dts, R.s) or nil
    L.sound = ann.name .. " " .. ann.nloaded .. " files, played " .. ann.played
    L.error = ann.err ~= "" and ann.err or (T.failed and T.err or "")
    if not R.core then L.error = "no rules core loaded (see the REFramework log)" end
end

-- our own window (settings.draw_window): the window key toggles it; capturing a new key reads the first key that goes
-- down after the click (keys already held then are ignored; mouse buttons 1-6 and Escape never count)
local win = { prev = false, cap = false, cap_t = 0.0, held = {}, msg = "" }
ui.menu = {
    key_text = function() return S.v.menu_key ~= 0 and (DI and DI.key_name(S.v.menu_key) or ("key " .. S.v.menu_key)) or "none" end,
    capture = function()
        win.cap, win.cap_t, win.msg = true, game.now(), ""
        for vk = 7, 254 do win.held[vk] = game.key_down(vk) == true end
    end,
    clear = function() S.v.menu_key = 0; settings.touch(S); win.msg = "Window key cleared." end,
    capture_text = function()
        if win.cap then return "Waiting... press the key." end
        return win.msg ~= "" and win.msg or nil
    end,
}
local function window_key(t)
    if win.cap then
        if t - win.cap_t > 4.0 then win.cap = false; win.msg = "Nothing was captured; the old key is kept."; return end
        for vk = 7, 254 do
            local d = game.key_down(vk) == true
            if d and not win.held[vk] and vk ~= 0x1B then
                win.cap = false; S.v.menu_key = vk; settings.touch(S)
                win.msg = "Window key set: " .. ui.menu.key_text()
                win.prev = true               -- the press that set it doesn't also open the window
                return
            end
            win.held[vk] = d
        end
        return
    end
    local k = S.v.menu_key
    if k == 0 or (dti and dti.cap) then win.prev = false; return end
    local d = game.key_down(k) == true
    if d and not win.prev then S.win_open = not S.win_open end
    win.prev = d
end

-- The engine mouse runs in relative mode while you play (AbsoluteMode false: the cursor is pulled back to the screen
-- centre every frame for the camera; read 2026-12-15). While our window is open it is switched to absolute mode, so
-- the cursor moves freely; the game's own value comes back when the window closes (or the scripts reset).
local mouse = { saved = nil, obj = nil, td = nil, failed = false }
local function mouse_free(on)
    if mouse.failed then return end
    if not mouse.td then
        mouse.td = sdk.find_type_definition("via.hid.Mouse")
        mouse.obj = sdk.get_native_singleton("via.hid.Mouse")
        if not (mouse.td and mouse.obj) then mouse.failed = true; return end
    end
    if on then
        if mouse.saved == nil then mouse.saved = sdk.call_native_func(mouse.obj, mouse.td, "get_AbsoluteMode") == true end
        sdk.call_native_func(mouse.obj, mouse.td, "set_AbsoluteMode(System.Boolean)", true)
    elseif mouse.saved ~= nil then
        sdk.call_native_func(mouse.obj, mouse.td, "set_AbsoluteMode(System.Boolean)", mouse.saved)
        mouse.saved = nil
    end
end
local function mouse_free_safe(on)
    local ok, err = pcall(mouse_free, on)
    if not ok then mouse.failed = true; game.warn_once("mouse", "freeing the mouse failed: " .. tostring(err)) end
end
-- The game re-applies its cursor state every frame (probe 2026-12-15: set_ShowCursor(false) and set_ClipCursorToScreen
-- once per frame, from app.GUI000006.updateMouseVisible, which runs once per frame). While our window is open that
-- update is skipped and the cursor is set up as in the game's own menus: absolute mode, shown, not clipped. (The engine
-- setters themselves can't be hooked: they share one native stub with many other setters.)
do
    local td = sdk.find_type_definition("app.GUI000006")
    local m = td and td:get_method("updateMouseVisible")
    if m then
        local ok, err = pcall(sdk.hook, m, function()
            if not S.win_open or mouse.failed then return end
            local ok2 = pcall(function()
                mouse_free(true)
                sdk.call_native_func(mouse.obj, mouse.td, "set_ShowCursor(System.Boolean)", true)
                sdk.call_native_func(mouse.obj, mouse.td, "set_ClipCursorToScreen(System.Boolean)", false)
            end)
            if ok2 then return sdk.PreHookResult.SKIP_ORIGINAL end
        end, nil)
        if not ok then elog("cursor hook failed: " .. tostring(err)) end
    else
        elog("app.GUI000006.updateMouseVisible not found: our window's cursor stays at the centre")
    end
end

re.on_draw_ui(function()
    fill_live()
    local ok, err = pcall(settings.draw_menu, S, ui)
    if not ok then game.warn_once("menu", "menu failed: " .. tostring(err)) end
end)

re.on_frame(function()
    local ok, err = pcall(window_key, game.now())
    if not ok then game.warn_once("winkey", "window key failed: " .. tostring(err)) end
    -- every frame while open (the game may set it back), once when closed
    if S.win_open then mouse_free_safe(true) elseif mouse.saved ~= nil then mouse_free_safe(false) end
    -- while our window is open the game gets no mouse: no camera movement, no clicks, no wheel (game.lua key block)
    if game.key_block then game.key_block.mouse = S.win_open and true or false end
    if S.win_open then
        fill_live()
        local ok2, err2 = pcall(settings.draw_window, S, ui)
        if not ok2 then game.warn_once("window", "window failed: " .. tostring(err2)) end
        -- no drawn cursor: the updateMouseVisible hook makes the game show the system cursor (settings.draw_cursor, an
        -- arrow on the foreground draw list, sat under it as a white halo; the user, 2026-12-15). Kept for a fallback.
    end
end)

re.on_script_reset(function()
    if S.dirty then pcall(settings.save, S) end   -- (0.2.4) a change made in the last second was lost
    if mouse.saved ~= nil then mouse_free_safe(false) end   -- the camera's mouse mode back
    if KG then pcall(KG.reset) end
    -- 2026-12-16 (0.2.1): the button blocks off with the script (a stale combo / key stayed blocked until the next frame set it)
    if game.pad_block then game.pad_block.combo = 0 end
    if game.key_block then game.key_block.vk = 0 end
    if BG then pcall(BG.restore) end            -- give Wilds its health and stamina bars back
    if PG then pcall(PG.restore) end            -- and its party gauges
    if MP then pcall(music.shutdown, MP) end   -- stops and unloads every music stream
    pcall(game.battle_music_silence, false)    -- mid-fight: give Wilds its battle music back
    -- put the hunter's speed back when the scripts reload with Turbo running
    if dfx then pcall(DE.update, dfx, game.hunter, false, false, 0, 0, false, DE.ARMOUR_ROUTE) end   -- armour flag back
    if daura then pcall(DA.shutdown, daura) end   -- the aura's object freed
    if dwp then pcall(DW.stop, dwp) end           -- the weapon effects' gate shut
    if T.active and game.hunter then pcall(turbo.update, T, game.hunter, false, 1.0) end
    if cap.started and type(dhw_audio) == "table" and dhw_audio.capture_stop then pcall(dhw_audio.capture_stop); cap.started = false end
end)

_G.DevilHunterWilds = R
