-- DMC5-style health and stamina bars: the model (pure Lua, no engine calls). docs\spec-b3-bars.md sections 4 and 8.
-- Game values go in (`inp`, a reused table filled by bars_game.read / M.test_inputs), a draw view comes out (`st.view`,
-- fixed-size arrays made once in M.new). M.update allocates nothing: it is plain arithmetic on preallocated tables.
--
-- inp fields: ok (a hunter was read), on (the setting), game_shows (Wilds would show its health HUD), hp, red, max,
--   max_nom (max without the max-HP debuff), st, st_max, tough, tough_max, heat, cold, danger (booleans), low_pct
--   (low-HP pulse threshold in % of max, default 25).
-- Cells are numbered 1..20 in the view (row 1 = 1..10, 10 HP each; row 2 = 11..20, 5 HP each).
local M = {}

local floor, ceil, sin, cos, min, max = math.floor, math.ceil, math.sin, math.cos, math.min, math.max
local TWO_PI = 2 * math.pi

M.CELLS = 20
M.STEPS = 32
M.DAMAGE_DELAY = 1.5       -- DMC5: the chunk holds 1.5 s ...
M.KEEP_S = 2.5             -- ... then drains linearly over 2.5 s
M.FLASH_S = 11 / 60        -- cell_flash_*: 11 frames
M.HEAL_BAND_S = 0.4
M.HEAL_FILL_RATE = 40.0    -- HP/s: the drawn fill rises at most this fast (instant heals roll up instead of snapping)
M.FADE_IN_S = 26 / 60      -- DMC5 fade_in_10
M.FADE_OUT_S = 10 / 60
M.ROW2_FADE_S = 20 / 60
M.LOCKED_A = 0.35          -- cell_empty alpha for cells lost to a max-HP debuff
M.GLOW_A, M.GLOW_HIT_A = 0.6, 1.0
M.PULSE_PERIOD_S = 1.0     -- DMC5 dying_loop: 60 frames
M.HEAT_PERIOD_S = 1.2
M.EXHAUST_ON, M.EXHAUST_OFF = 0.5, 0.30   -- stamina <= 0.5 sets it; >= 30 % of max clears it
M.DT_MAX = 0.1

-- stamina art geometry (spec 3.2): 1024 px wide pieces, the fill spans columns X0*W .. X1*W
M.W, M.X0, M.X1 = 1024, 0.02490234375, 0.98876953125
M.SLICES, M.PREFIXES = 64, 8

local function clamp(x, a, b)
    if x < a then return a elseif x > b then return b end
    return x
end
M.clamp = clamp

-- first HP and HP per cell of cell i (0..19)
local function cell_span(i)
    if i < 10 then return 10 * i, 10 end
    return 100 + 5 * (i - 10), 5
end
M.cell_span = cell_span

-- fill 0..1 of row 1 cell k (0..9) for health v: 10 HP per cell
function M.cell_value(v, k) return clamp((v - 10 * k) / 10, 0, 1) end
-- fill 0..1 of row 2 cell j (0..9): the 100..150 range, 5 HP per cell
function M.cell_value2(v, j) return clamp((v - 100 - 5 * j) / 5, 0, 1) end
-- either row, i = 0..19
function M.cell_fill(v, i)
    local s, n = cell_span(i)
    return clamp((v - s) / n, 0, 1)
end

-- fill 0..1 -> image step 0..32 (0 = nothing, 32 = the whole piece)
function M.step_of(f) return floor(f * 32 + 0.5) end

-- how many row 2 cells to show for a max HP without debuff
function M.row2_count(max_nom)
    return clamp(ceil((max_nom - 100) / 5 - 1e-9), 0, 10)
end

-- DMC5's dying_loop: 1 -> 0.1 -> 1 over one period, smooth
function M.pulse(t)
    local phi = (t % M.PULSE_PERIOD_S) / M.PULSE_PERIOD_S
    return 0.55 + 0.45 * cos(TWO_PI * phi)
end

-- heat / cold pulse: 0.15 + 0.45 x (0.5 + 0.5 sin(2 pi t / 1.2))
function M.heat_alpha(t)
    return 0.15 + 0.45 * (0.5 + 0.5 * sin(TWO_PI * t / M.HEAT_PERIOD_S))
end

-- stamina fraction v of the whole bar -> coarse prefix (0..8) and fine slices s0..s1 (0-based; none when s1 < s0)
function M.stamina_parts(v)
    v = clamp(v, 0, 1)
    local p = floor(v * 8 + 1e-9)
    return p, p * 8, floor(v * 64 + 1e-9) - 1
end

-- the filled part (0..1) of the slice after the last whole one, floor(v * 64); 0 when v fills whole slices or the bar
function M.part_frac(v)
    v = clamp(v, 0, 1)
    if v >= 1 then return 0.0 end
    local f = v * 64 - floor(v * 64 + 1e-9)
    return f > 0.02 and f or 0.0
end

-- columns of fine slice j (0..63) in the 1024 px piece: first column and column count (1 px overlap on the right)
function M.slice_cols(j)
    local x0w, span = M.X0 * M.W, (M.X1 - M.X0) * M.W
    -- the art's own cut columns (art\dmc5-bars\steps\STEPS.md: start(j) = floor(x0*W + j*span/64 + 0.5), width =
    -- start(j+1) - start(j) + 1 for the 1 px overlap)
    local c0 = floor(x0w + j * span / 64 + 0.5)
    local c1 = floor(x0w + (j + 1) * span / 64 + 0.5) + 1
    return c0, c1 - c0
end

-- ---------------------------------------------------------------- state
function M.new()
    local v = {
        visible = false, ga = 0.0,
        cell_a = {}, locked = {}, s_lost = {}, s_red = {}, s_hp = {}, s_heal = {}, f_dmg = {}, f_heal = {},
        lost_a = 1.0, red_a = 1.0, hp_a = 1.0, heat_a = 0.0, heal_a = 0.0,
        glow_i = 0, glow_f = 0.0, glow_a = M.GLOW_A,
        chunk_on = false, chunk_hi = 0.0, pulsing = false,
        -- stamina
        st_total = 100, st_main = 1, st_a = 1.0, st_p = 0, st_s0 = 0, st_s1 = -1, st_ff = 0.0, cold_a = 0.0,
        tough_a = 0.0, tough_s0 = 0, tough_s1 = -1, tough_ff = 0.0, edge_v = 0.0, edge_a = 0.0, exhausted = false,
    }
    for i = 1, 20 do
        v.cell_a[i], v.locked[i] = (i <= 10) and 1.0 or 0.0, false
        v.s_lost[i], v.s_red[i], v.s_hp[i], v.s_heal[i] = 0, 0, 0, 0
        v.f_dmg[i], v.f_heal[i] = 0.0, 0.0
    end
    local st = {
        view = v, t = 0.0, started = false, have_prev = false,
        prev_hp = 0.0, prev_red = 0.0, shown_hp = 0.0,
        chunk_on = false, chunk_lo = 0.0, chunk_hi = 0.0, chunk_t0 = 0.0,
        fd_on = false, fd_lo = 0.0, fd_hi = 0.0, fd_t0 = 0.0,        -- damage flash
        hl_on = false, hl_lo = 0.0, hl_hi = 0.0, hl_t0 = 0.0,        -- heal flash + band
        ex = false, r2a = {},
    }
    for j = 1, 10 do st.r2a[j] = 0.0 end
    return st
end

-- Forget the tracked values (a new hunter, a loading screen): no hit, flash or chunk comes from the jump that follows.
local function forget(st)
    st.have_prev = false
    st.chunk_on, st.fd_on, st.hl_on, st.ex = false, false, false, false
    st.view.chunk_on = false
end
M.forget = forget

local function in_range(i, lo, hi)   -- does cell i (0..19) overlap the HP range (lo, hi)?
    local s, n = cell_span(i)
    return s < hi and s + n > lo
end

-- Once per frame. t = game seconds (monotonic). inp as above.
function M.update(st, inp, t)
    local v = st.view
    local dt = t - st.t
    if not st.started then dt, st.started = 0.0, true end
    if dt < 0.0 then dt = 0.0 elseif dt > M.DT_MAX then dt = M.DT_MAX end
    st.t = t

    local want = inp.ok and inp.game_shows and inp.on
    -- the whole block: fade in over 26 frames, out over 10
    if want then v.ga = min(1.0, v.ga + dt / M.FADE_IN_S) else v.ga = max(0.0, v.ga - dt / M.FADE_OUT_S) end
    v.visible = v.ga > 0.003

    if not inp.ok then
        if st.have_prev then forget(st) end
        return v
    end

    local hp = clamp(inp.hp, 0, 150)
    local red = clamp(max(inp.red, inp.hp), 0, 150)
    local mx = inp.max
    local mnom = max(inp.max_nom, mx)

    -- hits and heals, from the change since the last frame
    if st.have_prev then
        local d = hp - st.prev_hp
        if d <= -0.5 then
            local lo = max(red, hp)
            local hi = max(st.prev_hp, st.prev_red)
            if hi - lo >= 0.3 then
                st.chunk_on, st.chunk_lo, st.chunk_hi, st.chunk_t0 = true, lo, hi, t   -- replaces any older chunk
            end
            st.fd_on, st.fd_lo, st.fd_hi, st.fd_t0 = true, hp, st.prev_hp, t
        elseif d >= 2.0 then
            st.hl_on, st.hl_lo, st.hl_hi, st.hl_t0 = true, st.prev_hp, hp, t
        end
    end
    st.prev_hp, st.prev_red = hp, red

    -- the drawn fill (hd / rd): an instant heal (Lifepowder, a support hunter's item: +52.5 HP in one frame, heal trace
    -- 2026-12-14) rolls up at HEAL_FILL_RATE like Wilds' own bar instead of snapping to full. Gradual heals (potion
    -- ~9-21 HP/s) are below the rate and draw as they are; damage and new hunters draw at once. The red top lags by
    -- the same amount. Hits, heal events and the low-HP pulse still use the real hp.
    local hd = hp
    if st.have_prev and hp > st.shown_hp then hd = min(hp, st.shown_hp + M.HEAL_FILL_RATE * dt) end
    st.shown_hp = hd
    local rd = red - (hp - hd)

    -- the chunk: holds, then its top falls linearly to its bottom
    local chunk_hi = 0.0
    v.chunk_on = false
    if st.chunk_on then
        local age = t - st.chunk_t0
        if age >= M.DAMAGE_DELAY + M.KEEP_S then
            st.chunk_on = false
        else
            v.chunk_on = true
            if age <= M.DAMAGE_DELAY then chunk_hi = st.chunk_hi
            else chunk_hi = st.chunk_hi - (st.chunk_hi - st.chunk_lo) * (age - M.DAMAGE_DELAY) / M.KEEP_S end
        end
    end
    v.chunk_hi = chunk_hi

    local fd_a, fh_a, heal_a = 0.0, 0.0, 0.0
    if st.fd_on then
        local a = 1.0 - (t - st.fd_t0) / M.FLASH_S
        if a > 0 then fd_a = a else st.fd_on = false end
    end
    if st.hl_on then
        local age = t - st.hl_t0
        if age < M.FLASH_S then fh_a = 1.0 - age / M.FLASH_S end
        if age < M.HEAL_BAND_S then heal_a = 1.0 - age / M.HEAL_BAND_S end
        if age >= M.HEAL_BAND_S and age >= M.FLASH_S then st.hl_on = false end
    end
    v.heal_a = heal_a

    -- low HP / danger: the dying pulse on the health fill; the red part pulses only with danger
    local low = hp <= (inp.low_pct or 25) / 100 * mx
    local pulse_on = low or inp.danger == true
    local pl = M.pulse(t)
    v.pulsing = pulse_on
    v.hp_a = pulse_on and pl or 1.0
    v.red_a = (inp.danger == true) and pl or 1.0
    v.lost_a = 1.0
    v.heat_a = inp.heat and M.heat_alpha(t) or 0.0

    -- row 2 cells fade in as the max grows (20 frames), out when it drops
    local n2 = M.row2_count(mnom)
    local snap = not st.have_prev
    local step_r = dt / M.ROW2_FADE_S
    for j = 1, 10 do
        local target = (j <= n2) and 1.0 or 0.0
        local a = st.r2a[j]
        if snap then a = target
        elseif a < target then a = min(target, a + step_r)
        elseif a > target then a = max(target, a - step_r) end
        st.r2a[j] = a
        v.cell_a[10 + j] = a
    end
    st.have_prev = true

    -- cells
    local top = max(hd, rd)
    local fa_hi = max(st.fd_hi, 0)
    for i = 0, 19 do
        local k = i + 1
        local s, n = cell_span(i)
        local e = s + n
        local lk = s >= mx
        v.locked[k] = lk
        if lk then
            v.s_lost[k], v.s_red[k], v.s_hp[k], v.s_heal[k] = 0, 0, 0, 0
        else
            v.s_hp[k] = M.step_of(clamp((hd - s) / n, 0, 1))
            v.s_red[k] = (rd > hd + 0.05 and e > hd) and M.step_of(clamp((rd - s) / n, 0, 1)) or 0
            v.s_lost[k] = (chunk_hi > top and e > top) and M.step_of(clamp((chunk_hi - s) / n, 0, 1)) or 0
            v.s_heal[k] = (heal_a > 0 and s < st.hl_hi and e > st.hl_lo) and M.step_of(clamp((hd - s) / n, 0, 1)) or 0
        end
        v.f_dmg[k] = (fd_a > 0 and s < fa_hi and e > st.fd_lo) and fd_a or 0.0
        v.f_heal[k] = (fh_a > 0 and s < st.hl_hi and e > st.hl_lo) and fh_a or 0.0
    end

    -- the glow at the end of the green fill (brighter while a chunk lives: DMC5's white streak)
    if hd > 0 and hd < mx then
        local i = (hd <= 100) and (ceil(hd / 10 - 1e-9) - 1) or (10 + ceil((hd - 100) / 5 - 1e-9) - 1)
        local s, n = cell_span(i)
        v.glow_i, v.glow_f = i + 1, clamp((hd - s) / n, 0, 1)
        v.glow_a = v.chunk_on and M.GLOW_HIT_A or M.GLOW_A
    else
        v.glow_i = 0
    end

    -- stamina
    local smax = max(inp.st_max, 1)
    local tmax = max(inp.tough_max or 0, 0)
    local total = smax + tmax
    local sv = inp.st
    if sv <= M.EXHAUST_ON then st.ex = true elseif st.ex and sv >= M.EXHAUST_OFF * smax then st.ex = false end
    v.exhausted = st.ex
    v.st_total = total
    local vf = clamp(sv / total, 0, 1)
    v.st_main = st.ex and 2 or 1
    v.st_a = st.ex and pl or 1.0
    v.st_p, v.st_s0, v.st_s1 = M.stamina_parts(vf)
    v.st_ff = M.part_frac(vf)        -- the part of slice st_s1 + 1 that is full: drawn squeezed, so the fill moves smoothly
    v.cold_a = inp.cold and M.heat_alpha(t) or 0.0
    if tmax > 0 and (inp.tough or 0) > 0 then
        local a = smax / total
        local b = (smax + min(inp.tough, tmax)) / total
        v.tough_a = 1.0
        v.tough_s0 = ceil(a * 64 - 1e-6)
        v.tough_s1 = floor(b * 64 + 1e-9) - 1
        v.tough_ff = M.part_frac(b)
    else
        v.tough_a, v.tough_s0, v.tough_s1, v.tough_ff = 0.0, 0, -1, 0.0
    end
    v.edge_v = vf
    v.edge_a = (vf > 0 and vf < 1) and 1.0 or 0.0
    return v
end

-- ---------------------------------------------------------------- test mode (setting "bars_test"): a scripted sequence
-- Ten phases of 3 s: fill, hit, heal, heat, cold, danger, exhausted, tough, max-HP loss, row 2 growing. Fills `inp`.
M.TEST_PHASE_S = 3.0
function M.test_inputs(inp, t)
    local P = M.TEST_PHASE_S
    local ph = floor(t / P) % 10
    local lt = t % P
    inp.ok, inp.game_shows = true, true
    inp.hp, inp.red, inp.max, inp.max_nom = 100.0, 100.0, 100.0, 100.0
    inp.st, inp.st_max, inp.tough, inp.tough_max = 100.0, 100.0, 0.0, 0.0
    inp.heat, inp.cold, inp.danger = false, false, false
    if ph == 0 then
        local f = min(1.0, lt / 2.5)
        inp.hp, inp.red, inp.st = 100 * f, 100 * f, 100 * f
        if lt < 0.05 then inp.ok = false end      -- the jump back from the last phase is not a hit
    elseif ph == 1 then
        if lt >= 0.3 then inp.hp, inp.red = 60.0, 85.0 end
    elseif ph == 2 then
        if lt < 0.3 then inp.hp, inp.red = 60.0, 85.0 end
    elseif ph == 3 then
        inp.heat = true
    elseif ph == 4 then
        inp.cold, inp.st = true, 70.0
    elseif ph == 5 then
        if lt >= 0.3 then inp.hp, inp.red, inp.danger = 40.0, 55.0, true end
    elseif ph == 6 then
        if lt >= 0.3 then inp.st = (lt < 1.5) and 0.0 or 25.0 * (lt - 1.5) / (P - 1.5) end
    elseif ph == 7 then
        inp.tough, inp.tough_max = 50.0, 50.0
    elseif ph == 8 then
        inp.hp, inp.red, inp.max = 70.0, 70.0, 70.0
    else
        local m = 100 + 50 * min(1.0, lt / 2.5)
        inp.hp, inp.red, inp.max, inp.max_nom = m, m, m, m
    end
    if ph ~= 9 and ph ~= 8 then inp.max_nom = inp.max end
    if ph == 8 then inp.max_nom = 100.0 end
    return inp
end

return M
