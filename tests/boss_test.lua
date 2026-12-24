-- Tests of the DMC5 monster bar (builder B, B3 part 2): boss_model.lua (pure), boss_game.lua's selection and reads against
-- stubs, hud_boss.lua against a fake d2d that counts draw calls.
-- Run from .claude\dhw:  lua54 tests\boss_test.lua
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

local M = require("DevilHunterWilds.boss_model")
local bars = require("DevilHunterWilds.bars_model")

local FPS = 60
local clock = 0.0
local function inputs(t)
    local i = { ok = true, on = true, game_shows = true, id = 1, hp = 1000.0, hp_max = 1000.0, dead = false, has_st = true,
        st = 1200.0, st_max = 1200.0, tired = false, tired_left = 0.0, tired_len = 40.0, name = "Chatacabra" }
    for k, v in pairs(t or {}) do i[k] = v end
    return i
end
local function frame(st, inp) clock = clock + 1 / FPS; M.update(st, inp, clock) end
local function run(st, inp, seconds)
    for _ = 1, math.floor(seconds * FPS + 0.5) do frame(st, inp) end
end
local function new_state(t)
    local st, inp = M.new(), inputs(t)
    clock = 0.0
    for _ = 1, 60 do frame(st, inp) end
    return st, inp
end

-- ---------------------------------------------------------------- the chunk
case("a hit makes a chunk of the drop: held 0.33 s, drained linearly, gone 2.0 s after the hold", function()
    local st, inp = new_state()
    local v = st.view
    check(not v.chunk_on, "no chunk at rest"); near(v.v, 1.0, "full")
    inp.hp = 900; frame(st, inp)
    local t0 = clock
    check(v.chunk_on, "chunk on"); near(v.chunk_keep, 0.1, "keep = the drop (10 % of max)"); near(v.v, 0.9, "fill moved at once")
    while clock < t0 + 0.30 do frame(st, inp) end
    near(v.chunk_keep, 0.1, "held at 0.3 s")
    while clock < t0 + 0.33 + 1.0 do frame(st, inp) end
    near(v.chunk_keep, 0.1 * (1 - (clock - t0 - 0.33) / 2.0), "linear drain", 1e-6)
    check(v.chunk_on, "alive at 1.33 s")
    while clock < t0 + 2.28 do frame(st, inp) end
    check(v.chunk_on and v.chunk_keep < 0.004, "almost gone just before 2.33 s")
    while clock < t0 + 2.35 do frame(st, inp) end
    check(not v.chunk_on, "gone 2.0 s after the hold")
    -- the chunk spans fill .. fill + keep: the pieces of its end
    inp.hp = 800; frame(st, inp)
    local p, a, b = bars.stamina_parts(0.8 + 0.1)
    eq(v.chunk_p, p, "chunk prefix"); eq(v.chunk_s1, b, "chunk slices end")
end)

case("a drop after a longer gap REPLACES the chunk (DMC5's rule), it does not add", function()
    local st, inp = new_state()
    inp.hp = 800; frame(st, inp); near(st.view.chunk_keep, 0.2, "first")
    run(st, inp, 0.2)                        -- later than 0.1 s
    inp.hp = 770; frame(st, inp)
    near(st.view.chunk_keep, 0.03, "replaced: 3 %, not 23 %")
    run(st, inp, 0.3); near(st.view.chunk_keep, 0.03, "its hold restarted: still held 0.3 s later")
end)

case("two drops 2 frames apart (one big hit in two parts) make ONE chunk of their sum and restart the hold", function()
    local st, inp = new_state({ hp = 600 })
    inp.hp = 476; frame(st, inp)             -- -124 (of 1000)
    frame(st, inp)
    inp.hp = 403; frame(st, inp)             -- -73, two frames after the first
    near(st.view.chunk_keep, 0.197, "sum of both", 1e-6)
    local t1 = clock
    while clock < t1 + 0.30 do frame(st, inp) end
    near(st.view.chunk_keep, 0.197, "held 0.3 s after the SECOND drop (hold restarted)")
    -- a flurry: a drop every 0.15 s: each one replaces
    local st2, inp2 = new_state()
    local last
    for k = 1, 8 do
        inp2.hp = inp2.hp - 15; frame(st2, inp2)
        near(st2.view.chunk_keep, 0.015, "flurry hit " .. k .. " replaces the chunk")
        for _ = 1, 8 do frame(st2, inp2) end        -- 9 frames = 0.15 s per hit
    end
    -- three quick drops in a row keep adding (each within 0.1 s of the last)
    local st3, inp3 = new_state()
    for k = 1, 3 do inp3.hp = inp3.hp - 20; frame(st3, inp3); frame(st3, inp3) end
    near(st3.view.chunk_keep, 0.06, "chain of quick drops")
end)

case("healing moves the fill at once and makes no chunk (and clears a running one)", function()
    local st, inp = new_state({ hp = 500 })
    inp.hp = 650; frame(st, inp)
    check(not st.view.chunk_on, "no chunk from a heal"); near(st.view.v, 0.65, "fill moved")
    inp.hp = 600; frame(st, inp); check(st.view.chunk_on, "a hit makes one")
    inp.hp = 700; frame(st, inp); check(not st.view.chunk_on, "a heal clears it"); near(st.view.v, 0.7, "fill")
end)

case("a new monster: crossfade 10 frames out, 10 in, and the chunk resets", function()
    local st, inp = new_state()
    inp.hp = 800; frame(st, inp); check(st.view.chunk_on, "chunk on monster 1")
    local v = st.view
    inp.id, inp.hp, inp.name = 2, 500, "Other"
    frame(st, inp)
    check(v.ma < 1.0 and v.ma > 0.8, "starts fading out"); near(v.v, 0.8, "still showing the old monster's fill")
    eq(v.name, "Chatacabra", "old name while fading")
    for _ = 1, 5 do frame(st, inp) end
    check(v.ma < 0.5, "half way"); near(v.v, 0.8, "frozen")
    for _ = 1, 5 do frame(st, inp) end
    near(v.v, 0.5, "new fill shown after 10 frames"); check(not v.chunk_on, "no chunk from the switch")
    eq(v.name, "Other", "new name")
    check(v.ma < 0.2, "fading in")
    for _ = 1, 12 do frame(st, inp) end
    near(v.ma, 1.0, "back to full after 10 frames")
    check(not v.chunk_on, "still no chunk")
end)

case("death: the fill drains to 0 with the chunk rule, the bar fades out after 1.5 s", function()
    local st, inp = new_state({ hp = 250 })
    local v = st.view
    inp.hp, inp.dead = 0, true; frame(st, inp)
    local t0 = clock
    near(v.v, 0.0, "fill at 0"); check(v.chunk_on, "chunk of what was left"); near(v.chunk_keep, 0.25, "25 %")
    near(v.edge_a, 0, "no edge at 0")
    run(st, inp, 2.4); check(not v.chunk_on, "chunk gone"); check(v.visible and v.ga > 0.99, "bar still up")
    while clock < t0 + 0.33 + 2.0 + 1.5 - 0.1 do frame(st, inp) end
    check(v.visible, "up until 1.5 s after the drain")
    run(st, inp, 0.2); check(v.ga < 0.99, "fading out")
    run(st, inp, 0.6); check(not v.visible, "gone")
    -- dead from the first frame of a read (the monster died before it was shown)
    local st2, inp2 = new_state({ hp = 0, dead = true })
    near(st2.view.v, 0.0, "zero")
end)

case("stamina bar: the value, the tired timer (pulsing) and the return to stamina", function()
    local st, inp = new_state({ st = 600, st_max = 1200 })
    local v = st.view
    near(v.st_v, 0.5, "half"); eq(v.st_mode, 1, "stamina"); near(v.st_a, 1.0, "steady")
    local p, a, b = bars.stamina_parts(0.5); eq(v.st_p, p, "prefix")
    -- full resolution: a small stamina change moves the squeezed partial slice
    inp.st = 600 + 1200 / 64 * 0.4; frame(st, inp)
    near(v.st_ff, bars.part_frac(inp.st / 1200), "partial slice follows"); check(v.st_ff > 0.3, "visible fraction")
    inp.tired, inp.tired_left, inp.tired_len = true, 30.0, 40.0; frame(st, inp)
    eq(v.st_mode, 2, "tired colour"); near(v.st_v, 0.75, "tired_left / tired_len")
    local lo, hi = 2, -1
    for _ = 1, 60 do
        inp.tired_left = inp.tired_left - 1 / 60; frame(st, inp)
        lo, hi = math.min(lo, v.st_a), math.max(hi, v.st_a)
    end
    check(lo < 0.15 and hi > 0.95, "the tired fill pulses over 60 frames")
    inp.tired = false; frame(st, inp)
    eq(v.st_mode, 1, "back to stamina"); near(v.st_a, 1.0, "steady again"); near(v.st_v, inp.st / 1200, "its value")
    inp.has_st = false; frame(st, inp); check(not v.has_st, "no stamina data: bar hidden")
end)

case("fades: in over 26 frames, out over 26 (no monster) or 10 (the game hides its HUD)", function()
    local st, inp = M.new(), inputs()
    clock = 0.0
    M.update(st, inp, 0.0)
    near(st.view.ga, 0, "starts hidden")
    for _ = 1, 13 do frame(st, inp) end
    near(st.view.ga, 0.5, "half after 13 frames", 0.02)
    for _ = 1, 13 do frame(st, inp) end
    near(st.view.ga, 1, "full after 26", 0.001)
    inp.game_shows = false
    for _ = 1, 10 do frame(st, inp) end
    check(not st.view.visible, "10 frames out when the game hides its HUD")
    inp.game_shows = true
    for _ = 1, 30 do frame(st, inp) end
    inp.ok = false
    for _ = 1, 13 do frame(st, inp) end
    near(st.view.ga, 0.5, "no monster: half after 13 frames", 0.02)
    for _ = 1, 14 do frame(st, inp) end
    check(not st.view.visible, "gone after 26 frames")
    inp.ok = true; inp.on = false
    for _ = 1, 30 do frame(st, inp) end
    check(not st.view.visible, "the setting off keeps it hidden")
end)

case("the test mode sequence stays within ranges and covers every kind of event", function()
    local st, inp = M.new(), inputs()
    local saw_chunk, saw_tired, saw_sw, saw_dead, saw_nobar = false, false, false, false, false
    local maxkeep = 0
    for k = 0, 80 * FPS do
        local t = k / FPS
        M.test_inputs(inp, t)
        check(inp.hp >= 0 and inp.hp <= inp.hp_max and inp.st >= 0 and inp.st <= inp.st_max, "ranges at " .. t)
        M.update(st, inp, t)
        local v = st.view
        saw_chunk = saw_chunk or v.chunk_on
        saw_tired = saw_tired or v.st_mode == 2
        saw_sw = saw_sw or (v.ma < 0.9 and v.ma > 0.1)
        saw_dead = saw_dead or inp.dead
        saw_nobar = saw_nobar or (t % 40 > 38 and not v.visible)
        maxkeep = math.max(maxkeep, v.chunk_keep)
    end
    check(saw_chunk and saw_tired and saw_sw and saw_dead and saw_nobar, "chunk / tired / switch / death / fade-out all seen")
end)

case("update allocates nothing over 3000 frames (every kind of event in the mix)", function()
    local st, inp = M.new(), inputs()
    clock = 0.0
    for _ = 1, 600 do clock = clock + 1 / FPS; M.test_inputs(inp, clock); M.update(st, inp, clock) end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 3000 do clock = clock + 1 / FPS; M.test_inputs(inp, clock); M.update(st, inp, clock) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 5, ("3000 frames allocated %.1f KB"):format(grown))
    print(("        (3000 frames incl. the test sequence: %.2f KB)"):format(grown))
end)

-- ---------------------------------------------------------------- boss_game: selection and reads against stubs
local errors_logged = {}
log = { error = function(m) errors_logged[#errors_logged + 1] = m end }
local scene_id = "scene1"
local scene_obj = { get_address = function() return scene_id end }
sdk = {
    get_native_singleton = function() return {} end,
    find_type_definition = function() return { get_method = function() return nil end } end,
    call_native_func = function() return scene_obj end,
}
local BG = require("DevilHunterWilds.boss_game")
local REAL_SRC_HIT = BG.src.hit

local function fake_enemy(addr, hp, mx)
    local e = { hp = hp, mx = mx }
    local cond = { call = function(_, m)
        if m == "get_Stamina" then return e.st or 1150.0 elseif m == "get_DefaultStamina" then return 1200.0
        elseif m == "get_IsActive" then return e.tired == true elseif m == "get_ActivateTime" then return 40.0
        elseif m == "get_CurrentTimer" then return e.timer or 10.0 end end }
    -- e.ailc[id] = { act, v, lim, d, el }: an ailment condition (getCondition(id)), read live by the stub
    local function ail_obj(id)
        return { call = function(_, m)
            local s = e.ailc and e.ailc[id]
            if not s then return nil end
            if m == "get_IsActive" then return s.act == true elseif m == "get_Value" then return s.v
            elseif m == "get_LimitValue" then return s.lim elseif m == "get_ActivateTime" then return s.d or 0.0
            elseif m == "get_CurrentTimer" then return s.el or 0.0 end end }
    end
    local conds = { call = function(_, m, id)
        if m == "get_Tired" then return cond end
        if m == "getCondition(app.EnemyDef.CONDITION)" and e.ailc and e.ailc[id] then return ail_obj(id) end
    end }
    local browser = { call = function(_, m)
        if m == "get_IsCharacterValid" then return e.gone ~= true end
        if m == "get_IsCapture" then return e.captured == true elseif m == "get_IsDie" then return false
        elseif m == "get_IsEnableCapture" then return e.capturable == true end end }
    local em = { call = function(_, m)
            if m == "get_Browser" then return browser end
            if m == "get_IsBoss" then return true elseif m == "get_EmID" then return 1 elseif m == "get_RoleID" then return 0
            elseif m == "get_LegendaryID" then return 0 end end,
        get_field = function(_, n) if n == "Conditions" then return conds end end }
    local ctx = { get_field = function(_, n) if n == "_Em" then return em end end }
    local hm = { call = function(_, m)
        if e.gone then error("access violation: a destroyed monster's health manager was called") end
        if m == "get_Health" then return e.hp elseif m == "get_MaxHealth" then return e.mx end end }
    e.get_address = function() return addr end
    e.get_field = function(_, n) if n == "_Context" then return ctx end end
    -- 2026-12-16: its GameObject answers get_Valid (false once e.gone: an area load destroyed it)
    local go = { call = function(_, m) if m == "get_Valid" then return e.gone ~= true end end }
    e.call = function(_, m)
        if m == "get_HealthMgr" then
            if e.gone then error("access violation: a destroyed monster was called") end
            return hm
        end
        if m == "get_GameObject" then return go end
    end
    return e
end

case("selection order: lock-on > last hit within 15 s > combat list > none; a failing source is skipped", function()
    local A, B, C = fake_enemy(1, 100, 100), fake_enemy(2, 100, 100), fake_enemy(3, 100, 100)
    local lockE, hitE, combE
    BG.src.lock = function() return lockE, nil end
    BG.src.combat = function() return combE, nil end
    local real_hit = BG.src.hit
    BG.reset()
    local e, _, why = BG.select(0)
    eq(e, nil, "nothing"); eq(why, "none", "none")
    combE = C
    e, _, why = BG.select(0); eq(e, C, "combat list"); eq(why, "combat list", "named")
    BG.note_hit(B, 100.0)
    BG.src.hit = real_hit
    e, _, why = BG.select(105.0); eq(e, B, "last hit beats the combat list"); eq(why, "last hit", "named")
    e = BG.select(116.0); eq(e, C, "after 15 s the hit no longer counts")
    BG.note_hit(B, 200.0)
    lockE = A
    e, _, why = BG.select(201.0); eq(e, A, "lock-on beats everything"); eq(why, "lock-on", "named")
    lockE = nil
    e = BG.select(201.0); eq(e, B, "lock-on off: back to the last hit")
    -- a dead last-hit target is not chosen
    B.hp = 0
    e = BG.select(201.0); eq(e, C, "a dead monster is skipped")
    -- a source that raises counts as nothing, logged once
    BG.src.lock = function() error("boom") end
    e = BG.select(201.0); eq(e, C, "failing lock-on skipped"); BG.select(201.0)
    check(#errors_logged == 1, "logged once")
    BG.src.lock = function() return nil end
end)

case("ailments: buildup and timers read; blast (one active frame in game) is never on; its gauge empties when it goes off", function()
    local E = fake_enemy(9, 100, 100)
    E.ailc = { [3] = { v = 125, lim = 250 }, [9] = { v = 63, lim = 70 }, [17] = { v = 75, lim = 150 } }
    BG.src.combat = function() return nil end
    BG.src.hit = function() return nil end
    BG.src.lock = function() return E, nil end
    BG.reset()
    local inp = {}
    local t = 0.0
    local function step(n) for _ = 1, n do t = t + 1 / 60; BG.read(inp, t) end end
    local function get(k) for _, a in ipairs(inp.ail) do if a.key == k then return a end end end
    step(11)
    near(get("poison").f, 0.5, "poison half built"); near(get("blast").f, 0.9, "blast 63 of 70")
    near(get("capture").f, 0.5, "tranq: one of two (75 of 150, as read on Nerscylla)")
    -- poison triggers: active, 20 s, 8.7 s in
    E.ailc[3] = { act = true, v = 250, lim = 250, d = 20.0, el = 8.7 }
    step(11)
    local p = get("poison")
    eq(p.on, true, "poison active"); near(p.len, 20, "20 s"); near(p.left, 11.3, "11.3 s left")
    -- blast fires between refreshes: value back to 0, limit 70 -> 100, never seen active
    E.ailc[9] = { v = 0, lim = 100 }
    step(11)
    local b = get("blast")
    eq(b.on, false, "blast has no duration: never on"); eq(b.f, 0.0, "gauge empty (hidden)")
    -- the one active frame caught: still not on (no amber gauge), buildup not read while active
    E.ailc[9] = { act = true, v = 100, lim = 100, d = 0.0 }
    step(11)
    eq(get("blast").on, false, "active frame caught: still not on")
    -- refills toward the next one
    E.ailc[9] = { v = 20, lim = 100 }
    step(11)
    near(get("blast").f, 0.2, "building again")
    -- poison's limit rising when it ends does not fire anything (not instant)
    E.ailc[3] = { v = 0, lim = 300 }
    step(11)
    eq(get("poison").on, false, "poison over"); eq(get("poison").f, 0.0, "poison cleared")
    BG.src.lock = function() return nil end
end)

case("capture mark: the threshold where the game's capturable flag turned on, on the 5 % step crossed", function()
    near(BG.capture_mark(0.18, 0.215), 0.20, "crossed 20 %")
    near(BG.capture_mark(0.19, 0.20), 0.195, "20 % itself was still not capturable: the middle", 1e-9)
    near(BG.capture_mark(0.26, 0.27), 0.265, "no step in between: the middle")
    near(BG.capture_mark(0.12, 0.40), 0.35, "a big hit across several steps: the highest step below the last share")
    near(BG.capture_mark(0.12, nil), 0.25, "first seen capturable below 25 %: 25 % (measured on two monsters)")
    near(BG.capture_mark(0.27, nil), 0.30, "first seen at 27 %: the next step up")
    near(BG.capture_mark(0.239, 0.252), 0.25, "Chatacabra's readings: 25 %")
    near(BG.capture_mark(0.249, 0.253), 0.25, "Rathalos's readings: 25 %")
    -- the read: the flag drives it, the mark stays put
    local E = fake_enemy(11, 1000, 1000)
    BG.src.combat = function() return nil end
    BG.src.hit = function() return nil end
    BG.src.lock = function() return E, nil end
    BG.reset()
    local inp, t = {}, 0.0
    local function step(n) for _ = 1, n do t = t + 1 / 60; BG.read(inp, t) end end
    step(11)
    eq(inp.cap_on, false, "not capturable at full HP")
    E.hp = 215; step(11)
    E.hp, E.capturable = 183, true; step(11)
    eq(inp.cap_on, true, "capturable"); near(inp.cap_t, 0.20, "mark at 20 %")
    E.hp = 90; step(11)
    near(inp.cap_t, 0.20, "the mark stays put as HP keeps dropping")
    E.capturable = false; step(11)
    eq(inp.cap_on, false, "flag off: no mark")
    BG.src.lock = function() return nil end
end)

case("read: picks the monster, fills the input, extrapolates the tired timer, drops dead monsters after a while", function()
    local E = fake_enemy(7, 5578.2, 6000.0)
    BG.src.combat = function() return nil end
    BG.src.hit = function() return nil end
    BG.src.lock = function() return E, nil end
    BG.reset()
    local inp = {}
    check(BG.read(inp, 10.0), "read ok")
    eq(inp.ok, true, "ok"); eq(inp.id, 7, "id"); near(inp.hp, 5578.2, "hp"); near(inp.hp_max, 6000, "max")
    eq(inp.has_st, true, "has stamina"); near(inp.st, 1150, "stamina"); near(inp.st_max, 1200, "stamina max"); eq(inp.tired, false, "not tired")
    eq(inp.dead, false, "alive"); eq(inp.name, "", "no name from the stub engine")
    E.tired, E.timer = true, 10.0
    for k = 1, 10 do BG.read(inp, 10.0 + k / 60) end        -- crosses a refresh
    eq(inp.tired, true, "tired"); near(inp.tired_len, 40, "length");
    local l0 = inp.tired_left
    BG.read(inp, 10.0 + 11 / 60 + 1.0)
    check(inp.tired_left < l0 - 0.8, "extrapolated between refreshes")
    -- death: stays selected while the lock-on source drops it
    E.hp = 0
    for k = 1, 11 do BG.read(inp, 20.0 + k / 60) end
    eq(inp.dead, true, "dead flag"); eq(inp.ok, true, "still read (the bar drains)")
    BG.src.lock = function() return nil end
    for k = 1, 12 do BG.read(inp, 22.0 + k / 60) end
    eq(inp.ok, true, "kept 2 s after death")
    for k = 1, 12 do BG.read(inp, 40.0 + k / 60) end
    eq(inp.ok, false, "dropped a while after death")
    -- (0.2.4) a second monster takes over as soon as the dead one's bar is gone (4.27 s), not after 6 s
    local A, B = fake_enemy(21, 500, 1000), fake_enemy(22, 900, 1000)
    BG.src.lock = function() return A, nil end
    BG.reset()
    local t = 100.0
    local function go(s) for _ = 1, math.floor(s * 60 + 0.5) do t = t + 1 / 60; BG.read(inp, t) end end
    go(1); eq(inp.id, 21, "the first")
    A.hp = 0; go(0.1); BG.src.lock = function() return B, nil end
    go(3.9); eq(inp.id, 21, "its bar drains and fades")
    go(0.6); eq(inp.id, 22, "then the second one's"); eq(inp.dead, false, "alive")
    -- (0.2.4) turning the bar off and on starts the failure count over
    BG.fails = 59; BG.retry(); eq(BG.fails, 0, "retry: a full set of tries again")
    -- a scene change forgets the monster
    local E2 = fake_enemy(8, 100, 100)
    BG.src.lock = function() return E2, nil end
    BG.reset(); BG.read(inp, 50.0); eq(inp.id, 8, "new monster")
    scene_id = "scene2"
    BG.src.lock = function() return nil end
    for k = 1, 11 do BG.read(inp, 51.0 + k / 60) end
    eq(inp.ok, false, "scene changed: no monster")
    -- failures: counted, logged once, disabled after 60 in a row, retry brings it back
    BG.src.lock = function() return E2, nil end
    scene_id = "scene2"
    BG.reset()
    local nlogs = #errors_logged
    local real_get = E2.call
    E2.call = function() error("engine says no") end
    BG.read(inp, 60.0)         -- (cached objects from the entry made above are dropped by reset)
    E2.call = real_get
    BG.reset(); BG.read(inp, 61.0); check(inp.ok, "reads again")
    local bad = fake_enemy(9, 1, 1)
    -- (2026-12-16: a monster whose GameObject can't be read is now skipped quietly; keep it valid so the other calls fail)
    local bad_go = { call = function(_, m) if m == "get_Valid" then return true end end }
    bad.call = function(_, m) if m == "get_GameObject" then return bad_go end error("engine says no") end
    BG.src.lock = function() return bad, nil end
    BG.reset()
    for _ = 1, 59 do BG.read(inp, 62.0) end
    check(not BG.failed, "not yet disabled")
    for _ = 1, 3 do BG.read(inp, 62.0) end
    check(BG.failed, "disabled after repeated failures"); check(#errors_logged >= nlogs, "logged")
    local n = #errors_logged
    BG.read(inp, 62.0); eq(#errors_logged, n, "no further logs")
    BG.retry(); check(not BG.failed, "retry re-enables")
    BG.src.lock = function() return nil end
end)

case("0.2.1: the per-monster cache is pruned (60 s) even with no monster selected; reset forgets everything", function()
    local E = fake_enemy(31, 500.0, 600.0)
    BG.src.combat = function() return nil end
    BG.src.hit = function() return nil end
    BG.src.lock = function() return E, nil end
    BG.reset()
    local inp = {}
    for k = 1, 11 do BG.read(inp, 300.0 + k / 60) end
    eq(BG.cache_size(), 1, "the monster is cached")
    BG.src.lock = function() return nil end
    for k = 1, 11 do BG.read(inp, 310.0 + k / 60) end
    eq(inp.ok, false, "no monster selected")
    eq(BG.cache_size(), 1, "still cached 10 s later (inside the 60 s)")
    for k = 1, 11 do BG.read(inp, 400.0 + k / 60) end
    eq(BG.cache_size(), 0, "pruned although nothing is selected (it was skipped by the early return)")
    BG.src.lock = function() return E, nil end
    for k = 1, 11 do BG.read(inp, 500.0 + k / 60) end
    eq(BG.cache_size(), 1, "cached again")
    BG.reset()
    eq(BG.cache_size(), 0, "reset (called at every quest edge by the main script) empties it")
    BG.src.lock = function() return nil end
end)

case("capture without lock-on: the last-hit monster with HP left counts as dead (its own browser), drains and goes", function()
    local E = fake_enemy(21, 900.0, 6000.0)
    local real_hit = REAL_SRC_HIT
    BG.src.lock = function() return nil end
    BG.src.combat = function() return nil end
    BG.src.hit = real_hit
    BG.reset()
    BG.note_hit(E, 100.0)
    local inp = {}
    local okr = BG.read(inp, 100.1); check(okr, "read: " .. tostring(BG.status()) .. " failed=" .. tostring(BG.failed)); eq(inp.dead, false, "alive")
    E.captured = true
    for k = 1, 11 do BG.read(inp, 100.2 + k / 60) end
    eq(inp.dead, true, "captured = dead with hp > 0"); near(inp.hp, 900, "hp left")
    eq(BG.select(100.5), nil, "a captured monster is never selected again")
    for k = 1, 12 do BG.read(inp, 108.0 + k / 60) end
    eq(inp.ok, false, "dropped after the dead hold")
    -- a model fed with this drains to 0 and fades
    local KM = require("DevilHunterWilds.boss_model")
    local st = KM.new()
    local mi = { ok = true, on = true, game_shows = true, id = 21, hp = 900, hp_max = 6000, dead = false, has_st = false, name = "" }
    for k = 0, 60 do KM.update(st, mi, k / 60) end
    mi.dead = true
    for k = 61, 60 * 6 do KM.update(st, mi, k / 60) end
    eq(st.view.visible, false, "the bar drained and faded")
    BG.src.hit = real_hit
end)

case("the cache forgets monsters not selected for 60 s (seamless field: no scene change)", function()
    local A, B = fake_enemy(31, 100, 100), fake_enemy(32, 100, 100)
    local pick = A
    BG.src.lock = function() return pick, nil end
    BG.reset()
    local inp = {}
    BG.read(inp, 0.0); eq(inp.id, 31, "A")
    pick = B
    for k = 1, 11 do BG.read(inp, 1.0 + k / 60) end; eq(inp.id, 32, "B")
    eq(BG.cache_size(), 2, "both cached")
    for k = 1, 11 do BG.read(inp, 70.0 + k / 60) end
    eq(BG.cache_size(), 1, "A forgotten after 60 s, the selected one kept")
    BG.src.lock = function() return nil end
end)

case("reads of a selected monster allocate nothing per frame; the status line is built only when asked", function()
    local A = fake_enemy(41, 4321, 9000)
    BG.src.lock = function() return A, nil end
    BG.reset()
    local inp = {}
    for k = 1, 30 do BG.read(inp, 200.0 + k / 60) end
    eq(inp.id, 41, "selected")
    check(BG.status():find("4321 / 9000", 1, true) ~= nil, "status: " .. BG.status())
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for k = 31, 630 do BG.read(inp, 200.0 + k / 60) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    print(("        (600 reads of a selected monster: %.1f KB)"):format(grown))
    check(grown < 4, ("600 reads allocated %.1f KB"):format(grown))
    BG.src.lock = function() return nil end
    BG.reset(); eq(BG.status(), "none", "status after a reset")
end)

case("WildsHUD's config is only read: on when either monster bar is enabled", function()
    local data
    json = { load_file = function(path) check(path == "WildsHUD/config.json", "path " .. path); return data end }
    data = nil; eq(BG.wildshud_on(), false, "no file")
    data = { monster_hp_enabled = false, monster_stamina_enabled = false }; eq(BG.wildshud_on(), false, "both off")
    data = { monster_hp_enabled = true, monster_stamina_enabled = false }; eq(BG.wildshud_on(), true, "health on")
    data = { monster_hp_enabled = false, monster_stamina_enabled = true }; eq(BG.wildshud_on(), true, "stamina on")
    check(json.dump_file == nil, "never writes")
end)

-- ---------------------------------------------------------------- drawing against a fake d2d
local SW, SH = 2560, 1440
local N, last, rects, texts = 0, {}, {}, 0
local fills = {}   -- d2d.fill_rect calls of the last draw: { x, y, w, h, colour }
d2d = {
    Image = { new = function(path) return { path = path } end },
    Font = { new = function() return { measure = function(self, s) return #s * 13, 34 end } end },
    fill_rect = function(x, y, w, h, col) fills[#fills + 1] = { x, y, w, h, col } end,
    surface_size = function() return SW, SH end,
    text = function(font, msg, x, y, col) texts = texts + 1; text_x, text_y = x, y end,
    image = function(im, x, y, w, h, a)
        if a ~= nil and (a > 1 or a < 0) then error("alpha out of range: " .. tostring(a)) end
        if x ~= x or y ~= y or w ~= w or h ~= h or w <= 0 or h <= 0 then error("bad rect for " .. im.path) end
        N = N + 1
        last[N] = im.path
        rects[N] = rects[N] or {}
        rects[N][1], rects[N][2], rects[N][3], rects[N][4] = x, w, y, h
    end,
}
local HB = require("DevilHunterWilds.hud_boss")
-- 0.2.2: images load through images.lua. No index here (every path loads as itself); init() = a fresh registration with
-- the set loaded now, as after a fight's preload.
local IM = require("DevilHunterWilds.images")
IM.set_index(nil)
local function init() IM.reset(); HB.init(); IM.preload(); return HB.counts() end
local cfg = { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = true, boss_stamina = true }
local function draw(view, c)
    N, texts = 0, 0
    for i = #fills, 1, -1 do fills[i] = nil end
    for i = #last, 1, -1 do last[i] = nil end
    HB.draw(view, c or cfg)
    return N
end
local function count(pat) local n = 0 for i = 1, N do if last[i]:find(pat) then n = n + 1 end end return n end

case("images: every name is loaded once; a missing file is counted and skipped", function()
    local loaded, missing = init()
    eq(missing, 0, "missing")
    eq(loaded, 4 * (8 + 7 + 64) + 2 + 7 + 2, "4 colours x (8 + 7 + 64) + body + edge + 7 ailment icons + 2 capture marks")
    local real = d2d.Image.new
    d2d.Image.new = function() return nil end
    local l2, m2 = init()
    eq(l2, 0, "none loaded"); eq(m2, 4 * 79 + 2 + 7 + 2, "all missing")
    local st = new_state(); eq(draw(st.view), 0, "nothing drawn without images, no error")
    d2d.Image.new = real
    init()
end)

case("draw counts: full, a hit, a big chunk, tired, and the worst case within the budget of 40", function()
    local function view_of(t, setup)
        local st, inp = new_state(t)
        if setup then setup(st, inp) end
        return st.view
    end
    local full = draw(view_of())
    check(count("boss_body") == 2 and count("/boss_p8") == 1 and count("mstam_p8") == 1, "body x2, prefix 8 for both bars")
    eq(count("boss_fill_edge"), 0, "no edge glow at full"); eq(texts, 6, "the name: shadow, 4 outline copies, the text")
    local hit = draw(view_of({}, function(st, inp) inp.hp = 700; frame(st, inp) end))
    check(count("boss_chunk_") > 0 and count("boss_fill_edge") == 1, "hit: chunk and edge glow")
    local big = draw(view_of({ hp = 990, st = 1190 }, function(st, inp) inp.hp = 300; frame(st, inp) end))
    local tired = draw(view_of({ tired = true, tired_left = 12, tired_len = 40 }))
    check(count("mtired_") > 0 and count("mstam_") == 0, "tired colour instead")
    -- worst: chunk ends just before a prefix boundary, fill and stamina just below one: 7 slices + partial everywhere
    local worst = 0
    for k = 1, 63 do
        for _, hp in ipairs({ 1000 * (k + 0.5) / 64 - 0.2, 1000 * (k + 0.9) / 64 }) do
            local v = view_of({ st = 1200 * ((k % 8) * 8 + 7.9) / 64 / 1 * 0.999 }, function(st, inp) inp.hp = hp - 40; frame(st, inp) end)
            worst = math.max(worst, draw(v))
        end
    end
    print(("        draws: full %d, hit %d, big chunk %d, tired %d, worst of a sweep %d (budget 40)"):format(full, hit, big, tired, worst))
    check(worst <= 40, "within the budget: " .. worst)
    -- the default (since the v2 pieces) draws only slices, from the fill's end; the other mode draws the full layer
    local v = view_of({}, function(st, inp) inp.hp = 700; frame(st, inp) end)
    draw(v)
    check(count("boss_chunk_p") + count("boss_chunk_q") == 1, "a chunk of 30 % (19 slices) is over CHUNK_SLICES_MAX: full layer")
    v = view_of({}, function(st, inp) inp.hp = 900; frame(st, inp) end)
    draw(v); check(count("boss_chunk_p") == 0 and count("boss_chunk_q") == 0, "10 %: slices only")
    eq(count("boss_chunk_f"), 64 - math.floor(0.9 * 64), "from the fill's slice (57) to the end (63)")
    HB.CHUNK_FULL = true
    draw(v); check(count("boss_chunk_p") + count("boss_chunk_q") == 1, "full mode: the prefix")
    HB.CHUNK_FULL = false
end)

case("tiling: every inner edge on a whole pixel, pieces touching, for the fill, the chunk and the stamina at many values", function()
    local worst = 0
    local function inner_edges(pat, what)
        local xs = {}
        for i = 1, N do if last[i]:find(pat) then xs[#xs + 1] = i end end
        for n = 2, #xs do
            local a, b = rects[xs[n - 1]], rects[xs[n]]
            local e = a[1] + a[2]
            check(math.abs(e - math.floor(e + 0.5)) < 1e-9, what .. ": inner edge on a whole pixel (" .. e .. ")")
            check(a[1] == math.floor(a[1]), what .. ": integer start")
            worst = math.max(worst, math.abs(e - b[1]))
        end
    end
    for k = 1, 299 do
        local st, inp = new_state({ st = 1200 * k / 300 })
        inp.hp = 1000 * k / 300 - 90; frame(st, inp); inp.hp = 1000 * k / 300; clock = clock + 5
        frame(st, inp)          -- the chunk is gone: plain fill
        draw(st.view)
        inner_edges("/boss_[qf]%d", "fill"); inner_edges("mstam_[qf]%d", "stamina")
    end
    for k = 1, 299 do
        local st, inp = new_state({ hp = 1000 })
        inp.hp = 1000 * k / 300; frame(st, inp)
        draw(st.view)
        inner_edges("/boss_[qf]%d", "fill"); inner_edges("boss_chunk_[qf]%d", "chunk")
    end
    check(worst < 1e-9, ("pieces off by %.3f px"):format(worst))
end)

case("draw: position and size follow the settings; the name is optional; no allocation per draw", function()
    local st = new_state({ hp = 500 })
    draw(st.view, { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = false, boss_stamina = false })
    eq(texts, 0, "no name"); eq(count("mstam_"), 0, "no stamina"); eq(count("boss_body"), 1, "one body")
    -- the fill spans boss_w % of the screen, centred on boss_x
    local first, lastp
    for i = 1, N do if last[i]:find("/boss_p") or last[i]:find("/boss_q") then first = rects[i] end end
    draw(st.view)
    -- body: centred piece
    local body
    for i = 1, N do if last[i]:find("boss_body") then body = rects[i]; break end end
    local fill_l = body[1] + bars.X0 * body[2]
    local fill_r = body[1] + bars.X1 * body[2]
    near(fill_r - fill_l, 0.48 * SW, "fill span = 48 % of the width", 1.5)
    near((fill_l + fill_r) / 2, 0.5 * SW, "centred on boss_x", 1.5)
    near(body[3] + 128 * SH / 1080 / 2, 0.94 * SH, "centre line at boss_y", 1.0)
    check(rects[1][3] > 0, "on screen")
    local hidden = M.new(); eq(draw(hidden.view), 0, "hidden view draws nothing")
    for _ = 1, 50 do draw(st.view, cfg) end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 3000 do N = 0; HB.draw(st.view, cfg) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 50, ("3000 draws allocated %.1f KB"):format(grown))
    print(("        (3000 draws: %.1f KB)"):format(grown))
end)

case("layout: the stamina bar is small, under the name, above the health bar, left-aligned with the health fill", function()
    local st = new_state({ hp = 500, st = 600 })
    draw(st.view)
    local hb, sb
    for i = 1, N do
        if last[i]:find("boss_body") then if hb then sb = rects[i] else hb = rects[i] end end
    end
    check(hb and sb, "two bodies")
    local hbh, sbh = 128 * SH / 1080, math.floor(128 * SH / 1080 * 0.30 + 0.5)
    near(sb[2], hb[2] * 0.30, "30 % of the health bar's width", 1e-6)
    near(sb[1] + bars.X0 * sb[2], hb[1] + bars.X0 * hb[2], "fill starts line up", 1.0)
    local h_fill_top = hb[3] + hbh * 34 / 128
    local s_fill_top, s_fill_bot = sb[3] + sbh * 34 / 128, sb[3] + sbh * 89 / 128
    check(s_fill_bot < h_fill_top and h_fill_top - s_fill_bot < 0.1 * hbh, "stamina fill just above the health fill")
    check(text_y + 26 * 1.3 <= s_fill_top, "the name's line above the stamina fill")
    near(text_x, hb[1] + bars.X0 * hb[2], "name at the fill's left end", 1e-6)
    check(sb[3] > 0, "on screen")
    -- no stamina: the name stays at its place above the health bar
    draw(st.view, { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = true, boss_stamina = false })
    check(text_y + 26 * 1.3 <= h_fill_top, "name above the health fill without stamina")
end)

local function ail_list(spec)
    local t = {}
    for i, k in ipairs({ "paralyse", "sleep", "blast", "stun", "poison", "tired", "capture" }) do
        local e = spec[k] or {}
        t[i] = { key = k, on = e.on or false, f = e.f or 0.0, left = e.left or 0.0, len = e.len or 0.0, at = e.at or 0.0 }
    end
    return t
end
local function icons()
    local out = {}
    for i = 1, N do local k = last[i]:match("ail_(%a+)%.png") if k then out[#out + 1] = { k = k, x = rects[i][1], y = rects[i][3], w = rects[i][2] } end end
    return out
end

case("0.2.4: the name and the ailment icons scale with the screen height (1440p unchanged)", function()
    local st = new_state({ hp = 500, st = 600 })
    st.view.ail = ail_list({ poison = { f = 0.4 } })
    st.view.t = 0
    local sizes, new0, sw0, sh0 = {}, d2d.Font.new, SW, SH
    d2d.Font.new = function(name, size, ...) sizes[#sizes + 1] = size; return new0(name, size, ...) end
    local icon = {}
    for _, h in ipairs({ 1440, 1080, 2160 }) do
        SW, SH = h * 16 // 9, h
        HB.init(); IM.preload()
        draw(st.view); draw(st.view)
        icon[h] = icons()[1].w
    end
    d2d.Font.new, SW, SH = new0, sw0, sh0
    eq(table.concat(sizes, ","), "26,20,39", "one font per size, made once")
    near(icon[1080] / icon[1440], 0.75, "1080p icons", 0.05); near(icon[2160] / icon[1440], 1.5, "4K icons", 0.05)
    init()
end)

case("ailments: only started or active ones, in order; next to the name, or centred on its line without it", function()
    local st = new_state({ hp = 500, st = 600 })
    st.view.ail = ail_list({ poison = { f = 0.4 }, sleep = { f = 0.005 }, stun = { on = true, left = 3, len = 6, at = 0 } })
    st.view.t = 0
    draw(st.view)
    local ic = icons()
    eq(#ic, 2, "stun (active) and poison (40 %); sleep at 0.5 % is hidden")
    eq(ic[1].k, "stun", "boss_game order: stun before poison"); eq(ic[2].k, "poison", "then poison")
    local name_x = text_x
    near(ic[1].x, name_x + #st.view.name * 13 + 26 * 0.55, "the row starts after the measured name", 1e-6)
    check(ic[2].x > ic[1].x + ic[1].w, "icons side by side")
    check(math.abs((ic[1].y + ic[1].w * 0.5) - (text_y + 26 * 1.3 * 0.5)) < 26 * 0.3, "centred on the name's line")
    -- gauges: back + fill per icon; the active one shows the time left (3 of 6 s = half), the other its buildup
    eq(#fills, 4, "two backs, two fills")
    near(fills[2][3], fills[1][3] * 0.5, "stun: half its time left", 1e-6)
    near(fills[4][3], fills[3][3] * 0.4, "poison: 40 % built up", 1e-6)
    check(fills[2][5] & 0xFFFFFF ~= fills[4][5] & 0xFFFFFF, "active and buildup gauges differ in colour")
    -- time passes between reads: the active timer is extrapolated from .at
    st.view.t = 1.5
    draw(st.view)
    near(fills[2][3], fills[1][3] * 0.25, "1.5 s later: a quarter left", 1e-6)
    -- name off: the row takes the name's place
    local c2 = { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = false, boss_stamina = true }
    draw(st.view, c2)
    eq(texts, 0, "no name drawn")
    local ic2 = icons()
    local body
    for i = 1, N do if last[i]:find("boss_body") then body = rects[i]; break end end
    local centre = body[1] + (bars.X0 + bars.X1) * 0.5 * body[2]
    near((ic2[1].x + ic2[#ic2].x + ic2[#ic2].w) * 0.5, centre, "the row centred over the bar's fill", 1e-6)
    check(math.abs(ic2[1].y - ic[1].y) < 1e-6, "same line as with the name")
    -- setting off: no icons, no gauges
    c2.boss_ailments = false
    draw(st.view, c2)
    eq(#icons(), 0, "boss_ailments off: no icons"); eq(#fills, 0, "no gauges")
    -- nothing built up: nothing drawn
    st.view.ail = ail_list({})
    draw(st.view)
    eq(#icons(), 0, "no ailments: no row")
end)

case("ailments: the test loop builds, triggers and clears them; the other monster has none", function()
    local st, inp = M.new(), {}
    local seen = {}
    for k = 0, 399 do
        local t = k * 0.1
        M.test_inputs(inp, t)
        if inp.ail then for _, e in ipairs(inp.ail) do if e.on or e.f > 0.01 then seen[e.key] = true end end end
        if t >= 26 and t < 30 then for _, e in ipairs(inp.ail) do check(not e.on and e.f == 0, "other monster: none") end end
    end
    check(seen.poison and seen.paralyse and seen.stun and seen.blast and seen.tired and seen.capture, "the loop shows six ailments")
end)

case("capture mark: a glass-shard image at the threshold, only while capturable and with the setting on (2026-12-16)", function()
    local st = new_state({ hp = 150 })
    local function marks(name) return count(name) end
    st.view.cap_on, st.view.cap_t = false, 0.2
    draw(st.view); eq(marks("capture_mark"), 0, "not capturable: no mark")
    st.view.cap_on = true
    draw(st.view)
    eq(marks("capture_mark_light"), 1, "default: the light shard")
    local body, mk
    for i = 1, N do
        if last[i]:find("boss_body") and not body then body = rects[i] end
        if last[i]:find("capture_mark") then mk = rects[i] end
    end
    local want = body[1] + (bars.X0 + 0.2 * (bars.X1 - bars.X0)) * body[2]
    near(mk[1] + mk[2] * 0.5, want, "centred at 20 % of the fill", 1.0)
    local bh = 128 * SH / 1080
    near(mk[4], bh * HB.CAP_SCALE, "CAP_SCALE x the bar's height (the bar's own height is rounded)", 1.0)
    do
        local KMod = require("DevilHunterWilds.boss_model")
        local inp = KMod.test_inputs({}, 5.0, true)
        check(inp.hp == 180.0 and inp.cap_on and inp.cap_t == 0.25 and #inp.ail == 0, "low HP test: still, 18 %, capturable at 25 %, no ailments")
    end
    near(mk[3] + mk[4] * (34 + 89) / 256, body[3] + bh * (34 + 89) / 256, "its fill middle on the bar's fill middle", 1.0)
    draw(st.view, { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = true, boss_stamina = true, boss_capture = false })
    eq(marks("capture_mark"), 0, "setting off: no mark")
    local cfg = { boss_x = 50, boss_y = 94, boss_w = 48, boss_h = 1.0, boss_name = true, boss_stamina = true, boss_capture = true }
    cfg.boss_capture_style = "dark"
    draw(st.view, cfg); eq(marks("capture_mark_dark"), 1, "dark: the dark shard")
    for _, old in ipairs({ "subtle", "bold" }) do
        cfg.boss_capture_style = old
        draw(st.view, cfg); eq(marks("capture_mark_dark"), 1, old .. " (an old saved value): dark")
    end
    cfg.boss_capture_style = "bright"
    draw(st.view, cfg); eq(marks("capture_mark_light"), 1, "bright (old): light")
    cfg.boss_capture_style = "nonsense"
    draw(st.view, cfg); eq(marks("capture_mark_light"), 1, "unknown style: light")
end)

case("an area load destroys the selected monster: never called again, the selection drops quietly (2026-12-16)", function()
    local inp = BG.new_input and BG.new_input() or {}
    local E = fake_enemy(21, 100, 100)
    BG.src.lock = function() return E, nil end
    BG.retry(); BG.reset()
    check(BG.read(inp, 100.0), "selected and read")
    E.gone = true                 -- its GameObject is invalid now; any call into its components would fault
    local nlogs = #errors_logged
    for i = 1, 30 do BG.read(inp, 100.0 + i / 60) end   -- the stub health manager errors if it is called
    check(not BG.failed, "no failures counted"); eq(#errors_logged, nlogs, "nothing logged")
    BG.src.lock = function() return nil end
    BG.reset()
end)

print(("boss_test: %d cases ok"):format(cases))
