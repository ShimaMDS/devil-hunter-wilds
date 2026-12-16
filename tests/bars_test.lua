-- Tests of the DMC5 health and stamina bars (builder B, B3 part 1): bars_model.lua (pure), hud_bars.lua against a fake d2d
-- that counts draw calls, and bars_game.lua's panel logic against a fake control tree.
-- Run from .claude\dhw:  lua54 tests\bars_test.lua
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

local M = require("DevilHunterWilds.bars_model")

-- a state with a hunter at full health, stamina full, the block fully faded in
local function inputs(t)
    local i = { ok = true, on = true, game_shows = true, hp = 100.0, red = 100.0, max = 100.0, max_nom = 100.0,
        st = 100.0, st_max = 100.0, tough = 0.0, tough_max = 0.0, heat = false, cold = false, danger = false, low_pct = 25 }
    for k, v in pairs(t or {}) do i[k] = v end
    return i
end
local clock = 0.0
local function new_state(t)
    local st = M.new()
    local inp = inputs(t)
    clock = 0.0
    for _ = 1, 60 do clock = clock + 1 / 60; M.update(st, inp, clock) end   -- 1 s: faded in, nothing pending
    return st, inp
end
local function run(st, inp, seconds)
    local n = math.floor(seconds * 60 + 0.5)
    for _ = 1, n do clock = clock + 1 / 60; M.update(st, inp, clock) end
end
local function frame(st, inp) clock = clock + 1 / 60; M.update(st, inp, clock) end

-- ---------------------------------------------------------------- cells
case("cell_value: row 1 is 10 HP per cell, row 2 is 5 HP per cell above 100", function()
    near(M.cell_value(100, 0), 1, "full"); near(M.cell_value(100, 9), 1, "last")
    near(M.cell_value(55, 5), 0.5, "half of cell 5"); near(M.cell_value(55, 6), 0, "empty beyond")
    near(M.cell_value(55, 4), 1, "full below"); near(M.cell_value(0, 0), 0, "zero")
    near(M.cell_value2(100, 0), 0, "row 2 empty at 100"); near(M.cell_value2(102.5, 0), 0.5, "row 2 half")
    near(M.cell_value2(150, 9), 1, "row 2 full at 150"); near(M.cell_value2(200, 9), 1, "clamped above 150")
    near(M.cell_fill(125, 14), 1, "cell 14 = row 2 cell 4 (120..125)"); near(M.cell_fill(125, 15), 0, "cell 15 empty")
    eq(M.step_of(0), 0, "step 0"); eq(M.step_of(1), 32, "step 32"); eq(M.step_of(0.5), 16, "step 16"); eq(M.step_of(0.01), 0, "tiny = 0")
    eq(M.step_of(0.02), 1, "0.02 -> 1")
end)

case("row 2 count at max 100 / 125 / 150, and the cells it shows", function()
    eq(M.row2_count(100), 0, "100"); eq(M.row2_count(125), 5, "125"); eq(M.row2_count(150), 10, "150"); eq(M.row2_count(101), 1, "101")
    eq(M.row2_count(200), 10, "clamped"); eq(M.row2_count(80), 0, "below 100")
    local st, inp = new_state({ hp = 125, red = 125, max = 125, max_nom = 125 })
    local v = st.view
    for i = 1, 10 do near(v.cell_a[i], 1, "row 1 cell " .. i) end
    for i = 11, 15 do near(v.cell_a[i], 1, "row 2 cell " .. i .. " shown") end
    for i = 16, 20 do near(v.cell_a[i], 0, "row 2 cell " .. i .. " hidden") end
    for i = 1, 15 do eq(v.s_hp[i], 32, "full cell " .. i) end
    eq(v.s_hp[16], 0, "empty beyond")
    local st2 = new_state({ hp = 150, red = 150, max = 150, max_nom = 150 })
    for i = 11, 20 do near(st2.view.cell_a[i], 1, "150: cell " .. i) end
end)

case("row 2 cells fade in over 20 frames when the max grows, and out when it drops", function()
    local st, inp = new_state()
    near(st.view.cell_a[11], 0, "row 2 off")
    inp.hp, inp.red, inp.max, inp.max_nom = 150, 150, 150, 150
    frame(st, inp)
    check(st.view.cell_a[11] > 0 and st.view.cell_a[11] < 0.2, "starts fading in")
    run(st, inp, 10 / 60); check(st.view.cell_a[11] > 0.4 and st.view.cell_a[11] < 0.7, "half way after 10 frames")
    run(st, inp, 11 / 60); near(st.view.cell_a[11], 1, "full after 20 frames")
    inp.hp, inp.red, inp.max, inp.max_nom = 100, 100, 100, 100
    run(st, inp, 21 / 60); near(st.view.cell_a[11], 0, "faded out (cell count 0)")
end)

case("max-HP loss: the lost cells are locked, never filled", function()
    local st = new_state({ hp = 70, red = 70, max = 70, max_nom = 100 })
    local v = st.view
    for i = 1, 7 do check(not v.locked[i], "cell " .. i .. " usable") end
    for i = 8, 10 do check(v.locked[i], "cell " .. i .. " locked"); eq(v.s_hp[i], 0, "no fill in a locked cell") end
    eq(v.s_hp[7], 32, "cell 7 full")
    -- a loss that reaches into row 2 (max 140 of 150): row 2's last cells lock
    local st2 = new_state({ hp = 140, red = 140, max = 140, max_nom = 150 })
    for i = 11, 18 do check(not st2.view.locked[i], "row 2 cell " .. i) end
    check(st2.view.locked[19] and st2.view.locked[20], "row 2 cells 19-20 locked")
    check(st2.view.cell_a[20] > 0.99, "still shown (dark)")
    -- no debuff: nothing locked
    local st3 = new_state()
    for i = 1, 10 do check(not st3.view.locked[i], "unlocked " .. i) end
    near(st3.view.cell_a[11], 0, "row 2 not shown at 100 (so its lock never draws)")
end)

-- ---------------------------------------------------------------- damage
case("a hit: the chunk spans [red, prev], holds 1.5 s, drains over 2.5 s, gone at 4.0 s", function()
    local st, inp = new_state()
    inp.hp, inp.red = 60, 85        -- 100 -> 60 with 25 recoverable
    frame(st, inp)
    local v = st.view
    check(v.chunk_on, "chunk on"); near(v.chunk_hi, 100, "top is the previous health")
    eq(v.s_lost[10], 32, "lost drawn above the red part (cell 10: 90..100)")
    check(v.s_red[7] > 0 and v.s_red[8] > 0, "red covers cells 7 and 8 (60..85)")
    eq(v.s_red[10], 0, "red does not reach cell 10")
    eq(v.s_hp[6], 32, "health cells 1..6 full"); eq(v.s_hp[7], 0, "health ends at 60")
    near(v.glow_a, 1.0, "bright glow while the chunk lives")
    run(st, inp, 1.4); near(v.chunk_hi, 100, "still held at ~1.45 s")
    run(st, inp, 1.0)
    check(v.chunk_hi < 100 and v.chunk_hi > 85, "draining after the hold")
end)

case("chunk timing is exact: held until 1.5 s, linear to red at 4.0 s", function()
    local st, inp = new_state()
    local t0 = clock + 1 / 60
    inp.hp, inp.red = 60, 85
    frame(st, inp)                          -- hit seen at t0
    local v = st.view
    while clock < t0 + 1.49 do frame(st, inp) end
    near(v.chunk_hi, 100, "held at 1.49 s")
    while clock < t0 + 2.75 do frame(st, inp) end    -- 1.25 s into a 2.5 s drain = half of 15
    near(v.chunk_hi, 100 - 15 * (clock - t0 - 1.5) / 2.5, "linear")
    check(v.chunk_on, "alive at 2.75 s")
    while clock < t0 + 3.99 do frame(st, inp) end
    check(v.chunk_on and v.chunk_hi < 86, "almost gone at 3.99 s")
    while clock < t0 + 4.02 do frame(st, inp) end
    check(not v.chunk_on, "gone at 4.0 s")
    eq(v.s_lost[10], 0, "no lost fill after"); near(v.glow_a, 0.6, "normal glow again")
end)

case("a second hit replaces the chunk (DMC5's rule), it does not add", function()
    local st, inp = new_state()
    inp.hp, inp.red = 80, 80; frame(st, inp)              -- chunk [80, 100]
    run(st, inp, 1.0)
    inp.hp, inp.red = 70, 70; frame(st, inp)              -- chunk [70, 80]
    near(st.view.chunk_hi, 80, "replaced: top = 80, not 100")
    eq(st.view.s_lost[10], 0, "cell 10 no longer lost"); check(st.view.s_lost[8] > 0, "cell 8 lost (70..80 is cell 8's top part)")
    -- the 1.5 s hold restarted at the second hit
    run(st, inp, 1.4); near(st.view.chunk_hi, 80, "second chunk still held")
end)

case("an instant heal rolls up at HEAL_FILL_RATE; gradual heals and damage draw at once; red lags with it", function()
    local st, inp = new_state({ hp = 97, red = 97, max = 150, max_nom = 150 })
    local v = st.view
    inp.hp, inp.red = 149.5, 149.5; frame(st, inp)       -- +52.5 in one frame (heal trace 2026-12-14)
    check(v.s_hp[10] > 0 and v.s_hp[10] < 32 and v.s_hp[11] == 0, "first frame: still about 97.7, row 2 empty")
    for i = 1, 20 do check(v.s_red[i] == 0, "no red drawn in the gap, cell " .. i) end
    check(v.heal_a > 0.9, "the heal band / flash still fire from the real jump")
    run(st, inp, 0.5)                                      -- 97 + 40 * 0.5167 = 117.7
    eq(v.s_hp[13], 32, "cell 13 (110..115) full after 0.5 s"); eq(v.s_hp[15], 0, "cell 15 (120..125) not yet")
    run(st, inp, 0.9)
    eq(v.s_hp[20], M.step_of(0.9), "reaches 149.5 after ~1.3 s (cell 20: 145..150 at 0.9)")
    -- gradual heal below the rate: drawn exactly
    local st2, inp2 = new_state({ hp = 40, red = 40 })
    for _ = 1, 60 do inp2.hp = inp2.hp + 0.3; inp2.red = inp2.hp; frame(st2, inp2) end    -- 18 HP/s
    eq(st2.view.s_hp[5], 32, "58 HP: cell 5 full"); eq(st2.view.s_hp[6], M.step_of(0.8), "cell 6 at 0.8")
    -- damage during a roll-up: drawn at once
    inp.hp, inp.red = 60, 60; frame(st, inp)
    eq(v.s_hp[6], 32, "60 at once"); eq(v.s_hp[7], 0, "nothing above 60")
    -- a new hunter (ok = false, then a value): no roll-up
    inp.ok = false; frame(st, inp); inp.ok = true; inp.hp, inp.red = 150, 150; frame(st, inp)
    eq(v.s_hp[20], 32, "snaps after a reset")
end)

case("regen +1 HP does not flash; a hit flashes the damage cells; a potion (+40) flashes heal on the right cells", function()
    local st, inp = new_state({ hp = 50, red = 80 })
    inp.hp = 51; frame(st, inp)
    for i = 1, 20 do check(st.view.f_heal[i] == 0 and st.view.f_dmg[i] == 0, "no flash from regen, cell " .. i) end
    check(not st.view.chunk_on, "no chunk from regen"); eq(st.view.heal_a, 0, "no heal band")
    inp.hp = 91; frame(st, inp)             -- +40: potion
    local v = st.view
    check(v.heal_a > 0.9, "heal band on")
    for i = 6, 9 do check(v.f_heal[i] > 0.9, "heal flash on cell " .. i) end   -- 51..91 overlaps cells 6 (50..60) .. 10 (90..100)
    check(v.f_heal[10] > 0.9, "and cell 10")
    eq(v.f_heal[5], 0, "not on cell 5 (40..50)"); eq(v.f_heal[11], 0, "not on row 2")
    check(v.s_heal[6] > 0 and v.s_heal[9] == 0, "heal steps drawn to the rising fill, not yet the new health")
    run(st, inp, 0.25); eq(v.f_heal[8], 0, "flash over after 11 frames")
    check(v.heal_a > 0 and v.heal_a < 0.5, "band still fading")
    run(st, inp, 0.2); eq(v.heal_a, 0, "band over after 0.4 s")
    -- hit: damage flash on the cells spanning [hp, prev]
    inp.hp, inp.red = 71, 71; frame(st, inp)
    for i = 8, 10 do check(v.f_dmg[i] > 0.9, "damage flash on cell " .. i) end   -- 71..91 = cells 8 (70..80), 9, 10 (90..100)
    eq(v.f_dmg[7], 0, "not on cell 7")
    run(st, inp, 0.25); eq(v.f_dmg[8], 0, "damage flash over after 11 frames")
end)

case("a tiny drop (< 0.5) or a missing chunk (< 0.3) makes nothing", function()
    local st, inp = new_state()
    inp.hp, inp.red = 99.7, 99.7; frame(st, inp)
    check(not st.view.chunk_on, "no chunk for 0.3")
    local st2, inp2 = new_state()
    inp2.hp, inp2.red = 99.0, 99.0; frame(st2, inp2)
    check(st2.view.chunk_on, "1 HP is a hit")
end)

-- ---------------------------------------------------------------- pulses
case("low HP and danger pulse the health; red pulses only with danger", function()
    local st, inp = new_state({ hp = 20, red = 20 })     -- 20 % <= 25 %
    local lo, hi = 2, -1
    for _ = 1, 60 do
        frame(st, inp)
        lo, hi = math.min(lo, st.view.hp_a), math.max(hi, st.view.hp_a)
        near(st.view.red_a, 1.0, "red steady without danger")
    end
    check(lo < 0.15 and hi > 0.95, ("pulse swings 1 -> 0.1 (%.2f .. %.2f)"):format(lo, hi))
    near(M.pulse(0), 1.0, "starts at 1"); near(M.pulse(0.5), 0.1, "0.1 at half a second"); near(M.pulse(1.0), 1.0, "back at 1 s")
    -- not low: steady
    local st2 = new_state({ hp = 60, red = 60 })
    near(st2.view.hp_a, 1.0, "no pulse at 60 %"); check(not st2.view.pulsing, "not pulsing")
    -- danger at full health
    local st3, inp3 = new_state({ danger = true })
    local rlo = 2
    for _ = 1, 60 do frame(st3, inp3); rlo = math.min(rlo, st3.view.red_a) end
    check(rlo < 0.15, "red pulses with danger"); check(st3.view.pulsing, "pulsing at full HP")
    -- the threshold is the setting
    local st4 = new_state({ hp = 40, red = 40, low_pct = 50 })
    check(st4.view.pulsing, "40 % pulses when the threshold is 50")
    local st5 = new_state({ hp = 25, red = 25, low_pct = 24 })
    check(not st5.view.pulsing, "25 % does not pulse when the threshold is 24")
end)

case("heat and cold pulse between 0.15 and 0.6", function()
    local st, inp = new_state({ heat = true, cold = true })
    local lo, hi = 2, -1
    for _ = 1, 80 do frame(st, inp); lo = math.min(lo, st.view.heat_a); hi = math.max(hi, st.view.heat_a) end
    check(lo >= 0.149 and lo < 0.2 and hi <= 0.601 and hi > 0.55, ("heat alpha %.2f .. %.2f"):format(lo, hi))
    check(st.view.cold_a >= 0.149, "cold pulses")
    local st2 = new_state()
    eq(st2.view.heat_a, 0, "no heat"); eq(st2.view.cold_a, 0, "no cold")
end)

-- ---------------------------------------------------------------- stamina
case("exhausted hysteresis: 0 sets it, 25 % keeps it, 30 % clears it", function()
    local st, inp = new_state()
    check(not st.view.exhausted, "fine at full"); eq(st.view.st_main, 1, "normal fill")
    inp.st = 0; frame(st, inp)
    check(st.view.exhausted, "set at 0"); eq(st.view.st_main, 2, "exhaust fill")
    inp.st = 25; frame(st, inp)
    check(st.view.exhausted, "still on at 25 %")
    inp.st = 29.9; frame(st, inp); check(st.view.exhausted, "still on at 29.9 %")
    inp.st = 30; frame(st, inp); check(not st.view.exhausted, "off at 30 %"); eq(st.view.st_main, 1, "normal again")
    inp.st = 0.5; frame(st, inp); check(st.view.exhausted, "0.5 sets it")
    -- the exhausted fill pulses
    inp.st = 10
    local lo = 2
    for _ = 1, 60 do frame(st, inp); lo = math.min(lo, st.view.st_a) end
    check(lo < 0.15, "exhausted fill pulses")
    -- max 150
    local st2, inp2 = new_state({ st = 140, st_max = 150 }); inp2.st = 0; frame(st2, inp2); inp2.st = 44; frame(st2, inp2)
    check(st2.view.exhausted, "44 of 150 (< 30 % = 45) still exhausted")
    inp2.st = 45; frame(st2, inp2); check(not st2.view.exhausted, "45 of 150 clears")
end)

case("stamina prefix / slices for v = 0, 0.13, 0.5, 0.999, 1", function()
    local function parts(v) local p, a, b = M.stamina_parts(v); return p, a, b end
    local p, a, b = parts(0);     eq(p, 0, "0: prefix"); check(b < a, "0: no slices")
    p, a, b = parts(0.13);        eq(p, 1, "0.13: prefix 1"); eq(a, 8, "slices from 8"); eq(b, 7, "to 7 (floor(8.32) - 1): none"); check(b < a, "none")
    p, a, b = parts(0.2);         eq(p, 1, "0.2: prefix 1"); eq(a, 8, "from 8"); eq(b, 11, "floor(12.8) - 1 = 11 (4 slices)")
    p, a, b = parts(0.5);         eq(p, 4, "0.5: prefix 4"); eq(a, 32, "from 32"); check(b < a, "no slices (32 slices already in the prefix)")
    p, a, b = parts(0.999);       eq(p, 7, "0.999: prefix 7"); eq(a, 56, "from 56"); eq(b, 62, "to 62 (7 slices)")
    p, a, b = parts(1);           eq(p, 8, "1: prefix 8"); check(b < a, "none")
    p, a, b = parts(1.7);         eq(p, 8, "clamped")
    -- through the model
    local st = new_state({ st = 50, st_max = 100 })
    eq(st.view.st_p, 4, "view prefix"); near(st.view.edge_v, 0.5, "edge position"); near(st.view.edge_a, 1, "edge shown")
    local st1 = new_state(); near(st1.view.edge_a, 0, "no edge at full")
    local st0 = new_state({ st = 0 }); near(st0.view.edge_a, 0, "no edge at 0")
    -- slice columns: contiguous, 1 px overlap, covering x0*W .. x1*W
    local c0, n = M.slice_cols(0); eq(c0, 26, "first slice starts at the art's cut (STEPS.md: 26 = round(x0*W))")
    local c8 = M.slice_cols(8); eq(c8, 149, "slice 8 starts at prefix cut p1 (149)")
    local c63, n63 = M.slice_cols(63); eq(c63, 997, "last slice start"); eq(n63, 17, "last slice width")
    local prev_end
    for j = 0, 63 do
        local c, k = M.slice_cols(j)
        if prev_end then eq(c, prev_end - 1, "slice " .. j .. " starts 1 px before the previous one ends (overlap)") end
        check(k >= 15 and k <= 18, "slice width " .. k)
        prev_end = c + k
    end
    check(prev_end >= math.floor(M.X1 * M.W), "last slice reaches x1*W")
end)

case("stamina width scale and the tough segment range", function()
    local st = new_state({ st = 100, st_max = 100, tough = 50, tough_max = 50 })
    local v = st.view
    eq(v.st_total, 150, "bar covers 150"); near(v.tough_a, 1, "tough on")
    eq(v.tough_s0, 43, "tough starts at ceil(100/150 * 64) = 43"); eq(v.tough_s1, 63, "to the end")
    eq(v.st_p, 5, "normal fill prefix: floor(0.667 * 8)")
    local st2 = new_state({ st = 100, st_max = 100, tough = 25, tough_max = 50 })
    eq(st2.view.tough_s0, 43, "same start"); eq(st2.view.tough_s1, math.floor((125 / 150) * 64) - 1, "half the tough")
    local st3 = new_state({ st = 100, st_max = 100, tough = 0, tough_max = 50 })
    near(st3.view.tough_a, 0, "no tough stamina left: nothing"); eq(st3.view.st_total, 150, "bar still wide")
    local st4 = new_state({ st = 150, st_max = 150 })
    eq(st4.view.st_total, 150, "150 max: 900 u wide"); eq(st4.view.st_p, 8, "full")
    local st5 = new_state(); eq(st5.view.st_total, 100, "100 max")
end)

-- ---------------------------------------------------------------- fades and lifecycle
case("fade in over 26 frames, out over 10", function()
    local st = M.new()
    local inp = inputs()
    clock = 0.0
    M.update(st, inp, 0.0)
    near(st.view.ga, 0, "starts at 0"); check(not st.view.visible, "hidden")
    for _ = 1, 13 do frame(st, inp) end
    near(st.view.ga, 0.5, "half after 13 frames", 0.02); check(st.view.visible, "visible")
    for _ = 1, 13 do frame(st, inp) end
    near(st.view.ga, 1, "full after 26 frames", 0.001)
    inp.game_shows = false          -- a menu opens
    for _ = 1, 5 do frame(st, inp) end
    near(st.view.ga, 0.5, "half after 5 frames out", 0.02)
    for _ = 1, 6 do frame(st, inp) end
    near(st.view.ga, 0, "gone after 10 frames"); check(not st.view.visible, "invisible")
    inp.game_shows = true; inp.on = false
    for _ = 1, 30 do frame(st, inp) end
    check(not st.view.visible, "the setting off keeps it hidden")
    inp.on = true; inp.ok = false
    for _ = 1, 30 do frame(st, inp) end
    check(not st.view.visible, "no hunter keeps it hidden")
end)

case("a new hunter (ok false -> true) makes no hit or heal from the jump", function()
    local st, inp = new_state()
    inp.ok = false; frame(st, inp)
    inp.ok = true; inp.hp, inp.red = 30, 30; frame(st, inp)
    check(not st.view.chunk_on, "no chunk"); eq(st.view.heal_a, 0, "no heal band")
    for i = 1, 20 do check(st.view.f_dmg[i] == 0 and st.view.f_heal[i] == 0, "no flash " .. i) end
end)

case("glow sits at the health end and only when 0 < hp < max", function()
    local st = new_state({ hp = 55, red = 55 })
    eq(st.view.glow_i, 6, "cell 6"); near(st.view.glow_f, 0.5, "half way")
    local st2 = new_state({ hp = 100, red = 100 }); eq(st2.view.glow_i, 0, "none at full")
    local st3 = new_state({ hp = 0, red = 0 }); eq(st3.view.glow_i, 0, "none at 0")
    local st4 = new_state({ hp = 100, red = 100, max = 150, max_nom = 150 }); eq(st4.view.glow_i, 10, "end of row 1 at 100/150"); near(st4.view.glow_f, 1, "right end")
    local st5 = new_state({ hp = 112.5, red = 112.5, max = 150, max_nom = 150 }); eq(st5.view.glow_i, 13, "row 2 cell 3 (110..115)"); near(st5.view.glow_f, 0.5, "half")
end)

case("the test mode sequence fills a valid input table and stays within ranges", function()
    local st, inp = M.new(), inputs()
    local seen_ph = {}
    for k = 0, 30 * 60 do
        local t = k / 60
        M.test_inputs(inp, t)
        check(inp.max > 0 and inp.hp >= 0 and inp.hp <= inp.max + 1e-9, "hp within max at " .. t)
        check(inp.st >= 0 and inp.st <= inp.st_max, "stamina within max at " .. t)
        M.update(st, inp, t)
        seen_ph[math.floor(t / 3) % 10] = true
    end
    for p = 0, 9 do check(seen_ph[p], "phase " .. p) end
    check(st.view.visible, "visible in test")
end)

case("update allocates nothing over 3000 frames (every kind of event in the mix)", function()
    local st, inp = new_state()
    for k = 1, 600 do clock = clock + 1 / 60; M.test_inputs(inp, clock); M.update(st, inp, clock) end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for k = 1, 3000 do clock = clock + 1 / 60; M.test_inputs(inp, clock); M.update(st, inp, clock) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 5, ("3000 frames allocated %.1f KB"):format(grown))
    print(("        (3000 frames incl. the test sequence: %.2f KB)"):format(grown))
end)

-- ---------------------------------------------------------------- drawing against a fake d2d
local SW, SH = 2560, 1440
local N, last, rects = 0, {}, {}
local alpha_ok = true
d2d = {
    Image = { new = function(path) return { path = path } end },
    surface_size = function() return SW, SH end,
    image = function(im, x, y, w, h, a)
        if a ~= nil and not alpha_ok then error("alpha not accepted") end
        if a ~= nil and (a > 1 or a < 0) then error("alpha out of range: " .. tostring(a)) end
        if x ~= x or y ~= y or w ~= w or h ~= h or w <= 0 or h <= 0 then error("bad rect for " .. im.path) end
        N = N + 1
        last[N] = im.path
        rects[N] = rects[N] or {}
        rects[N][1], rects[N][2] = x, w
    end,
}
local errors_logged = {}
log = { error = function(m) errors_logged[#errors_logged + 1] = m end }
local HB = require("DevilHunterWilds.hud_bars")
-- 0.2.2: images load through images.lua. No index here (every path loads as itself: the counts and paths below are the
-- art's names); init() = a fresh registration with every set loaded now, as after a fight's preload.
local IM = require("DevilHunterWilds.images")
IM.set_index(nil)
local function init() IM.reset(); HB.init(); IM.preload(); return HB.counts() end
local cfg = { bars_x = 4.0, bars_y = 5.0, bars_scale = 0.7, bars_glass = false }

local function draw(view, c)
    N = 0
    for i = #last, 1, -1 do last[i] = nil end
    HB.draw(view, c or cfg)
    return N
end
local function count(pat) local n = 0 for i = 1, N do if last[i]:find(pat) then n = n + 1 end end return n end

case("images: every name is loaded once, nothing missing with a fake loader", function()
    local loaded, missing = init()
    eq(missing, 0, "missing")
    -- 5 x 32 cell steps + 4 x (8 + 64) stamina + 7 singles
    eq(loaded, 160 + 288 + 28 + 7, "loaded")
    -- a loader with no file: counted, and drawing skips them
    local real = d2d.Image.new
    d2d.Image.new = function() return nil end
    local l2, m2 = init()
    eq(l2, 0, "none loaded"); eq(m2, 160 + 288 + 28 + 7, "all missing")
    eq(#errors_logged, 2, "images.lua logs each set's missing images once (bars, glass)")
    for i = #errors_logged, 1, -1 do errors_logged[i] = nil end
    local st = new_state()
    eq(draw(st.view), 0, "nothing drawn without images (and no error)")
    d2d.Image.new = real
    init()
end)

case("draw counts: full health, a hit with a chunk, 150 max with row 2, exhausted, tough, and the worst case", function()
    local results = {}
    local function view_of(t, setup)
        local st, inp = new_state(t)
        if setup then setup(st, inp) end
        return st.view
    end
    local full = draw(view_of())
    results.full = full
    check(full <= 10 + 1 + 3, "full health: one empty + one fill per cell + stamina (got " .. full .. ")")
    eq(count("cell/health_s32"), 10, "10 full cells"); eq(count("stamina/fill_p8"), 1, "stamina prefix 8"); eq(count("stamina/fill_f"), 0, "no slices at full")
    check(count("cell_edge_glow") == 0, "no glow at full")
    local hit = draw(view_of({}, function(st, inp) inp.hp, inp.red = 40, 70; frame(st, inp) end))
    results.hit = hit
    check(count("cell/lost_s") > 0 and count("cell/red_s") > 0 and count("cell_flash_damage") > 0 and count("cell_edge_glow") == 1, "hit shows lost, red, flash, glow")
    local big = draw(view_of({ hp = 150, red = 150, max = 150, max_nom = 150, st = 150, st_max = 150 }))
    results.big = big
    eq(count("cell_empty"), 0, "full opaque cells skip their empty cell"); eq(count("cell/health_s32"), 20, "20 full cells"); check(count("stamina/fill_p8") == 1, "prefix 8")
    local ex = draw(view_of({ st = 0 }))
    eq(count("stamina/exhaust_"), 0, "exhausted at 0 draws no fill (nothing to fill)")
    local ex2 = draw(view_of({ st = 0 }, function(st, inp) inp.st = 20; frame(st, inp) end))
    check(count("stamina/exhaust_") > 0 and count("stamina/fill_") == 0, "exhausted colour instead of the normal one")
    local tough = draw(view_of({ st = 100, tough = 50, tough_max = 50 }))
    results.tough = tough
    check(count("stamina/tough_f") == 21, "tough slices 43..63 (" .. count("stamina/tough_f") .. ")")
    -- worst cases: every layer at once, with heat (health) or cold (stamina)
    local function worst(extra, setup)
        local st, inp = new_state(extra)
        setup(st, inp)
        return draw(st.view), st.view
    end
    local w1 = worst({ hp = 150, red = 150, max = 150, max_nom = 150, st = 149, st_max = 150, tough = 28, tough_max = 30, heat = true },
        function(st, inp) inp.hp, inp.red = 105, 140; frame(st, inp); inp.hp = 118; frame(st, inp); inp.hp = 117.9; frame(st, inp) end)
    local w2 = worst({ hp = 150, red = 150, max = 150, max_nom = 150, st = 149, st_max = 150, tough = 28, tough_max = 30, cold = true },
        function(st, inp) inp.hp, inp.red = 105, 140; frame(st, inp); inp.hp = 118; frame(st, inp); inp.hp = 117.9; frame(st, inp) end)
    local w3 = worst({ hp = 150, red = 150, max = 150, max_nom = 150, st = 149.5, st_max = 150, cold = true, danger = true },
        function(st, inp) inp.hp, inp.red = 30, 120; frame(st, inp) end)
    local w4 = worst({ hp = 150, red = 150, max = 150, max_nom = 150, st = 89, st_max = 100, tough = 48, tough_max = 50, heat = true },
        function(st, inp) inp.hp, inp.red = 60, 70; frame(st, inp) end)
    local worst_n = math.max(w1, w2, w3, w4)
    print(("        draws: full %d, hit %d, 150 max %d, tough %d, worst cases %d / %d / %d / %d"):format(
        results.full, results.hit, results.big, results.tough, w1, w2, w3, w4))
    check(worst_n <= 90, "worst case within ~90 image draws (got " .. worst_n .. ")")
    check(ex >= 0 and ex2 > 0, "ok")
end)

case("draw: positions follow the setting and the screen; alpha is always 0..1; no allocation per draw", function()
    local st = new_state({ hp = 0, red = 0, max = 150, max_nom = 150, heat = true })   -- empty cells all draw
    local rx, ry = {}, {}
    local real = d2d.image
    d2d.image = function(im, x, y, w, h, a)
        if im.path:find("cell_empty") then rx[#rx + 1], ry[#ry + 1] = x, y end
        real(im, x, y, w, h, a)
    end
    draw(st.view, { bars_x = 10, bars_y = 20, bars_scale = 1.0, bars_glass = true })
    d2d.image = real
    near(rx[1], 256, "cell 0 x = 10 % of 2560"); near(ry[1], 288, "y = 20 % of 1440")
    near(rx[2] - rx[1], 72 * 1440 / 1080, "pitch 72 u at scale 1.0 on 1440p")
    near(ry[11] - ry[1], 30 * 1440 / 1080, "row 2 is 30 u below")
    eq(count("glass_shard"), 0, "M.draw never draws the glass (the glue draws it first, behind the DT gauge)")
    HB.draw_glass(st.view, { bars_x = 10, bars_y = 20, bars_scale = 1.0, bars_glass = true })
    eq(HB.draws, 1, "draw_glass: one image when asked")
    HB.draw_glass(st.view, cfg); eq(HB.draws, 0, "no glass by default")
    -- invisible view draws nothing
    local hidden = M.new()
    eq(draw(hidden.view), 0, "hidden view: nothing")
    -- no allocation
    for _ = 1, 50 do draw(st.view, cfg) end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 3000 do N = 0; HB.draw(st.view, cfg) end   -- (the fake overwrites its own record slots: no growth)
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 50, ("3000 draws allocated %.1f KB"):format(grown))
    print(("        (3000 draws: %.1f KB)"):format(grown))
    -- alpha not accepted: falls back to plain draws without error
    alpha_ok = false
    check(draw(st.view) > 0, "still draws without alpha")
    alpha_ok = true
end)

-- ---------------------------------------------------------------- bars_game: panels against a fake control tree
local function ctrl(name, children, visible)
    local c = { name = name, vis = visible ~= false, force = false, kids = children or {}, sets = 0 }
    for i, k in ipairs(c.kids) do k.parent = c; k.nextc = c.kids[i + 1] end
    c.call = function(self, m, ...)
        if m == "get_Name" then return self.name
        elseif m == "get_Child" then return self.kids[1]
        elseif m == "get_Next" then return self.nextc
        elseif m == "get_Visible" then return self.vis
        elseif m == "set_Visible" then self.vis = (...); self.sets = self.sets + 1
        elseif m == "get_ForceInvisible" then return self.force
        elseif m == "set_ForceInvisible" then
            if self.broken then error("stale control") end
            self.force = (...); self.sets = self.sets + 1
        elseif m == "get_RootWindow" then return self.root
        else error("no method " .. m) end
    end
    return c
end
local function bar_tree(extra_mode_kids)
    local heat = ctrl("PNL_debuffHeat", { ctrl("PNL_gaugeDebuffHeat", {}, false) })
    local mode = ctrl("PNL_gaugeMode00", { heat })
    local kids = { ctrl("PNL_Healing01"), ctrl("PNL_gaugeEffectBack00"), mode, ctrl("PNL_StateIcons"), ctrl("PNL_StepBase") }
    local pat = ctrl("PNL_Pat00", kids)
    local scale = ctrl("PNL_Scale", { pat }); local all = ctrl("PNL_All", { scale }); local rootw = ctrl("RootWindow", { all })
    local view = ctrl("view", {}); view.root = rootw
    return { view = view, rootw = rootw, all = all, scale = scale, pat = pat, kids = kids, heat = heat.kids[1], mode = mode }
end
local TREE = { h = bar_tree(), s = bar_tree() }
local scene_id = "scene1"
local scene_obj = { get_address = function() return scene_id end }
-- findGameObject(name) -> a game object whose getComponent(System.Type) -> a gui whose get_View -> the view
function scene_obj.call(self, m, name)
    local T = (name == "GUI020003" and TREE.h) or (name == "GUI020004" and TREE.s)
    if not T then return nil end
    return { call = function(_, m2)
        if m2 == "getComponent(System.Type)" then return { call = function(_, m3) if m3 == "get_View" then return T.view end end } end
    end }
end
sdk = {
    get_native_singleton = function() return {} end, find_type_definition = function() return {} end, typeof = function(n) return n end,
    call_native_func = function() return scene_obj end,
}
local BG = require("DevilHunterWilds.bars_game")
-- 0.2.1: the scene check / re-resolve intervals are in seconds (BG.clock); the tests step 0.1 s per panels call
local fake_t = 0.0
BG.clock = function() return fake_t end
local real_panels = BG.panels
BG.panels = function(inp, hide) fake_t = fake_t + 0.1; return real_panels(inp, hide) end

case("bars_game panels: force-hides every child of PNL_Pat00 except the buff icons, never touches Visible, restores", function()
    local inp = {}
    for _ = 1, 3 do BG.panels(inp, true) end
    check(not BG.failed and BG.hidden, "hidden flag set")
    for _, T in pairs(TREE) do
        for _, k in ipairs(T.kids) do
            if k.name == "PNL_StateIcons" then check(not k.force, "buff icons stay") else check(k.force, k.name .. " force-hidden") end
            check(k.vis, k.name .. ": the game's Visible flag untouched")
        end
    end
    check(not TREE.h.rootw.force and not TREE.h.all.force and not TREE.h.scale.force, "we never touch RootWindow / PNL_All / PNL_Scale")
    eq(inp.game_shows, true, "game shows its HUD"); eq(inp.heat, false, "no heat"); eq(inp.danger, false, "no danger")
    TREE.h.heat.vis = true
    for _ = 1, 10 do BG.panels(inp, true) end
    eq(inp.heat, true, "heat warning read from the game's own flag (hidden parent or not)")
    TREE.h.all.vis = false      -- the game hides its HUD (menu)
    for _ = 1, 10 do BG.panels(inp, true) end
    eq(inp.game_shows, false, "follows the game's HUD visibility")
    TREE.h.all.vis = true
    BG.restore()
    check(not BG.hidden, "restored flag")
    for _, T in pairs(TREE) do for _, k in ipairs(T.kids) do check(not k.force, k.name .. " back") end end
end)

case("bars_game: the game keeps owning Visible while we hide; restore gives back exactly the game's current state", function()
    local inp = {}
    for _ = 1, 2 do BG.panels(inp, true) end
    TREE.h.kids[1].vis = false      -- the game hides its healing overlay while ours are up
    TREE.s.kids[2].vis = false
    for _ = 1, 5 do BG.panels(inp, true) end
    TREE.s.kids[2].vis = true       -- and shows one again
    BG.restore()
    check(not TREE.h.kids[1].vis, "game-hidden stays hidden: no stale snapshot")
    check(TREE.s.kids[2].vis, "game-shown is shown")
    TREE.h.kids[1].vis = true
    BG.panels(inp, true)
    check(BG.hidden and TREE.h.kids[3].force, "re-hidden at once after a restore (no 60-frame wait)")
    -- one stale control can't stop the others
    BG.restore()
    TREE.h.kids[2].broken = true
    BG.panels(inp, true)
    check(TREE.h.kids[3].force and TREE.h.kids[5].force, "the children after a failing one are still hidden")
    TREE.h.kids[2].broken = nil
    BG.restore()
    -- a scene change re-resolves
    scene_id = "scene2"
    for _ = 1, 12 do BG.panels(inp, true) end
    check(BG.hidden, "hidden again after the scene change")
    BG.restore()
end)

case("bars_game: a control we lost track of (another GUI instance after a re-resolve) is still cleared on restore", function()
    local inp = {}
    for _ = 1, 3 do BG.panels(inp, true) end
    local old = TREE.h
    TREE.h = bar_tree()                 -- the game now returns another GUI020003 instance
    scene_id = "scene3"
    for _ = 1, 12 do BG.panels(inp, true) end
    check(TREE.h.kids[1].force, "the new instance is hidden")
    check(old.kids[1].force, "(the old one is still forced before the restore)")
    BG.restore()
    for _, T in ipairs({ old, TREE.h, TREE.s }) do
        for _, k in ipairs(T.kids) do check(not k.force, k.name .. " cleared, old instance included") end
    end
end)

case("bars_game: the scene check is on the clock, not on the call count (0.2.1)", function()
    local inp = {}
    BG.restore()
    real_panels(inp, true); fake_t = fake_t + 0.2; real_panels(inp, true)   -- settled in the current scene
    local finds = 0
    local old_call = scene_obj.call
    scene_obj.call = function(self, m, name) finds = finds + 1; return old_call(self, m, name) end
    scene_id = "scene4"
    for _ = 1, 30 do real_panels(inp, false) end   -- 30 calls in the same instant: one scene check at most, no more
    check(finds <= 4, "calls at the same instant don't each re-check (resolve looks up two panels): " .. finds)
    fake_t = fake_t + 0.2                           -- a slow caller (0.2 s apart) still sees the next scene change
    scene_id = "scene5"; finds = 0
    real_panels(inp, false)
    check(finds >= 2, "a slow caller re-resolves on a scene change within 1/6 s")
    scene_obj.call = old_call
    BG.restore()
end)

case("bars_game.read: fills the input table, caches objects per hunter, fails soft", function()
    local calls = 0
    local hm = { call = function(_, m) calls = calls + 1; return ({ get_Health = 80.0, get_MaxHealth = 150.0 })[m] end }
    local hh = { call = function(_, m)
        if m == "get_HealthMgr" then return hm elseif m == "get_RedHealth" then return 95.0 end end,
        get_field = function(_, n) return 10.0 end }
    local hs = { call = function(_, m) return ({ get_Stamina = 70.0, get_MaxStamina = 150.0, get_StaminaTough = 20.0, get_MaxStaminaTough = 30.0 })[m] end }
    local hunter = { call = function(_, m) if m == "get_HunterHealth" then return hh elseif m == "get_HunterStamina" then return hs end end }
    local inp = {}
    check(BG.read(inp, hunter, "a"), "read ok")
    eq(inp.hp, 80, "hp"); eq(inp.red, 95, "red"); eq(inp.max, 150, "max"); eq(inp.max_nom, 160, "max without the debuff"); eq(inp.st, 70, "st")
    eq(inp.st_max, 150, "st max"); eq(inp.tough, 20, "tough"); eq(inp.tough_max, 30, "tough max")
    BG.read(inp, hunter, "a"); check(calls >= 4, "calls counted")
    check(not BG.read(inp, nil, nil), "no hunter: not ok"); eq(inp.ok, false, "ok false")
    local bad = { call = function() error("engine says no") end }
    for _ = 1, 59 do check(not BG.read(inp, bad, "b"), "fails soft") end
    check(not BG.failed, "not yet disabled"); BG.read(inp, bad, "b"); check(BG.failed, "disabled after 60 failures in a row")
    check(#errors_logged == 1, "logged once"); BG.read(inp, bad, "b"); check(#errors_logged == 1, "still once")
    BG.retry(); check(not BG.failed, "retry re-enables"); check(BG.read(inp, hunter, "a"), "reads again")
end)

case("stamina fill end moves smoothly: whole slices plus the squeezed partial slice track v within a pixel column", function()
    local step = (M.X1 - M.X0) * M.W / 64
    local worst = 0
    for k = 1, 999 do
        local v = k / 1000
        local p, s0, s1 = M.stamina_parts(v)
        local ff = M.part_frac(v)
        local j = s1 + 1
        local fill_end = M.slice_cols(j) + ff * step          -- where the drawn fill stops (art columns)
        if j > 63 then fill_end = M.X1 * M.W end
        local want = M.X0 * M.W + v * (M.X1 - M.X0) * M.W
        worst = math.max(worst, math.abs(fill_end - want))
    end
    check(worst < 1.0, ("fill end off by %.2f columns at worst"):format(worst))
    near(M.part_frac(0.5 + 0.5 / 64), 0.5, "half a slice", 1e-6)
    eq(M.part_frac(1.0), 0.0, "a full bar has no partial slice")
end)

case("stamina pieces meet exactly on whole pixels: no gap (black line), no overlap (gray line), at every fill", function()
    init()
    local worst = 0
    for k = 1, 299 do
        local st = new_state({ st = 150 * k / 300, st_max = 150 })
        draw(st.view)
        local xs = {}
        for i = 1, N do
            if last[i]:find("stamina/fill_[qf]") then xs[#xs + 1] = i end
        end
        for n = 2, #xs do
            local a, b = rects[xs[n - 1]], rects[xs[n]]
            local e = a[1] + a[2]
            check(math.abs(e - math.floor(e + 0.5)) < 1e-9, "inner edge on a whole pixel at k " .. k)
            worst = math.max(worst, math.abs(e - b[1]))
        end
    end
    check(worst < 1e-9, ("pieces off by %.3f px"):format(worst))
    local st = new_state({ st = 100, st_max = 150 }); draw(st.view)
    eq(count("stamina/fill_q5"), 1, "two thirds: the cropped prefix 5"); check(count("stamina/fill_f") >= 2, "plus slices")
end)

print(("bars_test: %d cases ok"):format(cases))
