-- DMC5 boss bar for the monster: the model (pure Lua, no engine calls). docs\spec-b3-boss.md sections 3-4 and 8.
-- Game values go in (`inp`, a reused table filled by boss_game.read / M.test_inputs), a draw view comes out (`st.view`).
-- M.update allocates nothing.
--
-- inp fields: ok (a monster was read), id (stable key of the monster), on (the setting), game_shows (Wilds shows its HUD),
--   hp, hp_max, dead (dead or captured), has_st, st, st_max, tired (bool), tired_left, tired_len (s), name (string).
--
-- Chunk rule (DMC5's ui1007, art\dmc5-bars\NOTES.md, plus the 2026-12-13 live watch): on an HP drop the chunk is the drop;
-- a drop within 0.1 s of the previous one ADDS to the chunk (a big hit arrives as two drops 2 frames apart), a drop after
-- a longer gap REPLACES it. Each drop restarts the hold (0.33 s), then the chunk drains linearly and is gone 2.0 s later.
local bars = require("DevilHunterWilds.bars_model")

local M = {}
local min, max, floor = math.min, math.max, math.floor

M.HOLD_S, M.DRAIN_S = 0.33, 2.0
M.MERGE_S = 0.1            -- drops closer than this add to the chunk
M.FADE_IN_S = 26 / 60
M.FADE_OUT_S = 26 / 60     -- no monster: DMC5's 26 frame fade
M.FADE_HIDE_S = 10 / 60    -- the game hides its HUD / the setting is off
M.SWITCH_S = 10 / 60       -- crossfade of a monster change: 10 frames out, 10 in
M.DEAD_FADE_AFTER_S = 1.5  -- dead or captured: the bar goes 1.5 s after the chunk has drained (hold + drain = 2.33 s)
M.DT_MAX = 0.1

local clamp = bars.clamp

function M.new()
    local v = {
        visible = false, ga = 0.0, ma = 1.0, name = "", v = 0.0,
        fill_p = 0, fill_s0 = 0, fill_s1 = -1, fill_ff = 0.0,
        chunk_on = false, chunk_keep = 0.0, chunk_p = 0, chunk_s0 = 0, chunk_s1 = -1, chunk_ff = 0.0,
        edge_v = 0.0, edge_a = 0.0,
        has_st = false, st_mode = 1, st_a = 1.0, st_v = 0.0, st_p = 0, st_s0 = 0, st_s1 = -1, st_ff = 0.0,
    }
    return {
        view = v, t = 0.0, started = false, have_prev = false, id = nil, sw = 0,
        ref_hp = 0.0, prev_max = 0.0,
        chunk_on = false, chunk_keep = 0.0, chunk_t0 = 0.0, last_drop_t = -100.0,
        dead_t0 = -1.0,
    }
end

local function forget(st)
    st.have_prev, st.chunk_on, st.id = false, false, nil
    st.view.chunk_on = false
    st.last_drop_t = -100.0
end
M.forget = forget

function M.update(st, inp, t)
    local v = st.view
    local dt = t - st.t
    if not st.started then dt, st.started = 0.0, true end
    if dt < 0.0 then dt = 0.0 elseif dt > M.DT_MAX then dt = M.DT_MAX end
    st.t = t

    -- dead or captured: the fill drains to 0 (below), then the bar fades out
    local hide_dead = false
    if inp.ok and inp.dead then
        if st.dead_t0 < 0 then st.dead_t0 = t end
        hide_dead = t - st.dead_t0 >= M.HOLD_S + M.DRAIN_S + M.DEAD_FADE_AFTER_S
    else
        st.dead_t0 = -1.0
    end

    local shown = inp.game_shows and inp.on
    local want = inp.ok and shown and not hide_dead
    if want then v.ga = min(1.0, v.ga + dt / M.FADE_IN_S)
    else v.ga = max(0.0, v.ga - dt / ((inp.ok and not shown) and M.FADE_HIDE_S or M.FADE_OUT_S)) end
    v.visible = v.ga > 0.003

    if not inp.ok then
        if st.have_prev then forget(st) end
        st.sw, v.ma = 0, 1.0
        return v
    end

    -- a change of monster: 10 frames out showing the old values, then reset and 10 frames in
    if st.have_prev and inp.id ~= st.id and st.sw ~= 1 then st.sw = 1 end
    if st.sw == 1 then
        v.ma = v.ma - dt / M.SWITCH_S
        if v.ma > 0 then return v end
        v.ma = 0.0
        forget(st)
        st.sw = 2
    elseif st.sw == 2 then
        v.ma = v.ma + dt / M.SWITCH_S
        if v.ma >= 1.0 then v.ma, st.sw = 1.0, 0 end
    end
    st.id = inp.id
    v.name = inp.name or ""
    v.ail, v.t = inp.ail, t   -- ailment tables from boss_game (read-only here); v.t extrapolates their timers
    v.cap_on, v.cap_t = inp.cap_on == true, inp.cap_t or 0.0   -- capturable, and where the threshold is (HP share)

    -- health
    local mx = inp.hp_max > 0 and inp.hp_max or 1.0
    local hp = inp.dead and 0.0 or clamp(inp.hp, 0.0, mx)
    if not st.have_prev or max(mx - st.prev_max, st.prev_max - mx) > 0.5 then
        st.ref_hp, st.chunk_on, st.last_drop_t = hp, false, -100.0     -- a new monster or a new phase: no chunk from the jump
    elseif hp > st.ref_hp then
        st.ref_hp, st.chunk_on = hp, false                             -- healed: the fill moves at once, no chunk
    elseif hp < st.ref_hp then
        local drop = (st.ref_hp - hp) / mx
        if st.chunk_on and t - st.last_drop_t <= M.MERGE_S then
            st.chunk_keep = st.chunk_keep + drop                       -- the second half of one big hit
        else
            st.chunk_keep = drop                                       -- DMC5: replaced, not added
        end
        st.chunk_on, st.chunk_t0, st.last_drop_t, st.ref_hp = true, t, t, hp
    end
    st.have_prev, st.prev_max = true, mx

    local fv = hp / mx
    v.v = fv
    local keep = 0.0
    v.chunk_on = false
    if st.chunk_on then
        local age = t - st.chunk_t0
        if age >= M.HOLD_S + M.DRAIN_S then
            st.chunk_on = false
        else
            keep = st.chunk_keep
            if age > M.HOLD_S then keep = keep * (1.0 - (age - M.HOLD_S) / M.DRAIN_S) end
            keep = min(keep, 1.0 - fv)
            v.chunk_on = keep > 1e-6
        end
    end
    v.chunk_keep = keep
    v.fill_p, v.fill_s0, v.fill_s1 = bars.stamina_parts(fv)
    v.fill_ff = bars.part_frac(fv)
    local ce = fv + keep
    v.chunk_p, v.chunk_s0, v.chunk_s1 = bars.stamina_parts(ce)
    v.chunk_ff = bars.part_frac(ce)
    v.edge_v = fv
    v.edge_a = (fv > 0 and fv < 1) and 1.0 or 0.0

    -- stamina (the second, thinner bar): the value, or the tired timer
    v.has_st = inp.has_st == true and (inp.st_max or 0) > 0
    local sv = 0.0
    v.st_mode, v.st_a = 1, 1.0
    if v.has_st then
        if inp.tired and (inp.tired_len or 0) > 0 then
            sv = clamp(inp.tired_left / inp.tired_len, 0.0, 1.0)
            v.st_mode, v.st_a = 2, bars.pulse(t)
        else
            sv = clamp(inp.st / inp.st_max, 0.0, 1.0)
        end
    end
    v.st_v = sv
    v.st_p, v.st_s0, v.st_s1 = bars.stamina_parts(sv)
    v.st_ff = bars.part_frac(sv)
    return v
end

-- ---------------------------------------------------------------- test mode (setting "boss_test")
-- A 40 s loop: fill, single hits, a flurry, a big hit in two drops, a heal, tired 6 s, a switch, death, nothing.
M.TEST_LOOP_S = 40.0
-- test ailments (the row next to the name): poison builds up and triggers, paralysis and exhaust build, stun stays low,
-- blast goes off briefly; the other monster has none
local TEST_AIL = {}
for i, k in ipairs({ "paralyse", "sleep", "blast", "stun", "poison", "tired", "capture" }) do
    TEST_AIL[i] = { key = k, on = false, f = 0.0, left = 0.0, len = 0.0, at = 0.0 }
end
local function test_ail(lt, t, other)
    for i = 1, #TEST_AIL do local a = TEST_AIL[i]; a.on, a.f, a.left, a.len, a.at = false, 0.0, 0.0, 0.0, t end
    if other then return end
    local par, bl, stun, poi, tir = TEST_AIL[1], TEST_AIL[3], TEST_AIL[4], TEST_AIL[5], TEST_AIL[6]
    if lt >= 3.0 then poi.f = min(1.0, (lt - 3.0) / 5.0) end
    if lt >= 8.0 and lt < 16.0 then poi.on, poi.f, poi.len, poi.left = true, 1.0, 8.0, 16.0 - lt end
    if lt >= 16.0 then poi.f = 0.0 end
    if lt >= 5.0 then par.f = min(0.6, (lt - 5.0) / 12.0) end
    if lt >= 4.0 then stun.f = 0.25 end
    if lt >= 10.0 and lt < 11.0 then bl.f = 0.9 end                             -- blast: no duration, the gauge empties
    if lt >= 6.0 and lt < 18.0 then TEST_AIL[7].f = lt < 12.0 and 0.5 or 1.0 end -- tranq: two hits, then held
    if lt >= 2.0 and lt < 14.0 then tir.f = min(0.8, (lt - 2.0) / 10.0) end   -- hidden while tired (14-20 s)
end
-- low = true (2026-12-16, the user: "a separate monster bar test thats just the bar at low hp so you can screenshot
-- it"): a still bar at 18 % HP, capturable (mark at 25 %), full stamina, no hits, no ailments.
local NO_AIL = {}
function M.test_inputs(inp, t, low)
    if low then
        inp.ok, inp.on, inp.game_shows, inp.dead, inp.has_st = true, true, true, false, true
        inp.hp_max, inp.st_max, inp.hp, inp.st = 1000.0, 1200.0, 180.0, 1200.0
        inp.tired, inp.tired_left, inp.tired_len = false, 0.0, 6.0
        inp.id, inp.name = 3, "Test monster (low HP)"
        inp.ail = NO_AIL
        inp.cap_t, inp.cap_on = 0.25, true
        return inp
    end
    local lt = t % M.TEST_LOOP_S
    inp.ok, inp.on, inp.game_shows, inp.dead, inp.has_st = true, true, true, false, true
    inp.hp_max, inp.st_max = 1000.0, 1200.0
    inp.tired, inp.tired_left, inp.tired_len = false, 0.0, 6.0
    inp.id, inp.name = 1, "Test monster"
    local hp, st = 1000.0, 1200.0
    if lt < 3.0 then
        local f = min(1.0, lt / 2.5)
        hp, st = 1000.0 * f, 1200.0 * f
        if lt < 0.05 then inp.ok = false end         -- the jump back from the last loop is not a hit
    else
        hp = 1000.0
        if lt >= 3.0 then hp = hp - 100 end            -- single hits
        if lt >= 5.0 then hp = hp - 80 end
        if lt >= 7.0 and lt < 8.6 then hp = hp - 15 * (floor((lt - 7.0) / 0.15) + 1) end    -- a flurry of 11 quick hits
        if lt >= 8.6 then hp = hp - 165 end
        if lt >= 10.0 then hp = hp - 150 end           -- a big hit: two drops 2 frames apart
        if lt >= 10.03 then hp = hp - 90 end
        if lt >= 13.0 then hp = hp + 150 end            -- a heal
        if lt >= 14.0 and lt < 20.0 then
            st = 0.0
            inp.tired, inp.tired_left = true, 20.0 - lt
        elseif lt >= 20.0 and lt < 24.0 then
            st = 1200.0 * (lt - 20.0) / 4.0
        end
        if lt >= 25.0 then                              -- another monster
            inp.id, inp.name = 2, "Other monster"
            hp, st = 700.0, 900.0
            if lt >= 27.0 then hp = 560.0 end
            if lt >= 28.5 then hp = 520.0 end
        end
        if lt >= 31.0 then hp, inp.dead = 0.0, true end    -- death
        if lt >= 36.0 then inp.ok = false end
    end
    test_ail(lt, t, inp.id == 2)
    inp.ail = TEST_AIL
    -- capture mark: the test monster's HP never gets to 20 %, so the loop uses 45 % (reached by the big hit at 10 s)
    inp.cap_t = 0.45
    inp.cap_on = inp.id == 1 and hp > 0 and hp <= 450.0
    inp.hp, inp.st = hp, st
    return inp
end

return M
