-- Tests of Devil Trigger level 1 (builder B, docs\spec-b5-1-level1.md): devil_trigger.lua (state), dt_input.lua (button),
-- meters / score gain, dt_sound.lua, hud_dt.lua against a fake d2d that counts image draws.
-- Run from .claude\dhw:  lua54 tests\dt_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end end
local function near(a, b, what, eps)
    if math.abs(a - b) > (eps or 1e-6) then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function eq(a, b, what)
    if a ~= b then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end

local DT = require("DevilHunterWilds.devil_trigger")
local DI = require("DevilHunterWilds.dt_input")
local meters = require("DevilHunterWilds.meters")
local score = require("DevilHunterWilds.score")
local core = require("DevilHunterWilds.dmc5rank")
local mhgu = require("DevilHunterWilds.style")
local tune = require("DevilHunterWilds.tune")
local DS = require("DevilHunterWilds.dt_sound")

-- a state with an event log
local function new_dt()
    local d = DT.new()
    d.log = {}
    d.sink = function(kind, cause) d.log[#d.log + 1] = cause and (kind .. ":" .. cause) or kind end
    return d
end
local function run(d, s, seconds, step)
    local n = math.floor(seconds / step + 0.5)
    for _ = 1, n do DT.tick(d, s, step) end
end
local function last(d) return d.log[#d.log] end

-- ---------------------------------------------------------------- state
case("constants: 3 bars to trigger, 1.5 paid, 5 per second, 1 s cooldown", function()
    eq(DT.NEED, 30); eq(DT.COST, 15); eq(DT.DRAIN, 5); eq(DT.COOLDOWN, 1.0); eq(DT.READY_AT, 30)
end)

case("press: below NEED -> dt_empty and nothing spent; at exactly NEED -> on, gauge NEED - COST", function()
    local d, s = new_dt(), { mp = 29.9 }
    eq(DT.press(d, s), "dt_empty", "below"); eq(last(d), "dt_empty", "event"); eq(s.mp, 29.9, "nothing spent"); check(not d.on, "still off")
    s.mp = 30.0
    eq(DT.press(d, s), "dt_on", "at NEED"); check(d.on, "on"); eq(s.mp, 15.0, "paid"); eq(last(d), "dt_on", "event")
end)

case("press while on -> off with cause press; the cooldown blocks a press for COOLDOWN, then allows it", function()
    local d, s = new_dt(), { mp = 100 }
    DT.press(d, s)
    eq(DT.press(d, s), "dt_off"); check(not d.on, "off"); eq(last(d), "dt_off:press", "cause")
    eq(DT.press(d, s), "dt_empty", "cooldown blocks"); eq(s.mp, 85, "nothing spent in cooldown")
    run(d, s, 0.95, 0.05); eq(DT.press(d, s), "dt_empty", "still cooling (0.95 s)")
    run(d, s, 0.1, 0.05); eq(DT.press(d, s), "dt_on", "allowed after 1 s")
end)

case("drain: 5 per second at dt 1/60, 1/30 and 0.1; reaching 0 ends with 'empty'; never below 0", function()
    for _, step in ipairs({ 1 / 60, 1 / 30, 0.1 }) do
        local d, s = new_dt(), { mp = 100 }
        DT.press(d, s)                              -- 85
        local before = s.mp
        run(d, s, 1.0, step)
        near(before - s.mp, 5.0, "drain per second at step " .. step)
    end
    local d, s = new_dt(), { mp = 30 }
    DT.press(d, s)                                  -- 15 = 3 s
    run(d, s, 2.9, 0.1); check(d.on, "still on at 2.9 s")
    run(d, s, 0.2, 0.1)
    check(not d.on, "ended"); eq(last(d), "dt_off:empty", "cause empty"); eq(s.mp, 0.0, "exactly 0")
    run(d, s, 1, 0.1); check(s.mp >= 0, "never below 0")
    local d2, s2 = new_dt(), { mp = 30 }
    DT.press(d2, s2); s2.mp = 0.01; DT.tick(d2, s2, 0.5)
    eq(s2.mp, 0.0, "a big step clamps at 0"); eq(last(d2), "dt_off:empty", "empty")
end)

case("every end cause sets the cooldown and emits one dt_off", function()
    for _, cause in ipairs({ "cart", "quest", "hunter", "disabled" }) do
        local d, s = new_dt(), { mp = 100 }
        DT.press(d, s)
        DT.stop(d, cause)
        check(not d.on, cause .. ": off"); eq(d.cool, DT.COOLDOWN, cause .. ": cooldown")
        eq(last(d), "dt_off:" .. cause, cause .. ": event")
        local n = #d.log
        DT.stop(d, cause); eq(#d.log, n, cause .. ": a second stop does nothing")
        eq(DT.press(d, s), "dt_empty", cause .. ": cooldown blocks")
    end
    local d, s = new_dt(), { mp = 30 }
    DT.press(d, s); run(d, s, 3.5, 0.1)
    eq(d.cool > 0 and d.cool <= 1.0, true, "empty: cooldown set")
    local offs = 0
    for _, e in ipairs(d.log) do if e:find("^dt_off") then offs = offs + 1 end end
    eq(offs, 1, "one dt_off")
end)

case("dt_ready: once on the way up through READY_AT, again only after falling below and rising again", function()
    local d, s = new_dt(), { mp = 0 }
    local function readies() local n = 0 for _, e in ipairs(d.log) do if e == "dt_ready" then n = n + 1 end end return n end
    for _ = 1, 40 do s.mp = s.mp + 1; DT.tick(d, s, 1 / 60) end   -- 0 -> 40
    eq(readies(), 1, "once")
    for _ = 1, 20 do s.mp = s.mp + 1; DT.tick(d, s, 1 / 60) end
    eq(readies(), 1, "not again while above")
    s.mp = 25; DT.tick(d, s, 1 / 60)
    s.mp = 31; DT.tick(d, s, 1 / 60)
    eq(readies(), 2, "again after falling below and rising")
    -- spending down below 30 while on, then rising again while on: no event (only while off)
    DT.press(d, s)
    s.mp = 10; DT.tick(d, s, 1 / 60); s.mp = 50; DT.tick(d, s, 1 / 60)
    eq(readies(), 2, "none while on")
end)

case("status text", function()
    local d, s = new_dt(), { mp = 63 }
    eq(DT.status_text(d, s), "Gauge 63 / 100 (6.3 bars). Devil Trigger: off (ready).")
    s.mp = 20; check(DT.status_text(d, s):find("off%."), "off, not ready")
    s.mp = 63; DT.press(d, s); check(DT.status_text(d, s):find("on, 9.6 s left"), DT.status_text(d, s))
    DT.press(d, s); check(DT.status_text(d, s):find("cooldown"), "cooldown")
end)

-- ---------------------------------------------------------------- gain
case("meters: mp_gain scales MP only; add_mp_flat ignores it; the cap at 100 holds", function()
    local s = { conc = 0, mp = 0, skill = 0, overflows = 0, mp_gain = 2.0 }
    meters.add(s, 1.0, 1.0, 0.5)
    near(s.mp, 2.0, "MP x2"); near(s.skill, 1.0, "skill x1"); near(s.conc, 0.5, "concentration x1")
    meters.add_mp_flat(s, 10)
    near(s.mp, 12.0, "flat bonus unscaled"); near(s.skill, 1.0, "flat: skill untouched")
    meters.add_mp_flat(s, 500); eq(s.mp, 100.0, "flat capped")
    s.mp = 99; meters.add(s, 5, 0, 0); eq(s.mp, 100.0, "scaled add capped")
    local n = { conc = 0, mp = 0, skill = 0, overflows = 0 }
    meters.add(n, 3, 0, 0); eq(n.mp, 3.0, "no mp_gain: x1")
end)

case("score: a weapon change sets mp_gain from DT_GAIN (LS 1.2, others 2.0), through hits and actions", function()
    eq(score.DT_GAIN.LS, 1.2); eq(score.DT_GAIN_DEFAULT, 2.0)
    local keys = { [0] = "GS", [3] = "LS", [11] = "Bow" }
    local s = core.new(tune.copy(tune.dmc5_defaults))
    local sc = score.new({ core = core, s = s, weapon_key = function(n) return keys[n] or "?" end })
    score.action_changed(sc, 300001, "Wp03Action.cSlash1", 1.0)
    eq(s.mp_gain, 1.2, "LS action")
    score.action_changed(sc, 0100001, "Wp00Action.cSlash1", 2.0)
    eq(s.mp_gain, 2.0, "GS action")
    local rec = { weapon = 3, action = 300002, action_name = "Wp03Action.cSlash2", attack = 1, resource = 0, mv = 30, parry = 0,
        shell = false, damage = 10, large = true, t = 3.0 }
    score.hit(sc, rec, 3.0)
    eq(s.mp_gain, 1.2, "LS hit")
    rec.weapon, rec.action, rec.action_name, rec.attack = 11, 1100003, "Wp11Action.cShot", 2
    score.action_changed(sc, 1100003, "Wp11Action.cShot", 4.0)
    eq(s.mp_gain, 2.0, "Bow")
    -- the first hit of a move gives MP +1 light: scaled
    local s2 = core.new(tune.copy(tune.dmc5_defaults))
    local sc2 = score.new({ core = core, s = s2, weapon_key = function(n) return keys[n] or "?" end })
    score.action_changed(sc2, 100001, "Wp00Action.cSlash1", 1.0)
    local r2 = { weapon = 0, action = 100001, action_name = "Wp00Action.cSlash1", attack = 5, resource = 0, mv = 20, parry = 0,
        shell = false, damage = 10, large = true, t = 1.1 }
    score.hit(sc2, r2, 1.1)
    near(s2.mp, 1.0 * 2.0, "light first hit +1 MP x2")
    check(s2.skill > 0 and s2.skill < s2.mp, "skill not scaled")
end)

case("score: a paid bonus adds its BONUS_MP flat (both cores); a blocked one adds nothing", function()
    for _, c in ipairs({ core, mhgu }) do
        local s = c.new(tune.copy(c == core and tune.dmc5_defaults or tune.defaults))
        local sc = score.new({ core = c, s = s, weapon_key = function() return "LS" end })
        s.mp_gain = 2.0
        local want = { evade = 10, guard = 10, counter = 10, offset = 10, clash = 10, guardpoint = 5 }
        local t = 0.0
        for kind, mp in pairs(want) do
            t = t + 5.0
            local before = s.mp
            check(score.bonus_event(sc, kind, t), kind .. " pays")
            near(s.mp - before, mp, kind .. " flat MP")
            eq(score.BONUS_MP[kind], mp, kind .. " table")
            local m1 = s.mp
            check(not score.bonus_event(sc, kind, t + 0.2), kind .. " inside the gap: nothing")
            eq(s.mp, m1, kind .. " no MP in the gap")
        end
    end
end)

-- ---------------------------------------------------------------- input
case("input: a combo presses on the rising edge of ALL bits; partly held never; held keeps quiet; menu open blocks", function()
    local inp = DI.new()
    local kd = function() return false end
    local combo = 0x30
    local function poll(bits, blocked) return DI.poll(inp, 0.0, combo, 0, bits, kd, blocked) end
    check(not poll(0), "nothing"); check(not poll(0x10), "one bit of two"); check(not poll(0x20), "the other bit alone")
    check(poll(0x30), "both: press"); check(not poll(0x30), "held: no repeat"); check(not poll(0x30), "still held")
    check(not poll(0x10), "partly released"); check(poll(0x30), "pressed again after a partial release")
    check(not poll(0x1030), "extra bits while held: no press"); poll(0)
    check(poll(0x1030), "extra bits are fine on the edge")
    poll(0)
    check(not poll(0x30, true), "menu open: no press")
    check(not poll(0x30, false), "still held after the menu closed: no late press")
    poll(0); check(not poll(nil), "no pad: nothing")
    eq(DI.poll(inp, 0.0, 0, 0, 0xFFFF, kd, false), false, "no combo bound: nothing")
    -- a key
    local down = false
    local kd2 = function(vk) return down and vk == 0x41 end
    check(not DI.poll(inp, 0.0, 0, 0x41, nil, kd2, false), "key up")
    down = true
    check(DI.poll(inp, 0.0, 0, 0x41, nil, kd2, false), "key down: press"); check(not DI.poll(inp, 0.0, 0, 0x41, nil, kd2, false), "held")
    down = false; DI.poll(inp, 0.0, 0, 0x41, nil, kd2, false); down = true
    check(not DI.poll(inp, 0.0, 0, 0x41, nil, kd2, true), "menu open: no key press")
end)

case("input: pad capture records the OR of the held bits and ends 0.3 s after release; key capture takes the first VK", function()
    local inp = DI.new()
    local kd = function() return false end
    DI.start_capture(inp, "pad", 10.0)
    eq(DI.poll(inp, 10.0, 0, 0, 0x10, kd, true), false, "no press while capturing")
    DI.poll(inp, 10.1, 0, 0, 0x30, kd, true); DI.poll(inp, 10.2, 0, 0, 0x20, kd, true)
    eq(inp.cap, "pad", "still waiting"); DI.poll(inp, 10.3, 0, 0, 0, kd, true); DI.poll(inp, 10.5, 0, 0, 0, kd, true)
    eq(inp.cap, "pad", "0.2 s after release: still waiting"); DI.poll(inp, 10.7, 0, 0, 0, kd, true)
    eq(inp.cap, nil, "ended"); eq(inp.cap_result, "pad"); eq(inp.cap_value, 0x30, "the OR of the bits")
    -- nothing within 4 s
    DI.start_capture(inp, "pad", 20.0); DI.poll(inp, 23.9, 0, 0, 0, kd, false); eq(inp.cap, "pad", "3.9 s")
    DI.poll(inp, 24.1, 0, 0, 0, kd, false); eq(inp.cap_result, "none", "timed out")
    -- keys: the mouse (1-6) and Insert are ignored
    local down = {}
    local kd2 = function(vk) return down[vk] == true end
    DI.start_capture(inp, "key", 30.0)
    down[1], down[2], down[0x2D] = true, true, true
    DI.poll(inp, 30.1, 0, 0, nil, kd2, true); eq(inp.cap, "key", "mouse and Insert ignored")
    down[0x46] = true; DI.poll(inp, 30.2, 0, 0, nil, kd2, true)
    eq(inp.cap_result, "key"); eq(inp.cap_value, 0x46, "F key")
    eq(DI.key_name(0x46), "F", "letter name"); eq(DI.key_name(0x70), "F1", "F1"); eq(DI.key_name(0), "none"); eq(DI.combo_name(0x30), "Y + A"); eq(DI.combo_name(0x102), "LB + D-pad down"); eq(DI.combo_name(0x840), "RB + X"); eq(DI.combo_name(0x10000000), "0x10000000", "unknown bits as hex"); eq(DI.combo_name(0), "none")
    -- a held capture button doesn't fire the new binding at once
    local inp2 = DI.new()
    DI.start_capture(inp2, "key", 0.0); down[0x46] = true; DI.poll(inp2, 0.1, 0, 0, nil, kd2, false)
    check(not DI.poll(inp2, 0.2, 0, 0x46, nil, kd2, false), "still held after the capture: no press")
end)

-- ---------------------------------------------------------------- sounds
case("dt_sound: cues by set, 'off' skipped for quest / hunter, one at a time, volume, set 'off' plays nothing", function()
    local played, stopped, loaded, vols = {}, {}, {}, {}
    local api = { load = function(n, p) loaded[n] = p; return true end, play = function(n) played[#played + 1] = n; return true end,
        vol = function(n, v) vols[n] = v end, del = function() end, stop = function(n) stopped[#stopped + 1] = n end, native = true }
    local d = DS.new(api)
    d.data = { vergil = { on = "vergil/on.flac", off = "vergil/off.flac", ready = "vergil/ready.flac" }, dante = { on = "dante/on.flac" } }
    DS.configure(d, "vergil", 80)
    eq(#played, 0, "nothing loaded or played before the first event")
    check(DS.on_event(d, "dt_on"), "on plays"); eq(played[1], "dhw/dt/vergil/on.flac")
    eq(loaded["dhw/dt/vergil/on.flac"], "reframework/data/DevilHunterWilds/sound/dt/vergil/on.flac", "path")
    near(vols["dhw/dt/vergil/on.flac"], 0.8, "volume 80 %")
    check(DS.on_event(d, "dt_off", "press"), "off plays after a press"); eq(stopped[1], "dhw/dt/vergil/on.flac", "the previous one stopped")
    check(not DS.on_event(d, "dt_off", "quest"), "no off for a quest"); check(not DS.on_event(d, "dt_off", "hunter"), "no off for a hunter change")
    check(DS.on_event(d, "dt_off", "cart"), "off for a cart")
    check(not DS.on_event(d, "dt_ready"), "no ready cue (DMC5 has none)"); check(not DS.on_event(d, "dt_empty"), "no empty cue")
    DS.configure(d, "dante", 50)
    check(DS.on_event(d, "dt_on"), "dante on"); eq(played[#played], "dhw/dt/dante/on.flac")
    check(not DS.on_event(d, "dt_off", "press"), "dante has no off file")
    local n = #played
    DS.configure(d, "off", 50); check(not DS.on_event(d, "dt_on"), "off"); eq(#played, n, "nothing played")
    -- no manifest: the default names are tried; a loader that fails keeps the message
    local bad = DS.new({ load = function() return false, "cannot load" end, play = function() return true end, native = true })
    DS.configure(bad, "vergil", 80)
    check(not DS.on_event(bad, "dt_on"), "nothing loads"); check(bad.err:find("cannot load", 1, true), "plugin message kept: " .. bad.err)
    local n2 = 0
    bad.load = function() n2 = n2 + 1; return false end
    DS.on_event(bad, "dt_on"); eq(n2, 0, "no retry every event")
end)

-- ---------------------------------------------------------------- drawing against a fake d2d
local SW, SH = 2560, 1440
local N, paths, alphas, widths = 0, {}, {}, {}
local missing_pat = nil
d2d = {
    Image = { new = function(path)
        if missing_pat and path:find(missing_pat) then return nil end
        return { path = path }
    end },
    surface_size = function() return SW, SH end,
    image = function(im, x, y, w, h, a)
        if a ~= nil and (a > 1 or a < 0) then error("alpha out of range: " .. tostring(a)) end
        if x ~= x or y ~= y or w ~= w or h ~= h or w <= 0 or h <= 0 then error("bad rect for " .. im.path) end
        N = N + 1
        paths[N], alphas[N], widths[N] = im.path, a and math.sqrt(a) or 1.0, w   -- glassbar squares the alpha for d2d
    end,
}
local HD = require("DevilHunterWilds.hud_dt")
-- 0.2.2: images load through images.lua. No index here (every path loads as itself); init() = a fresh registration with
-- every DT set loaded now, as once the gauge has reached 2 bars.
local IM = require("DevilHunterWilds.images")
IM.set_index(nil)
-- (0.2.2 step 4) no crop table either: these cases check the layout against each image's full canvas; that a cropped
-- image draws exactly where its canvas did is tests\crop_test.lua's job
IM.set_crop(nil)
local function init() IM.reset(); HD.init(); IM.preload(); return HD.counts() end
local cfg = { dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 0.7 }
local function new_view(t)
    return { visible = true, now = t or 100.0, gauge = 0.0, on = false, need = 30.0,
        t_on = -1000.0, t_off = -1000.0, t_ready = -1000.0, t_empty = -1000.0 }
end
local function draw(view, c)
    N = 0
    for i = #paths, 1, -1 do paths[i], alphas[i] = nil, nil end
    HD.draw(view, c or cfg)
    return N
end
local function count(pat) local n = 0 for i = 1, N do if paths[i]:find(pat) then n = n + 1 end end return n end

case("hud_dt: init loads every piece once (980), a missing one is counted and skipped", function()
    local loaded, missing = init()
    eq(missing, 0, "missing")
    eq(loaded, 1 + 1 + 31 + 95 + 8 + 8 * 113 + 44 + 10 * 32 + 32, "frame + back plate + 31 fills + 95 loop + 8 outlines + 8 x 113 glints + 44 ready + 10 x 32 lightning + 32 specks")
    missing_pat = "dt_fill"
    local l2, m2 = init()
    eq(m2, 31 + 95, "all fills missing"); eq(l2, loaded - 126, "the rest loaded")
    eq(draw(new_view()) > 0, true, "still draws what exists")
    missing_pat = "."
    local l3, m3 = init()
    eq(l3, 0, "none"); eq(m3, loaded, "all missing")
    eq(draw(new_view()), 0, "nothing drawn, no error")
    missing_pat = nil
    init()
end)

local function loop_name(t) return ("DevilHunterWilds/bars/dt/dt_fill_s32_%02d.png"):format(math.floor(t * 20) % 95) end
local function glint(t) return math.floor(t * 113 / 1.88) % 113 end

case("hud_dt: DT off: frames, part cells, the complete-cell loop, the outline with its glint", function()
    local v = new_view()
    eq(draw(v), 1 + 10, "gauge 0: back plate + 10 frames"); eq(count("dt_frame"), 10, "frames"); eq(count("dt_back"), 1, "one back plate"); eq(paths[1], "DevilHunterWilds/bars/dt/dt_back.png", "the plate first, under everything"); eq(count("dt_possible"), 0, "no outline")
    v.gauge = 25.0                                   -- cells 0, 1 complete, cell 2 half
    eq(draw(v), 1 + 10 + 4, "gauge 25: cell 0 on a whole loop frame, cell 1 half a frame later (two blended)"); eq(count("dt_possible"), 0, "no outline below 3 bars")
    eq(paths[3], loop_name(100.0), "a complete cell is the loop, frame by time (20 fps)")
    eq(paths[8], "DevilHunterWilds/bars/dt/dt_fill_s16.png", "half = step 16 (blue)")
    eq(paths[5], loop_name(100.0 + 9.5 / 20), "cell 1 runs the loop 9.5 frames ahead (each cell its own phase)")
    v.now = 100.33; draw(v); eq(paths[3], loop_name(100.33), "the loop moves")
    v.now = 100.0; v.gauge = 30.0
    eq(draw(v), 1 + 10 + 4 + 2, "gauge 30: + outline base + one glint frame")
    eq(paths[N - 1], "DevilHunterWilds/bars/dt/dt_possible_03.png", "the base")
    eq(paths[N], ("DevilHunterWilds/bars/dt/dt_possible_03_%03d.png"):format(math.floor(100.0 * 113 / 1.88 + 0.5) % 113), "its glint, nearest of 113 frames over 1.88 s")
    eq(alphas[N], 1.0, "full opacity, no crossfade (two layers dimmed the rim between frames)")
    v.now = 100.0 + 1.88; draw(v); eq(paths[N], ("DevilHunterWilds/bars/dt/dt_possible_03_%03d.png"):format(math.floor(100.0 * 113 / 1.88 + 0.5) % 113), "loops every 1.88 s")
    v.now = 100.0
    v.gauge = 64.0; draw(v); eq(paths[N - 1], "DevilHunterWilds/bars/dt/dt_possible_06.png", "outline round the 6 complete cells")
    v.gauge = 100.0
    eq(draw(v), 1 + 10 + 15 + 2, "gauge 100"); eq(count("dt_fill_s32_"), 15, "all complete (the five odd cells mid-blend)")
    local seen = {}
    for i = 1, N do if paths[i]:find("dt_fill_s32_") then seen[paths[i]] = true end end
    local n = 0; for _ in pairs(seen) do n = n + 1 end
    check(n >= 10, "the ten cells show different loop frames, not one frame in unison (" .. n .. ")"); eq(count("dt_possible_10"), 2, "full outline")
    -- the glint delta sits inside the base, at its offset
    local real = d2d.image
    local r = {}
    d2d.image = function(im, x, y, w, h, a) r[#r + 1] = { im.path, x, y, w, h } return real(im, x, y, w, h, a) end
    v.gauge = 30.0; draw(v)
    d2d.image = real
    local b, d = r[#r - 1], r[#r]
    local D = require("DevilHunterWilds.dt_possible_deltas")[3][math.floor(100.0 * 113 / 1.88 + 0.5) % 113 + 1]
    local k = b[4] / 168
    near(d[2] - b[2], D[1] * k, "delta x offset", 1e-6); near(d[3] - b[3], D[2] * k, "delta y offset", 1e-6)
    near(d[4], D[3] * k, "delta width", 1e-6); near(b[5], 70 * k, "base height 70 px", 1e-6)
end)

case("hud_dt: DT on: the draining cell stays complete, lightning follows the gauge, specks at activation", function()
    local v = new_view(); v.on = true; v.gauge = 64.0
    eq(draw(v), 1 + 10 + 7 + 3 + 1, "6.4 bars: frames + 7 lit cells (cells 1, 3, 5 mid-blend: +3) + lightning")
    eq(count("dt_fill_s32_"), 10, "all 7 drawn complete (the draining one too, as DMC5)"); eq(count("dt_fill_s%d%d%.png"), 0, "no part step in DT")
    eq(count("dt_possible"), 0, "no outline while on"); eq(count("dt_break"), 0, "no specks long after the trigger")
    eq(paths[N], ("DevilHunterWilds/bars/dt/dt_lightning_07_%02d.png"):format(math.floor(100.0 * 60) % 32), "6.4 bars: the 7-bar strip, 60 fps")
    local u = 0.7 * SH / 1080
    near(widths[N], (236 + 0.4 * (270 - 236)) * 0.90101 * u, "squeezed to 6.4 bars' length", 1e-9)
    local w64 = widths[N]
    v.gauge = 63.0; draw(v); check(widths[N] < w64 and widths[N] > (236 + 0.29 * 34) * 0.90101 * u, "the tip pulls back smoothly")
    v.gauge = 60.0; draw(v); eq(paths[N]:match("dt_lightning_06_"), "dt_lightning_06_", "a whole 6 bars: the 6-bar strip")
    near(widths[N], 236 * 0.90101 * u, "6 bars' length", 1e-9); eq(count("dt_fill_s32_"), 9, "exactly 6 lit (+3 blends)")
    v.gauge = 60.1; draw(v); eq(count("dt_fill_s32_"), 10, "a sliver left: the 7th still lit")
    v.gauge = 4.0; draw(v); eq(count("dt_lightning"), 1, "0.4 bars: a short strip")
    near(widths[N], (28 + 0.4 * 35) * 0.90101 * u, "0.4 of the way from the stub (28 px) to the 1-bar strip", 1e-9)
    v.gauge = 0.0; draw(v); eq(count("dt_lightning"), 0, "no strip when the gauge is empty"); eq(count("dt_fill"), 0, "no lit cell")
    -- activation: the strip grows in over 3 frames; specks for 32 frames at 60 fps
    v.gauge = 64.0; v.t_on = 100.0 - 0.5 / 60; draw(v)
    near(widths[N - 1], w64 * 0.45, "frame 0: 45 %", 1e-9); eq(paths[N], "DevilHunterWilds/bars/dt/dt_break_00.png", "specks from frame 0")
    v.t_on = 100.0 - 1.5 / 60; draw(v); near(widths[N - 1], w64 * 0.85, "frame 1: 85 %", 1e-9)
    v.t_on = 100.0 - 2.5 / 60; draw(v); near(widths[N - 1], w64, "frame 2: full", 1e-9)
    v.t_on = 100.0 - 7.5 / 60; draw(v); eq(paths[N], "DevilHunterWilds/bars/dt/dt_break_07.png", "frame 7"); near(alphas[N], 0.35, "faint, as in DMC5", 1e-9)
    eq(count("dt_ready") + count("dt_burst"), 0, "no smoke at activation (DMC5 plays it at 3 bars)")
    v.t_on = 100.0 - 32.5 / 60; draw(v); eq(count("dt_break"), 0, "over after 32 frames")
end)

-- 0.2.2 step 3 (2026-12-16): the outline and the lightning load per bar count; the main script wants the count
-- possible_n / lightning_n name, so they must name exactly what gauge_draw draws
case("hud_dt (0.2.2 step 3): possible_n / lightning_n name the drawn variant; one set per bar count; an unloaded one is skipped", function()
    init()
    local function drawn(pat) for i = 1, N do local m = paths[i]:match(pat) if m then return tonumber(m) end end return nil end
    for k = 0, 200 do
        local g = k / 2 + (k % 3) * 0.01               -- 0 .. 100, whole and part bars
        local v = new_view(); v.gauge = g
        draw(v)
        local n = drawn("dt_possible_(%d%d)%.png$")
        local pn = HD.possible_n(g)
        if pn >= 3 then eq(n, pn, "off, gauge " .. g .. ": the outline drawn") else eq(n, nil, "off, gauge " .. g .. ": no outline") end
        v.on = true; draw(v)
        eq(drawn("dt_lightning_(%d%d)_") or 0, HD.lightning_n(g), "on, gauge " .. g .. ": the strip drawn")
    end
    eq(HD.lightning_n(1.0), 1, "0.1 bars: the 1-bar strip"); eq(HD.lightning_n(0.2), 0, "0.02 bars: none")
    eq(HD.lightning_n(150), 10, "capped at 10"); eq(HD.possible_n(150), 10, "capped at 10")
    eq(#HD.SETS, 2 + 8 + 10, "dt_gauge, dt_ready_break, 8 outlines, 10 strips")
    -- only the gauge and outline 5 loaded: outline 5 draws, outline 6 is skipped (no error); the strips likewise
    for _, name in ipairs(HD.SETS) do IM.want(name, false) end
    IM.reset(); HD.init(); IM.preload("dt_gauge", "dt_possible_n05")
    local l = IM.counts("dt_possible_n05")
    eq(l, 1 + 113, "outline 5's set: its base and its 113 glints")
    local v = new_view(); v.gauge = 55.0
    draw(v); eq(count("dt_possible_05"), 2, "5 bars: outline 5 with its glint")
    v.gauge = 64.0
    eq(draw(v), 1 + 10 + 6 + 3 + 1, "6.4 bars, outline 6 not loaded: the cells only (6 complete, 3 mid-blend, a part cell)")
    eq(count("dt_possible"), 0, "no outline")
    v.on = true; draw(v); eq(count("dt_lightning"), 0, "strip 7 not loaded: none")
    IM.preload("dt_lightning_n07")
    draw(v); eq(count("dt_lightning_07_"), 1, "loaded: drawn")
    init()
end)

case("hud_dt: ready at 3 bars: the outline shrinks in, then DMC5's flash and smoke under the cells", function()
    local real = d2d.image
    local r = {}
    d2d.image = function(im, x, y, w, h, a) r[#r + 1] = { im.path, x, y, w, h } return real(im, x, y, w, h, a) end
    local function at(frames)
        for i = #r, 1, -1 do r[i] = nil end
        local v = new_view(100.0); v.gauge = 31.0; v.t_ready = 100.0 - (frames + 0.5) / 60
        draw(v)
    end
    at(-1000); local base = r[#r - 1]                  -- the plain outline
    eq(base[1], "DevilHunterWilds/bars/dt/dt_possible_03.png", "plain outline")
    at(0)
    eq(r[#r - 1][1], "DevilHunterWilds/bars/dt/dt_possible_03.png", "frame 0: the 3-cell outline")
    near(r[#r - 1][4], base[4] * 1.8, "at 1.8x", 1e-6)
    near(r[#r - 1][2] + r[#r - 1][4] / 2, base[2] + base[4] / 2, "about its centre", 1e-6)
    eq(count("dt_ready"), 0, "no burst yet")
    at(3); eq(count("dt_possible_03.png"), 2, "frame 3: this step and the previous as a trail")
    near(r[#r - 1][4], base[4] * 1.3, "1.3x", 1e-6); near(r[#r - 3][4], base[4] * 1.5, "trail at 1.5x", 1e-6)
    at(9); eq(r[1][1], "DevilHunterWilds/bars/dt/dt_back.png", "the plate first"); eq(r[2][1], "DevilHunterWilds/bars/dt/dt_ready_00.png", "frame 9: the burst starts, over the plate, under the cells")
    near(r[#r - 1][4], base[4], "outline at rest", 1e-6)
    at(9 + 43); eq(r[2][1], "DevilHunterWilds/bars/dt/dt_ready_43.png", "last burst frame")
    at(9 + 44); eq(count("dt_ready"), 0, "over")
    -- not in DT
    for i = #r, 1, -1 do r[i] = nil end
    local v = new_view(100.0); v.gauge = 31.0; v.on = true; v.t_ready = 100.0 - 10.5 / 60; draw(v)
    eq(count("dt_ready"), 0, "no ready while DT is on")
    d2d.image = real
end)

case("hud_dt: hidden when the view is not visible; placement follows dt_hud_x / y / scale", function()
    local v = new_view(); v.gauge = 80
    v.visible = false
    eq(draw(v), 0, "hud_show false / Wilds' HUD hidden: no draw")
    v.visible = true; draw(v)
    local x1 = nil
    local real = d2d.image
    local firsts = {}
    d2d.image = function(im, x, y, w, h, a) if im.path:find("dt_frame") then firsts[#firsts + 1] = { x, y, w, h } end return real(im, x, y, w, h, a) end
    draw(v)
    local a = firsts[1]
    local b = { table.unpack(a) }
    for i = #firsts, 1, -1 do firsts[i] = nil end
    local c2 = { dt_hud_x = 22.9, dt_hud_y = 9.8, dt_hud_scale = 0.7 }
    draw(v, c2)
    near(firsts[1][1] - b[1], 0.10 * SW, "dt_hud_x moves it by a share of the width", 1e-6)
    near(firsts[1][2] - b[2], -0.02 * SH, "dt_hud_y moves it by a share of the height", 1e-6)
    -- DMC5's layout (measured): cell 0 is a big cell centred at (18.9, 122.4) u; dt_hud_x / y place the gauge's left edge
    -- (cell 0's frame: 18.9 - 41.33 x 1.7576 / 2 u) and middle (122.4 u)
    local u = 0.7 * SH / 1080
    local left = 18.9 - 41.33 * 1.7576 / 2
    near(b[1] + b[3] * 0.5, 0.129 * SW + (18.9 - left) * u, "cell 0 centre x", 1e-6)
    near(b[2] + b[4] * 0.5, 0.118 * SH, "cell 0 centre y = the middle", 1e-6)
    near(b[3], 90.956 * u, "big cell width", 1e-6)
    near(firsts[4][3], 69.966 * u, "cell 3 is a small cell", 1e-6)
    near(firsts[4][2] + firsts[4][4] * 0.5, 0.098 * SH + (116.0 - 122.4) * u, "small cells sit 6.4 u higher (c2: y 9.8 %)", 1e-6)
    for i = #firsts, 1, -1 do firsts[i] = nil end
    local c3 = { dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 1.4 }
    draw(v, c3)
    near(firsts[1][3], b[3] * 2, "size follows dt_hud_scale", 1e-6)
    near(firsts[1][1] + firsts[1][3] * 0.5, 0.129 * SW + (18.9 - left) * 2 * u, "the left edge stays put when scaled", 1e-6)
    d2d.image = real
end)

case("hud_dt: no allocation per draw", function()
    local v = new_view(); v.gauge = 64; v.on = true; v.t_on = 99.9
    local c = { dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 0.7 }
    d2d.image = function() end
    for _ = 1, 100 do HD.draw(v, c) end
    collectgarbage(); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 1000 do HD.draw(v, c) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 1.0, ("draw allocates (%.2f KB over 1000 draws)"):format(grown))
end)

-- ---------------------------------------------------------------- B5.3 effects
local DE = require("DevilHunterWilds.dt_effects")
local DP = require("DevilHunterWilds.dt_profiles")
local turbo = require("DevilHunterWilds.turbo")

-- a fake hunter: health, status flags, armour timers, action speed; records every call
local function fake_hunter(hp, mx)
    local h = { hp = hp, mx = mx, flags = {}, calls = {}, heals = 0, supers = 0, hypers = 0, speed = 1.0, addr = 1000,
                flag_on_n = 0, flag_off_n = 0, throw = {} }
    local hm = { call = function(_, name)
        if name == "get_Health" then return h.hp elseif name == "get_MaxHealth" then return h.mx end
    end }
    local hh = { call = function(_, name, a)
        if name == "get_HealthMgr" then return hm end
        if name == "requestHeal(System.Single, System.Boolean)" then
            if h.throw.heal then error("heal boom") end
            h.heals = h.heals + 1; h.last_heal = a; h.hp = math.min(h.mx, h.hp + a)
        end
    end }
    local fl = { call = function(_, name, id)
        if h.throw.flag then error("flag boom") end
        if name == "on" then h.flags[id] = true; h.flag_on_n = h.flag_on_n + 1
        elseif name == "off" then h.flags[id] = nil; h.flag_off_n = h.flag_off_n + 1 end
    end }
    local st = { call = function(_, name) if name == "get_HunterStatusFlag" then return fl end end }
    function h:get_address() return self.addr end
    function h:call(name, a)
        if name == "get_HunterHealth" then return hh
        elseif name == "get_HunterStatus" then return st
        elseif name == "startSuperArmorTimer(System.Single)" then
            if h.throw.super then error("super boom") end
            h.supers = h.supers + 1; h.last_super = a
        elseif name == "startHyperArmorTimer(System.Single)" then
            if h.throw.hyper then error("hyper boom") end
            h.hypers = h.hypers + 1; h.last_hyper = a
        end
    end
    return h
end
local STEP = 1 / 60
-- run frames of `step` seconds from t0; returns the next time
local function frames(e, h, t, secs, on, regen, armour, route, step)
    step = step or STEP
    for _ = 1, math.floor(secs / step + 0.5) do
        DE.update(e, h, true, on, t, regen, armour, route); t = t + step
    end
    return t
end

case("profiles: 14 weapon keys all map to dmc5; unknown / nil fall back; the profile carries drain and armour kind", function()
    local n = 0
    for _, k in ipairs({ "GS", "SnS", "DB", "LS", "Hammer", "HH", "Lance", "GL", "SA", "CB", "IG", "Bow", "HBG", "LBG" }) do
        eq(DP.WEAPON[k], "dmc5", k); eq(DP.for_weapon(k), DP.PROFILES.dmc5, k); n = n + 1
    end
    eq(n, 14); eq(DP.for_weapon("?"), DP.PROFILES.dmc5, "unknown"); eq(DP.for_weapon(nil), DP.PROFILES.dmc5, "nil")
    eq(DP.PROFILES.dmc5.drain, 5.0); eq(DP.PROFILES.dmc5.armour, "flinch"); eq(DT.new().source, "dhw", "gauge source")
end)

case("speed: Turbo 1.20 x 1.10 = 1.32; Turbo 1.30 x 1.10 -> 1.33; Turbo off -> 1.10; never below Turbo; off = Turbo alone", function()
    local e = DE.new(); e.active = true
    local en, f, cap = DE.speed(e, true, 1.20, 1.10); check(en, "enabled"); near(f, 1.32, "1.20 x 1.10"); eq(cap, 1.33, "cap")
    en, f = DE.speed(e, true, 1.30, 1.10); near(f, 1.33, "capped")
    en, f = DE.speed(e, false, 1.20, 1.10); check(en, "DT alone enables the lever"); near(f, 1.10, "Turbo off")
    en, f = DE.speed(e, true, 1.25, 1.0); near(f, 1.25, "dt_speed 1.0 = Turbo alone")
    en, f = DE.speed(e, true, 1.25, 0.5); near(f, 1.25, "never below Turbo")
    en, f = DE.speed(e, true, 1.30, 1.30); near(f, 1.33, "slider max")
    e.active = false
    en, f, cap = DE.speed(e, true, 1.20, 1.10); check(en, "Turbo on"); near(f, 1.20, "Turbo only"); eq(cap, nil, "old clamp")
    en, f, cap = DE.speed(e, false, 1.20, 1.10); check(not en, "Turbo off, DT off: nothing")
end)

case("speed through turbo.update: combined factor written, back to Turbo-only (or the base) the frame DT ends", function()
    local function sp()
        local h = { v = 1.0, addr = 7 }
        function h:get_address() return self.addr end
        function h:call(n, a) if n == "get_ActionMotionSpeed" then return self.v elseif n == "set_ActionMotionSpeed" then self.v = a end end
        return h
    end
    local h, t, e = sp(), turbo.new(), DE.new()
    e.active = true
    local en, f, cap = DE.speed(e, true, 1.30, 1.10); turbo.update(t, h, en, f, cap); near(h.v, 1.33, "capped write", 1e-5)
    e.active = false
    en, f, cap = DE.speed(e, true, 1.30, 1.10); turbo.update(t, h, en, f, cap); near(h.v, 1.30, "Turbo only after the end", 1e-5)
    -- Turbo off
    local h2, t2 = sp(), turbo.new()
    e.active = true
    en, f, cap = DE.speed(e, false, 1.2, 1.10); turbo.update(t2, h2, en, f, cap); near(h2.v, 1.10, "DT alone", 1e-5)
    e.active = false
    en, f, cap = DE.speed(e, false, 1.2, 1.10); turbo.update(t2, h2, en, f, cap); near(h2.v, 1.0, "base restored", 1e-5)
    -- the old call is unchanged: 1.3 clamp
    local h3, t3 = sp(), turbo.new(); turbo.update(t3, h3, true, 2.0); near(h3.v, 1.3, "old clamp", 1e-5)
end)

case("regen: a heal every 0.5 s of regen x 0.5 HP; none at full HP or dead; stops on end", function()
    local h, e = fake_hunter(50, 100), DE.new()
    local t = frames(e, h, 0, 2.0, true, 2.0, false, "flag")
    eq(h.heals, 3, "heals in 2 s (first at 0.5 s: 0.5, 1.0, 1.5)"); near(h.last_heal, 1.0, "amount = 2 HP/s x 0.5 s")
    t = frames(e, h, t, 1.0, true, 5.0, false, "flag"); near(h.last_heal, 2.5, "slider 5")
    h.hp = 100; local n = h.heals
    t = frames(e, h, t, 2.0, true, 2.0, false, "flag"); eq(h.heals, n, "full HP: no heal")
    h.hp = 0; t = frames(e, h, t, 2.0, true, 2.0, false, "flag"); eq(h.heals, n, "dead: no heal")
    h.hp = 10; t = frames(e, h, t, 1.0, true, 0, false, "flag"); eq(h.heals, n, "regen 0: none")
    t = frames(e, h, t, 1.0, true, 2.0, false, "flag"); check(h.heals > n, "heals again")
    n = h.heals
    t = frames(e, h, t, 0.1, false, 2.0, false, "flag"); t = frames(e, h, t, 2.0, false, 2.0, false, "flag")
    eq(h.heals, n, "no heals after the end")
end)

case("armour route A: flag 18 set every frame, cleared once on end, nothing cleared if never set", function()
    local h, e = fake_hunter(50, 100), DE.new()
    local t = frames(e, h, 0, 1.0, true, 0, true, "flag")
    eq(h.flag_on_n, 60, "set every frame"); check(h.flags[18], "flag 18 on"); eq(h.flag_off_n, 0, "not cleared yet")
    frames(e, h, t, 0.1, false, 0, true, "flag")
    check(not h.flags[18], "cleared"); eq(h.flag_off_n, 1, "cleared exactly once"); eq(h.flag_on_n, 60, "no more sets")
    local h2, e2 = fake_hunter(50, 100), DE.new()
    frames(e2, h2, 0, 0.5, false, 0, true, "flag"); eq(h2.flag_off_n, 0, "never on: nothing to clear")
    -- armour turned off while DT runs: cleared once at once
    local h3, e3 = fake_hunter(50, 100), DE.new()
    local t3 = frames(e3, h3, 0, 0.5, true, 0, true, "flag")
    frames(e3, h3, t3, 0.5, true, 0, false, "flag"); eq(h3.flag_off_n, 1, "armour switch off"); check(not h3.flags[18], "clear")
    -- another hunter object: its flags are not touched
    local h4, e4 = fake_hunter(50, 100), DE.new()
    frames(e4, h4, 0, 0.2, true, 0, true, "flag")
    local h5 = fake_hunter(50, 100); h5.addr = 2000
    DE.update(e4, h5, true, false, 1, 0, true, "flag"); eq(h5.flag_off_n, 0, "other hunter untouched"); eq(e4.flag_set, false, "forgotten")
end)

case("armour route B: startSuperArmorTimer(0.12) every 0.1 s, no flag, nothing at the end", function()
    local h, e = fake_hunter(50, 100), DE.new()
    local t = frames(e, h, 0, 1.0, true, 0, true, "super")
    check(h.supers >= 10 and h.supers <= 11, "about 10 refreshes in 1 s, got " .. h.supers); near(h.last_super, 0.12, "length")
    eq(h.flag_on_n, 0, "no flag"); local n = h.supers
    frames(e, h, t, 0.5, false, 0, true, "super"); eq(h.supers, n, "stops"); eq(h.flag_off_n, 0, "no clear call")
end)

case("roars: getEarDamageType returns NONE for the master hunter while DT's armour runs, untouched otherwise", function()
    local saved_sdk, saved_thread = sdk, thread
    local pre, post, store = nil, nil, {}
    local stock_mine = { ["<Hunter>k__BackingField"] = { get_address = function() return 1000 end } }
    local stock_other = { ["<Hunter>k__BackingField"] = { get_address = function() return 2000 end } }
    for _, s in ipairs({ stock_mine, stock_other }) do s.get_field = function(self, f) return self[f] end end
    sdk = {
        find_type_definition = function(n) return n == "app.cHunterStockDamage" and { get_method = function(_, m) return m == "getEarDamageType" and m or nil end } or nil end,
        hook = function(m, a, b) pre, post = a, b end,
        to_ptr = function(x) return { ptr = x } end,
        to_managed_object = function(x) return x end,
    }
    thread = { get_hook_storage = function() return store end }
    local h, e = fake_hunter(50, 100), DE.new()
    eq(DE.install_roar_hook(e), true, "installed")
    local function roar(stock) pre({ nil, stock }); return post("EAR_L") end
    eq(roar(stock_mine), "EAR_L", "DT off: the roar lands")
    local t = frames(e, h, 0, 0.2, true, 0, true, "super")
    eq(roar(stock_mine).ptr, -1, "DT on: NONE (as Earplugs)"); eq(e.roars, 1, "counted")
    eq(roar(stock_other), "EAR_L", "another hunter's roar check is untouched")
    frames(e, h, t, 0.1, true, 0, false, "super")
    eq(roar(stock_mine), "EAR_L", "the armour setting off: roars land")
    frames(e, h, t, 0.1, false, 0, true, "super")
    eq(roar(stock_mine), "EAR_L", "DT ended: roars land")
    sdk, thread = saved_sdk, saved_thread
end)

case("activation armour: 0.5 s hyper armour once per activation, gated by the armour setting", function()
    local h, e = fake_hunter(50, 100), DE.new()
    local t = frames(e, h, 0, 1.0, true, 0, true, "flag")
    eq(h.hypers, 1, "once"); near(h.last_hyper, 0.5, "length")
    t = frames(e, h, t, 0.1, false, 0, true, "flag"); t = frames(e, h, t, 0.2, true, 0, true, "flag")
    eq(h.hypers, 2, "again for the next activation")
    local h2, e2 = fake_hunter(50, 100)
    e2 = DE.new(); frames(e2, h2, 0, 1.0, true, 2.0, false, "flag"); eq(h2.hypers, 0, "armour off: none")
end)

case("drain pause: paused holds the gauge, unpaused drains; the profile's drain rate applies", function()
    local d, s = new_dt(), { mp = 100 }
    DT.press(d, s)
    local before = s.mp
    for _ = 1, 120 do DT.tick(d, s, STEP, true, 5.0) end
    near(s.mp, before, "paused: no drain"); check(d.on, "still on")
    for _ = 1, 60 do DT.tick(d, s, STEP, false, 5.0) end
    near(before - s.mp, 5.0, "1 s of drain", 1e-4)
    for _ = 1, 60 do DT.tick(d, s, STEP, false, 10.0) end
    near(before - s.mp, 15.0, "drain 10 for 1 s", 1e-4)
    for _ = 1, 60 do DT.tick(d, s, STEP) end
    near(before - s.mp, 20.0, "no args = DRAIN", 1e-4)
    -- a paused DT with a cooldown still counts the cooldown down
    local d2, s2 = new_dt(), { mp = 100 }; DT.press(d2, s2); DT.press(d2, s2)
    for _ = 1, 70 do DT.tick(d2, s2, STEP, true) end
    check(d2.cool == 0, "cooldown runs while paused")
end)

case("dt_mp_off: with others present the effects are off (the glue's allowed check), the gauge side is untouched", function()
    local game = require("DevilHunterWilds.game")
    check(game.turbo_allowed(0, true), "alone"); check(not game.turbo_allowed(2, true), "others, setting on")
    check(game.turbo_allowed(2, false), "others, setting off")
    local h, e = fake_hunter(50, 100), DE.new()
    local t = frames(e, h, 0, 1.0, true, 2.0, true, "flag"); check(e.active, "on")
    frames(e, h, t, 0.1, game.turbo_allowed(2, true) and true or false, 2.0, true, "flag")
    check(not e.active, "others arrive: off in the same frame"); check(not h.flags[18], "flag cleared")
end)

case("every end cause leaves no effect (the glue turns on = false for each)", function()
    for _, cause in ipairs({ "press", "empty", "cart", "quest", "hunter", "disabled" }) do
        local h, e = fake_hunter(50, 100), DE.new()
        local t = frames(e, h, 0, 0.5, true, 2.0, true, "flag")
        check(e.active and h.flags[18], cause .. ": running")
        DE.update(e, h, cause ~= "disabled", false, t, 2.0, true, "flag")
        check(not e.active and not h.flags[18] and not e.flag_set, cause .. ": nothing left")
        local en, f = DE.speed(e, false, 1.2, 1.1); check(not en, cause .. ": speed released")
        local n = h.heals; frames(e, h, t + 0.1, 1.0, false, 2.0, true, "flag"); eq(h.heals, n, cause .. ": no regen")
    end
    -- a hunter that is gone (nil) at the end drops the flag state without a call
    local h, e = fake_hunter(50, 100), DE.new()
    frames(e, h, 0, 0.2, true, 0, true, "flag"); DE.update(e, nil, true, false, 1, 0, true, "flag")
    check(not e.active and not e.flag_set, "no hunter: state dropped")
end)

case("a lever that throws disables only itself until the setting is cycled", function()
    local logged = {}
    local real = rawget(_G, "log"); rawset(_G, "log", { error = function(m) logged[#logged + 1] = m end })
    local h, e = fake_hunter(50, 100), DE.new(); h.throw.heal = true
    local t = frames(e, h, 0, 2.0, true, 2.0, true, "flag")
    check(e.f_regen, "regen lever off"); eq(#logged, 1, "one log line"); check(h.flags[18], "armour still works")
    eq(h.hypers, 1, "activation armour ran")
    h.throw.heal = nil; t = frames(e, h, t, 1.0, true, 2.0, true, "flag"); eq(h.heals, 0, "stays off")
    t = frames(e, h, t, 0.1, false, 2.0, true, "flag")
    DE.update(e, h, false, false, t, 2.0, true, "flag"); check(not e.f_regen, "setting off clears it")
    t = frames(e, h, t + 0.1, 1.0, true, 2.0, true, "flag"); check(h.heals > 0, "works again")
    -- 0.2.5: tried again at the next Devil Trigger; after three throws it stays off until the setting is cycled
    h.throw.heal = true; e = DE.new(); t = 100
    for i = 1, 3 do
        t = frames(e, h, t + 0.1, 1.0, true, 2.0, true, "flag"); check(e.f_regen, "throw " .. i .. ": off")
        t = frames(e, h, t, 0.1, false, 2.0, true, "flag")
    end
    h.throw.heal = nil
    local heals = h.heals
    t = frames(e, h, t + 0.1, 1.0, true, 2.0, true, "flag"); eq(h.heals, heals, "three throws: not tried again")
    t = frames(e, h, t, 0.1, false, 2.0, true, "flag"); DE.update(e, h, false, false, t, 2.0, true, "flag")
    h.throw.heal = true; t = frames(e, h, t + 0.1, 1.0, true, 2.0, true, "flag"); check(e.f_regen, "throws once more")
    t = frames(e, h, t, 0.1, false, 2.0, true, "flag"); h.throw.heal = nil
    t = frames(e, h, t + 0.1, 1.0, true, 2.0, true, "flag"); check(h.heals > heals and not e.f_regen, "one throw: works at the next Devil Trigger")
    -- armour lever throws: regen continues
    local h2, e2 = fake_hunter(50, 100), DE.new(); h2.throw.flag = true
    frames(e2, h2, 0, 1.0, true, 2.0, true, "flag"); check(e2.f_armour, "armour off"); check(h2.heals > 0, "regen still works")
    -- activation lever throws: the rest runs
    local h3, e3 = fake_hunter(50, 100), DE.new(); h3.throw.hyper = true
    frames(e3, h3, 0, 1.0, true, 2.0, true, "flag"); check(e3.f_act and h3.heals > 0 and h3.flags[18], "others keep going")
    -- route B throws
    local h4, e4 = fake_hunter(50, 100), DE.new(); h4.throw.super = true
    frames(e4, h4, 0, 1.0, true, 2.0, true, "super"); check(e4.f_armour and h4.heals > 0, "route B off alone")
    rawset(_G, "log", real)
end)

case("effects: no allocation per frame (both routes, on and off)", function()
    for _, route in ipairs({ "flag", "super" }) do
        local h, e = fake_hunter(50, 100), DE.new()
        h.mx = 1e12                                   -- keep it below max so the regen path runs
        local t = frames(e, h, 0, 2.0, true, 2.0, true, route)
        collectgarbage(); collectgarbage("stop")
        local before = collectgarbage("count")
        for _ = 1, 600 do DE.update(e, h, true, true, t, 2.0, true, route); t = t + STEP; DE.speed(e, true, 1.2, 1.1) end
        local grown = collectgarbage("count") - before
        collectgarbage("restart")
        -- the fake's own call records are not allocated either; the real engine proxies are not ours to count
        check(grown < 1.0, ("route %s allocates (%.2f KB over 600 frames)"):format(route, grown))
    end
end)

case("DT gauge placement in Wilds' GUI space: 16:9 unchanged, ultrawide and 16:10 follow the game's HUD (2026-12-16)", function()
    local cfg = { dt_hud_x = 12.9, dt_hud_y = 11.8 }
    -- no anchor: the old share-of-screen formula
    local x, y = HD.place(cfg, 2560, 1440, nil)
    near(x, 0.129 * 2560, "no anchor: x"); near(y, 0.118 * 1440, "no anchor: y")
    -- 16:9 with the game's view 1920 x 1080 and the health panel where it was measured: exactly the old position
    local a = { vw = 1920, vh = 1080, dx = 0, dy = 0 }
    x, y = HD.place(cfg, 2560, 1440, a)
    near(x, 0.129 * 2560, "16:9: x unchanged", 1e-6); near(y, 0.118 * 1440, "16:9: y unchanged", 1e-6)
    -- 21:9 (3440 x 1440), a centred 1920-wide view: the gauge keeps its place next to the centred HUD
    x = HD.place(cfg, 3440, 1440, a)
    near(x, (3440 - 2560) / 2 + 0.129 * 2560, "21:9 centred view: shifted by the side margin")
    -- 21:9 with the view widened to the screen (2580 x 1080) and left-anchored panels: same distance from the left
    x = HD.place(cfg, 3440, 1440, { vw = 2580, vh = 1080, dx = 0, dy = 0 })
    near(x, 0.129 * 1920 * 1440 / 1080, "21:9 widened view: same GUI x as on 16:9", 1e-6)
    -- the game moved its health panel 40 GUI units right: the gauge follows
    x = HD.place(cfg, 2560, 1440, { vw = 1920, vh = 1080, dx = 40, dy = 0 })
    near(x, 0.129 * 2560 + 40 * 1440 / 1080, "follows the health panel")
    -- 16:10 (1920 x 1200) with a 1920 x 1200 view: scaled by the height, the gauge's y follows the base share
    x, y = HD.place(cfg, 1920, 1200, { vw = 1920, vh = 1200, dx = 0, dy = 0 })
    near(x, 0.129 * 1920, "16:10: x"); near(y, 0.118 * 1080, "16:10: y in GUI units of the 1080 base")
end)

print(("dt_test: %d cases ok"):format(cases))
