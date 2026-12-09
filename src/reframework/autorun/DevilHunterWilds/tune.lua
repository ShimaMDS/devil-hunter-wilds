-- Devil Hunter - Wilds: the tuning table, its limits and the merge that keeps loaded values sane.
-- Rules from the MH World Vergil mod (world-rules.md); names and limits follow the MHGU port's dhtune.c.
-- All times are in seconds. The style core reads s.tune.<key> at use time, so a merged table applies at once.

local M = {}

-- Defaults: World's numbers where it has them, the MHGU preset's decay/grace/penalty modes (provisional) otherwise.
M.defaults = {
    -- rank floors: where C..SSS start (D starts at 0 and is not tunable)
    floor_c = 60, floor_b = 130, floor_a = 210, floor_s = 300, floor_ss = 400, floor_sss = 510,
    -- points a decay tick takes at each rank, before decay_scale
    decay_d = 2, decay_c = 3, decay_b = 4, decay_a = 5, decay_s = 6, decay_ss = 7, decay_sss = 8,
    -- hits
    hit_first_light = 15, hit_first_heavy = 20, hit_repeat_light = 5, hit_repeat_heavy = 7,
    hit_extra = 3,  -- each further hit of a multi-hit move (score.lua caps it at 8 per move)
    first_meter_light = 1.0, first_meter_heavy = 2.0,
    move_timer_s = 5.0,
    -- decay rhythm and strength
    decay_first_s = 0.8, decay_every_s = 0.5,
    decay_scale = 0.5,  -- MHGU preset; World is 1.0
    grace_s = 3.0,      -- MHGU preset; World is 0
    hud_linger_s = 3.0,
    -- penalties: "ranks" (fall whole ranks) or "points" (World's flat amounts)
    knockdown_mode = "ranks", caught_mode = "ranks",
    pen_knockdown_style = 315, pen_caught_style = 630,
    pen_knockdown_ranks = 1, pen_caught_ranks = 2,
    pen_knockdown_conc = 15.0, pen_caught_conc = 30.0,
}

-- { min, max } per numeric key. int = true: the value must be a whole number (rounded on merge).
M.limits = {
    floor_c = { 1, 629 }, floor_b = { 1, 629 }, floor_a = { 1, 629 },
    floor_s = { 1, 629 }, floor_ss = { 1, 629 }, floor_sss = { 1, 629 },
    decay_d = { 0, 50 }, decay_c = { 0, 50 }, decay_b = { 0, 50 }, decay_a = { 0, 50 },
    decay_s = { 0, 50 }, decay_ss = { 0, 50 }, decay_sss = { 0, 50 },
    hit_first_light = { 0, 630 }, hit_first_heavy = { 0, 630 },
    hit_repeat_light = { 0, 630 }, hit_repeat_heavy = { 0, 630 }, hit_extra = { 0, 630 },
    first_meter_light = { 0, 20 }, first_meter_heavy = { 0, 20 },
    move_timer_s = { 1, 60 },
    decay_first_s = { 0.1, 10 }, decay_every_s = { 0.1, 10 },
    decay_scale = { 0, 4 },   -- MHGU TUNE_DECAY_MAX
    grace_s = { 0, 30 },      -- MHGU TUNE_GRACE_MAX_S
    hud_linger_s = { 0, 30 },
    pen_knockdown_style = { 0, 630 }, pen_caught_style = { 0, 630 },
    pen_knockdown_ranks = { 0, 6 }, pen_caught_ranks = { 0, 6 },
    pen_knockdown_conc = { 0, 100 }, pen_caught_conc = { 0, 100 },
}

-- Keys that must be whole numbers (style points, ranks).
M.int_keys = {
    floor_c = true, floor_b = true, floor_a = true, floor_s = true, floor_ss = true, floor_sss = true,
    decay_d = true, decay_c = true, decay_b = true, decay_a = true, decay_s = true, decay_ss = true,
    decay_sss = true,
    hit_first_light = true, hit_first_heavy = true, hit_repeat_light = true, hit_repeat_heavy = true, hit_extra = true,
    pen_knockdown_style = true, pen_caught_style = true, pen_knockdown_ranks = true, pen_caught_ranks = true,
}

-- string-valued keys and what they may be
M.modes = {
    knockdown_mode = { ranks = true, points = true },
    caught_mode = { ranks = true, points = true },
    penalty_mode = { knockdown_caught = true, every_hit = true },  -- DMC5 core only
}
M.floor_keys = { "floor_c", "floor_b", "floor_a", "floor_s", "floor_ss", "floor_sss" }

-- DMC5 rules core (dmc5rank.lua). Gauge sizes and drain speeds are DMC5's own (dmc5-style-data.md), indexed by rank
-- 0 (none, "fills to reach D") .. 7 (SSS) as gauge_max_<r>, drain_speed_<r> (per frame at 60 fps, times drain_scale),
-- repeat_mag_<r> (the same-move timer multiplier). The rest is Wilds tuning, provisional.
M.dmc5_defaults = {
    gauge_max_0 = 400, gauge_max_1 = 500, gauge_max_2 = 600, gauge_max_3 = 800,
    gauge_max_4 = 1000, gauge_max_5 = 1000, gauge_max_6 = 1000, gauge_max_7 = 1000,
    drain_speed_0 = 0.5, drain_speed_1 = 0.75, drain_speed_2 = 1.0, drain_speed_3 = 1.3,
    drain_speed_4 = 1.7, drain_speed_5 = 2.1, drain_speed_6 = 2.5, drain_speed_7 = 3.0,
    repeat_mag_0 = 1.0, repeat_mag_1 = 1.0, repeat_mag_2 = 1.0, repeat_mag_3 = 1.25,
    repeat_mag_4 = 1.5, repeat_mag_5 = 2.0, repeat_mag_6 = 3.0, repeat_mag_7 = 4.0,
    drain_scale = 0.5,          -- Wilds lands far fewer hits per second than DMC
    guard_s = 1.5,              -- after a rank change: no drain (DMC5 NoRankGaugeDownFrame 90)
    grace_after_hit_s = 1.0,    -- no drain after a hit that scored
    caution_s = 3.0, caution_high_s = 2.0,  -- empty gauge -> rank drops; S and above use the second
    pen_ranks = 2,              -- ranks a paying hit takes
    charge_grace_s = 1.5,       -- hit while charging (no knockdown): penalty held this long, cancelled if you land a hit
    pen_cap_rank = 3,           -- DMC5: a hit at S or above lands on this rank (B), never higher (recorded 2026-12-09)
    penalty_mode = "every_hit",  -- DMC5's rule: every damaging hit costs two ranks (the user, 2026-12-09)
    pen_conc_knockdown = 15.0, pen_conc_caught = 30.0, pen_conc_damage = 10.0,
    -- points per hit: 60 / 150 at first; raised by the user's choice (2026-12-09, after replaying three fights: SSS took
    -- ~2.5 min of unhurt fighting, S ~1 min) so SSS comes in ~1.5 min. Wilds lands fewer hits per second than DMC5.
    pts_light = 90, pts_heavy = 220, repeat_mult = 0.25,
    pts_extra = 22,             -- each further hit of a multi-hit move, a quarter of a light hit (the user, 2026-12-09)
    -- shared with the MHGU core
    move_timer_s = 5.0, first_meter_light = 1.0, first_meter_heavy = 2.0, hud_linger_s = 3.0,
}

M.dmc5_limits = {
    gauge_max_0 = { 1, 100000 }, gauge_max_1 = { 1, 100000 }, gauge_max_2 = { 1, 100000 }, gauge_max_3 = { 1, 100000 },
    gauge_max_4 = { 1, 100000 }, gauge_max_5 = { 1, 100000 }, gauge_max_6 = { 1, 100000 }, gauge_max_7 = { 1, 100000 },
    drain_speed_0 = { 0, 50 }, drain_speed_1 = { 0, 50 }, drain_speed_2 = { 0, 50 }, drain_speed_3 = { 0, 50 },
    drain_speed_4 = { 0, 50 }, drain_speed_5 = { 0, 50 }, drain_speed_6 = { 0, 50 }, drain_speed_7 = { 0, 50 },
    repeat_mag_0 = { 0.1, 20 }, repeat_mag_1 = { 0.1, 20 }, repeat_mag_2 = { 0.1, 20 }, repeat_mag_3 = { 0.1, 20 },
    repeat_mag_4 = { 0.1, 20 }, repeat_mag_5 = { 0.1, 20 }, repeat_mag_6 = { 0.1, 20 }, repeat_mag_7 = { 0.1, 20 },
    drain_scale = { 0, 10 }, guard_s = { 0, 30 }, grace_after_hit_s = { 0, 30 },
    caution_s = { 0.1, 60 }, caution_high_s = { 0.1, 60 },
    pen_ranks = { 0, 7 }, charge_grace_s = { 0, 5 },
    pen_cap_rank = { 0, 7 },
    pen_conc_knockdown = { 0, 100 }, pen_conc_caught = { 0, 100 }, pen_conc_damage = { 0, 100 },
    pts_light = { 0, 100000 }, pts_heavy = { 0, 100000 }, repeat_mult = { 0, 10 }, pts_extra = { 0, 100000 },
    move_timer_s = { 1, 60 }, first_meter_light = { 0, 20 }, first_meter_heavy = { 0, 20 }, hud_linger_s = { 0, 30 },
}

M.dmc5_int_keys = { pen_ranks = true, pen_cap_rank = true }
for r = 0, 7 do M.dmc5_int_keys["gauge_max_" .. r] = true end

function M.copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

local function floors_rise(t)
    local prev = 0
    for i = 1, #M.floor_keys do
        local f = t[M.floor_keys[i]]
        if f <= prev then return false end
        prev = f
    end
    return true
end

-- Works for either core's defaults (`defaults` or `dmc5_defaults`): a loaded key only applies if `defaults` has it.
-- Returns a new table: `defaults` with every valid value from `loaded` laid over it, and a list of
-- problem strings. Unknown keys, wrong types and NaN are ignored; numbers are clamped to their limits; a
-- floors set that does not strictly rise puts all six floors back to the built-in defaults.
function M.merge(defaults, loaded)
    local out = M.copy(defaults)
    local problems = {}
    if type(loaded) ~= "table" then return out, problems end
    for key, v in pairs(loaded) do
        local lim = M.limits[key] or M.dmc5_limits[key]
        if lim and defaults[key] == nil then
            -- the other core's key: ignored here without a complaint
        elseif lim then
            if type(v) ~= "number" or v ~= v then
                problems[#problems + 1] = key .. ": not a number (kept the default)"
            else
                if v < lim[1] then v = lim[1] elseif v > lim[2] then v = lim[2] end
                if M.int_keys[key] or M.dmc5_int_keys[key] then
                    v = math.tointeger(math.floor(v + 0.5)) or math.tointeger(lim[1])
                end
                out[key] = v
            end
        elseif M.modes[key] then
            if defaults[key] == nil then
                -- the other core's key
            elseif type(v) == "string" and M.modes[key][v] then
                out[key] = v
            else
                problems[#problems + 1] = key .. ": not an allowed value (kept the default)"
            end
        else
            problems[#problems + 1] = key .. ": unknown key"
        end
    end
    if out.floor_c ~= nil and not floors_rise(out) then
        for i = 1, #M.floor_keys do
            local k = M.floor_keys[i]
            out[k] = M.defaults[k]
        end
        problems[#problems + 1] = "floor_c..floor_sss: the rank floors must rise from C to SSS (kept the defaults)"
    end
    return out, problems
end

return M
