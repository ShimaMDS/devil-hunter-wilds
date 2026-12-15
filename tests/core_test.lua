-- Tests of the DMC5 core (dmc5rank.lua), meters.lua, the common interface of both cores (view / take_events /
-- upgrade / react "damage" / ranks 0..7) and the DMC5 part of tune.lua.
-- Run from .claude\dhw:  lua54 tests\core_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local dmc = require("DevilHunterWilds.dmc5rank")
local style = require("DevilHunterWilds.style")
local tune = require("DevilHunterWilds.tune")
local meters = require("DevilHunterWilds.meters")

local cases = 0
local function check(cond, what)
    if not cond then error("FAIL: " .. what, 2) end
end
local function approx(a, b, eps) return math.abs(a - b) <= (eps or 1e-6) end
local function case(name, fn)
    cases = cases + 1
    fn()
    print("  ok    " .. name)
end

local DT = 0.05
local S
local keyn = 0
-- The mechanics cases below were written with the first point values (60 / 150 / extra 15): fresh() pins them, so the
-- rules stay tested whatever the tuned defaults are (the defaults themselves are checked in the tune.lua case).
local MECH_POINTS = { pts_light = 60, pts_heavy = 150, pts_extra = 15 }
local function fresh(over)
    local t = tune.copy(tune.dmc5_defaults)
    for k, v in pairs(MECH_POINTS) do t[k] = v end
    if over then for k, v in pairs(over) do t[k] = v end end
    S = dmc.new(t)
    return S
end
local function run(seconds, dt)
    dt = dt or DT
    local n = math.floor(seconds / dt + 0.5)
    for _ = 1, n do dmc.tick(S, dt) end
end
-- a first hit of a fresh key worth `points` (light points scaled)
local function gain(points)
    keyn = keyn + 1
    dmc.hit(S, { key = "k" .. keyn, heavy = false, points_scale = points / S.tune.pts_light })
end
local function put(rank, gauge)  -- set a state directly, no guard / grace
    S.rank, S.gauge, S.guard_left, S.grace_left = rank, gauge, 0.0, 0.0
    S.caution_on, S.caution_t = false, 0.0
end
local out = {}
local function events()
    local n = dmc.take_events(S, out)
    return n
end

-- ------------------------------------------------------------------ DMC5 rules

case("rank-up with carry, guard and one event", function()
    fresh()
    gain(399)
    check(S.rank == 0 and approx(S.gauge, 399) and events() == 0, "no rank-up below 400")
    gain(51)
    check(S.rank == 1 and approx(S.gauge, 50), "carry into D")
    check(events() == 1 and out[1].type == "rank_up" and out[1].from == 0 and out[1].to == 1, "event 0 -> 1")
    check(approx(S.guard_left, 1.5), "guard 1.5 s")
    local v = dmc.view(S)
    check(v.rank == 1 and approx(v.fill, 50 / 500) and v.guard == true and v.visible, "view after rank-up")
end)

case("several rank-ups from one big gain, one event each", function()
    fresh()
    gain(400 + 500 + 600 + 10)
    check(S.rank == 3 and approx(S.gauge, 10), "0 -> B with 10 left")
    check(events() == 3, "three events")
    check(out[1].from == 0 and out[1].to == 1 and out[2].from == 1 and out[2].to == 2
        and out[3].from == 2 and out[3].to == 3 and out[3].type == "rank_up", "in order")
end)

case("SSS caps the gauge", function()
    fresh()
    put(7, 990)
    gain(500)
    check(S.rank == 7 and approx(S.gauge, 1000) and events() == 0, "capped, no event")
    check(approx(dmc.view(S).fill, 1.0), "fill 1")
    fresh()
    gain(400 + 500 + 600 + 800 + 1000 + 1000 + 1000 + 5000)  -- everything at once
    check(S.rank == 7 and S.gauge <= 1000 and events() == 7, "all the way up")
end)

case("drain per rank and drain_scale", function()
    fresh()
    local sp = { 0.5, 0.75, 1, 1.3, 1.7, 2.1, 2.5, 3 }
    for r = 0, 7 do
        put(r, 300)
        run(1.0)
        check(approx(S.gauge, 300 - sp[r + 1] * 60 * 0.5, 1e-4), "rank " .. r .. " drains " .. sp[r + 1] * 30 .. "/s")
    end
    fresh({ drain_scale = 1.0 })
    put(3, 500)
    run(1.0)
    check(approx(S.gauge, 500 - 1.3 * 60, 1e-4), "drain_scale 1.0")
    check(approx(dmc.drain_per_s(7), 90), "drain_per_s SSS default = 90")
    fresh({ drain_scale = 0 })
    put(3, 500)
    run(5.0)
    check(approx(S.gauge, 500), "drain_scale 0: none")
end)

case("guard after rank-up: no drain for 1.5 s", function()
    fresh()
    put(2, 590)
    gain(30)  -- C -> B, 20 over
    check(S.rank == 3 and approx(S.gauge, 20), "up")
    S.grace_left = 0.0
    run(1.4)
    check(approx(S.gauge, 20), "frozen in the guard")
    run(0.3)
    check(S.gauge < 20, "drains after it")
end)

case("grace after a scoring hit: no drain for 1.0 s", function()
    fresh()
    put(2, 300)
    gain(10)
    check(approx(S.grace_left, 1.0), "grace set")
    run(0.9)
    check(approx(S.gauge, 310), "no drain in the grace")
    run(0.5)
    check(S.gauge < 310, "drains after")
    fresh({ grace_after_hit_s = 0 })
    put(2, 300)
    gain(10)
    run(0.5)
    check(S.gauge < 310, "grace 0: drains at once")
end)

case("caution timing: 3 s below S, 2 s at S and above", function()
    fresh()
    put(3, 0.0)  -- B, empty
    run(2.9, 0.1)
    local v = dmc.view(S)
    check(S.rank == 3 and v.caution and approx(v.caution, 2.9 / 3.0, 1e-6), "counting at 2.9 s")
    check(approx(v.caution_left, 0.1, 1e-6), "caution_left = seconds until the drop (3 s countdown, 2.9 elapsed)")
    run(0.1, 0.1)
    check(S.rank == 2 and events() == 1 and out[1].type == "rank_down" and out[1].from == 3 and out[1].to == 2
        and out[1].cause == "decay", "B -> C at 3.0 s")
    check(approx(S.guard_left, 1.5) and S.gauge == 0 and dmc.view(S).caution == nil, "guard, no caution in it")
    fresh()
    put(5, 0.0)  -- S
    run(1.9, 0.1)
    check(S.rank == 5, "S holds at 1.9 s")
    check(approx(dmc.view(S).caution_left, 0.1, 1e-6), "S: caution_left counts down from 2 s")
    run(0.1, 0.1)
    check(S.rank == 4, "S -> A at 2.0 s")
    fresh()
    put(4, 0.0)  -- A: 3 s
    run(2.9, 0.1)
    check(S.rank == 4, "A holds at 2.9 s")
end)

case("any gain cancels the countdown", function()
    fresh()
    put(3, 0.0)
    run(2.0)
    check(dmc.view(S).caution ~= nil, "counting")
    gain(5)
    check(dmc.view(S).caution == nil and S.rank == 3, "cancelled")
    check(dmc.view(S).caution_left == nil, "caution_left nil when not counting")
    S.grace_left = 0.0
    run(2.5)
    check(S.rank == 3, "restarts from 0 when empty again")
end)

case("decay chain SSS -> none, one step every guard + countdown", function()
    fresh()
    put(7, 0.0)
    local times, froms = {}, {}
    local t = 0.0
    for _ = 1, 400 do
        dmc.tick(S, 0.1)
        t = t + 0.1
        local n = events()
        for i = 1, n do times[#times + 1] = t; froms[#froms + 1] = out[i].from * 10 + out[i].to end
    end
    check(#times == 7, "seven drops")
    check(froms[1] == 76 and froms[2] == 65 and froms[3] == 54 and froms[7] == 10, "SSS, SS, S, ... D -> none")
    check(approx(times[1], 2.0, 0.11), "first after 2 s")
    check(approx(times[2] - times[1], 3.5, 0.11) and approx(times[3] - times[2], 3.5, 0.11), "3.5 s steps at S+")
    check(approx(times[4] - times[3], 4.5, 0.11) and approx(times[5] - times[4], 4.5, 0.11), "4.5 s steps below S")
    check(S.rank == 0, "none")
    run(10)
    check(events() == 0 and S.rank == 0, "nothing more at none")
end)

case("penalty: two ranks, gauge 0, guard, concentration, one charge per run", function()
    fresh()
    S.conc = 50.0
    check(dmc.react(S, "knockdown", true) == nil, "first reaction after reset pays nothing")
    dmc.react(S, nil, true)
    put(5, 700)  -- S
    check(dmc.react(S, "knockdown", true) == "knockdown", "paid")
    check(S.rank == 3 and S.gauge == 0 and approx(S.guard_left, 1.5), "S -> B, gauge 0, guard")
    check(approx(S.conc, 35), "concentration -15")
    check(events() == 1 and out[1].type == "rank_down" and out[1].from == 5 and out[1].to == 3
        and out[1].cause == "hit", "event S -> B cause hit")
    check(dmc.react(S, "knockdown", true) == nil and dmc.react(S, "caught", true) == nil, "same run: no second charge")
    dmc.react(S, nil, true)
    put(2, 100)
    check(dmc.react(S, "caught", true) == "caught", "caught pays")
    check(S.rank == 0 and approx(S.conc, 5), "C -> none, concentration -30 (floored at 0 would be 5)")
    check(events() == 1 and out[1].from == 2 and out[1].to == 0, "C -> none event")
    dmc.react(S, nil, true)
    put(1, 100)
    dmc.react(S, "knockdown", true)
    check(S.rank == 0 and S.conc == 0.0, "D -> none, concentration floored at 0")
    -- a rank-less hit pays but has no event
    events()
    dmc.react(S, nil, true)
    put(0, 50)
    check(dmc.react(S, "knockdown", true) == "knockdown" and S.gauge == 0 and events() == 0, "no rank: gauge emptied, no event")
    -- the killing blow
    dmc.react(S, nil, true)
    put(4, 10)
    check(dmc.react(S, "knockdown", false) == nil and S.rank == 4, "dead: nothing")
    -- a none reaction does not use the charge
    dmc.react(S, nil, true)
    check(dmc.react(S, "none", true) == nil, "none costs nothing")
    check(dmc.react(S, "knockdown", true) == "knockdown" and S.rank == 2, "a knockdown after it still pays")
end)

case("penalty: S and above land on B (DMC5, recorded 2026-12-09), lower ranks lose two", function()
    for _, c in ipairs({ { 7, 3 }, { 6, 3 }, { 5, 3 }, { 4, 2 }, { 3, 1 }, { 2, 0 }, { 1, 0 } }) do
        fresh()
        dmc.react(S, nil, true)
        put(c[1], 100)
        dmc.react(S, "knockdown", true)
        check(S.rank == c[2], string.format("hit at %d lands on %d (got %d)", c[1], c[2], S.rank))
    end
end)

case("penalty setting: damage pays only in every_hit mode", function()
    fresh({ penalty_mode = "knockdown_caught" })
    dmc.react(S, nil, true)
    dmc.react(S, "none", true)
    dmc.react(S, nil, true)
    put(5, 100)
    S.conc = 40
    check(dmc.react(S, "damage", true) == nil and S.rank == 5, "knockdown_caught: damage is free")
    dmc.react(S, nil, true)
    fresh({ penalty_mode = "every_hit" })
    dmc.react(S, nil, true)
    put(5, 100)
    S.conc = 40
    check(dmc.react(S, "damage", true) == "damage" and S.rank == 3 and approx(S.conc, 30), "every_hit: pays, conc -10")
    dmc.react(S, nil, true)
    put(3, 100)
    check(dmc.react(S, "damage", true) == "damage" and S.rank == 1, "each hit after the run ends")
end)

case("same-move timer: scaled by rank, repeat x0.25, removed on repeat", function()
    fresh()
    local mag = { [0] = 1, 1, 1, 1.25, 1.5, 2, 3, 4 }
    for r = 0, 7 do
        fresh()
        put(r, 0)
        dmc.hit(S, { key = "x", heavy = false })
        check(S.ntimers == 1 and approx(S.timers[1].left, 5.0 * mag[r]), "timer at rank " .. r)
    end
    fresh()
    dmc.hit(S, { key = "a", heavy = false })
    check(approx(S.gauge, 60) and S.last_repeat == false, "first: 60")
    dmc.hit(S, { key = "a", heavy = false })
    check(approx(S.gauge, 75) and S.last_repeat == true and S.ntimers == 0, "repeat: +15, timer gone")
    dmc.hit(S, { key = "a", heavy = true })
    check(approx(S.gauge, 75 + 150) and S.ntimers == 1, "then a first hit again, heavy 150")
    -- timer runs out
    fresh()
    dmc.hit(S, { key = "a" })
    run(5.1)
    check(S.ntimers == 0, "expired")
    -- scale and the table of timers: the 17th evicts the oldest
    fresh()
    for i = 1, 17 do dmc.hit(S, { key = "t" .. i }); run(0.1) end
    check(S.ntimers == 16, "table full: 16")
end)

case("upgrade adds the difference once", function()
    fresh()
    dmc.hit(S, { key = "m", heavy = false })
    dmc.upgrade(S, { key = "m" })
    check(approx(S.gauge, 150), "60 + 90 = heavy 150")
    fresh()
    dmc.hit(S, { key = "m", heavy = false, points_scale = 0.5 })
    dmc.upgrade(S, { key = "m", points_scale = 0.5 })
    check(approx(S.gauge, 75), "scaled: 30 + 45")
    check(S.last_heavy == true, "marked heavy")
end)

case("meters on first hit, use_gain, cart keeps them, reset clears", function()
    fresh()
    dmc.hit(S, { key = "a", heavy = false })
    check(S.mp == 1 and S.skill == 1, "light +1")
    dmc.hit(S, { key = "b", heavy = true })
    check(S.mp == 3 and S.skill == 3, "heavy +2")
    dmc.hit(S, { key = "b", heavy = true })
    check(S.mp == 3, "repeat: none")
    dmc.use(S, { use_gain = true })
    check(S.mp == 4 and S.skill == 4, "use_gain")
    dmc.add_meters(S, 0, 0, 120)
    check(S.conc == 100 and S.mp == 5 and S.skill == 5 and S.overflows == 1, "overflow rule")
    gain(2000)
    local r, mp = S.rank, S.mp
    events()
    dmc.cart(S)
    check(S.rank == 0 and S.gauge == 0 and S.mp == mp and r > 0 and events() == 1 and out[1].cause == "cart"
        and out[1].from == r and out[1].to == 0, "cart")
    gain(450)
    events()
    dmc.reset(S)
    check(S.rank == 0 and S.mp == 0 and S.skill == 0 and S.conc == 0 and S.ntimers == 0, "reset clears")
    check(events() == 1 and out[1].cause == "reset", "reset event")
    dmc.reset(S)
    check(events() == 0, "no event when rank was 0")
end)

case("view: reused table, fields, visibility and linger", function()
    fresh()
    local v1 = dmc.view(S)
    check(v1.rank == 0 and v1.fill == 0 and v1.caution == nil and v1.visible == false and v1.power == 0
        and v1.guard == false, "idle view")
    gain(10)
    local v2 = dmc.view(S)
    check(v1 == v2, "the same table each call")
    check(v2.visible == true, "linger shows it")
    run(3.1)
    check(dmc.view(S).visible == false, "hidden after the linger at rank 0")
    gain(450)
    run(10)
    check(dmc.view(S).visible == true or S.rank == 0, "visible while ranked")
    check(type(v2.skill) == "number" and type(v2.mp) == "number" and type(v2.conc) == "number", "meters")
end)

case("events: pool tables are reused, out is cleaned", function()
    fresh()
    gain(1500)
    local n = dmc.take_events(S, out)
    local first = out[1]
    check(n == 3 and out[3] ~= nil, "three")
    gain(900)
    n = dmc.take_events(S, out)
    check(out[1] == first, "the pool table is reused")
    check(out[n + 1] == nil, "stale entries removed")
    check(dmc.take_events(S, out) == 0 and out[1] == nil, "empty")
    -- overflow of the pool never errors
    fresh()
    for _ = 1, 40 do put(0, 0); gain(1400); put(0, 0); dmc.reset(S); S.rank = 3; dmc.reset(S) end
    check(dmc.take_events(S, out) <= 16, "capped at the pool size")
end)

case("no allocation per frame", function()
    fresh()
    put(5, 500)
    local v
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for i = 1, 20000 do
        dmc.tick(S, 0.016)
        v = dmc.view(S)
        dmc.take_events(S, out)
        dmc.react(S, nil, true)
        if i % 500 == 0 then dmc.hit(S, { key = "same", heavy = false }) end
        if i % 3000 == 0 then put(5, 500) end
    end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 8, "garbage grown by " .. grown .. " KB (move tables above are the test's own)")
    -- same for style.lua
    S = style.new(tune.copy(tune.defaults))
    local st = S
    style.hit(st, { key = "q" })
    collectgarbage("collect"); collectgarbage("stop")
    before = collectgarbage("count")
    for _ = 1, 20000 do
        style.tick(st, 0.016)
        style.view(st)
        style.take_events(st, out)
        style.react(st, nil, true)
    end
    grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 8, "style.lua garbage grown by " .. grown .. " KB")
end)

-- ------------------------------------------------------------------ meters.lua

case("meters.lua: caps and overflow rules (shared)", function()
    local s = { conc = 0, mp = 0, skill = 0, overflows = 0 }
    meters.reset(s)
    meters.add(s, 0, 0, 101)
    check(s.conc == 100 and s.mp == 1 and s.skill == 1 and s.overflows == 1, "conc over")
    s.conc = 0; s.skill = 0; s.mp = 0; s.overflows = 0
    meters.add(s, 0, 101, 0)
    check(s.skill == 100 and s.mp == 1 and s.conc == 0.5 and s.overflows == 1, "skill over")
    meters.add(s, 500, 0, 0)
    check(s.mp == 100, "mp capped")
    meters.add(s, -500, -500, -500)
    check(s.mp == 0 and s.skill == 0 and s.conc == 0, "floored")
    local v = {}
    s.mp, s.skill, s.conc = 1, 2, 3
    meters.into_view(v, s)
    check(v.mp == 1 and v.skill == 2 and v.conc == 3, "into_view")
end)

-- ------------------------------------------------------------------ tune.lua, DMC5 keys

case("tune: DMC5 defaults, limits, merge", function()
    local d = tune.dmc5_defaults
    for key, lim in pairs(tune.dmc5_limits) do
        check(type(d[key]) == "number" and d[key] >= lim[1] and d[key] <= lim[2], "default in limits: " .. key)
    end
    for key in pairs(d) do
        check(tune.dmc5_limits[key] or tune.modes[key], "every default has a limit or a mode: " .. key)
    end
    check(d.gauge_max_0 == 400 and d.gauge_max_3 == 800 and d.gauge_max_7 == 1000 and d.drain_speed_5 == 2.1
        and d.repeat_mag_7 == 4 and d.drain_scale == 0.5 and d.guard_s == 1.5 and d.caution_s == 3.0
        and d.caution_high_s == 2.0 and d.pen_ranks == 2 and d.pts_light == 90 and d.pts_heavy == 220 and d.pts_extra == 22
        and d.repeat_mult == 0.25 and d.grace_after_hit_s == 1.0 and d.penalty_mode == "every_hit", "values")
    local m, problems = tune.merge(d, { drain_scale = 99, pts_light = "x", penalty_mode = "knockdown_caught",
        gauge_max_2 = 650.4, bogus = 1, floor_c = 5, decay_scale = 2 })
    check(m.drain_scale == 10 and m.pts_light == 90 and m.penalty_mode == "knockdown_caught", "clamp / type / mode")
    check(m.gauge_max_2 == 650 and math.type(m.gauge_max_2) == "integer", "int key")
    check(m.floor_c == nil and m.decay_scale == nil, "the MHGU core's keys are ignored here")
    check(m.bogus == nil and #problems >= 2, "unknown reported")
    local bad = tune.merge(d, { penalty_mode = "sideways" })
    check(bad.penalty_mode == "every_hit", "bad mode kept default")
    check(d.drain_scale == 0.5, "defaults untouched")
    -- the same loaded table works for both cores
    local loaded = { drain_scale = 2, decay_scale = 3, grace_s = 4 }
    local a, b = tune.merge(tune.dmc5_defaults, loaded), tune.merge(tune.defaults, loaded)
    check(a.drain_scale == 2 and a.decay_scale == nil and b.decay_scale == 3 and b.grace_s == 4 and b.drain_scale == nil,
        "one tune.json, two cores")
    check(b.floor_c == 60 and tune.merge(tune.defaults, { floor_c = 200, floor_b = 150 }).floor_c == 60, "floors check still works")
    check(dmc.new(m).tune.pts_light == 90, "a merged table builds a core")
end)

-- ------------------------------------------------------------------ the common interface of style.lua

local function fresh_style(over)
    local t = tune.copy(tune.defaults)
    if over then for k, v in pairs(over) do t[k] = v end end
    S = style.new(t)
end

case("style.lua view: ranks 0..7, fill, reuse", function()
    fresh_style()
    local v = style.view(S)
    check(v.rank == 0 and v.fill == 0 and v.visible == false and v.caution == nil and v.guard == false and v.power == 0, "style 0 = rank 0")
    S.style = 1
    check(style.view(S).rank == 1, "style 1 = D")
    S.style = 60
    v = style.view(S)
    check(v.rank == 2 and approx(v.fill, 0.0, 0.05), "C starts at 60")
    S.style = 100
    S.decay_armed = false
    v = style.view(S)
    check(approx(v.fill, 40 / 70), "fill inside C")
    S.style = 630
    check(style.view(S).rank == 7 and approx(style.view(S).fill, 1.0, 0.01), "SSS")
    check(style.view(S) == v, "same table")
    S.mp, S.skill, S.conc = 7, 8, 9
    v = style.view(S)
    check(v.mp == 7 and v.skill == 8 and v.conc == 9, "meters")
    fresh_style()
    style.add_meters(S, 1, 0, 0)
    check(style.view(S).visible == true, "linger shows meters")
end)

case("style.lua events: rank_up per rank, decay, hit, cart, reset", function()
    fresh_style({ grace_s = 0 })
    style.hit(S, { key = "a", heavy = true })
    check(style.take_events(S, out) == 1 and out[1].type == "rank_up" and out[1].from == 0 and out[1].to == 1, "none -> D")
    S.style = 0; S.decay_armed = false
    style.hit(S, { key = "b", heavy = false, })
    style.take_events(S, out)
    S.style = 50
    style.hit(S, { key = "c", heavy = true })  -- 70: D -> C
    check(style.take_events(S, out) == 1 and out[1].from == 1 and out[1].to == 2, "D -> C")
    S.style = 200
    style.hit(S, { key = "d", heavy = true })  -- 220: B -> A
    check(style.take_events(S, out) == 1 and out[1].from == 3 and out[1].to == 4, "B -> A")
    S.style = 125
    style.hit(S, { key = "e", heavy = true })  -- 145: C -> B and a multi jump
    style.take_events(S, out)
    S.style = 299; S.decay_armed = false
    style.hit(S, { key = "f", heavy = true })  -- 319: A -> S
    check(style.take_events(S, out) == 1 and out[1].to == 5, "A -> S")
    -- multi rank-up: set the hit big
    local t = tune.copy(tune.defaults); t.hit_first_heavy = 400
    S = style.new(t)
    style.hit(S, { key = "g", heavy = true })
    check(style.take_events(S, out) == 6 and out[1].from == 0 and out[6].to == 6, "one event per rank")
    -- decay
    fresh_style({ decay_scale = 4.0, grace_s = 0 })
    S.style = 61
    style.tick(S, 0.1)
    local n = 0
    for _ = 1, 200 do
        style.tick(S, 0.1)
        n = n + style.take_events(S, out)
        if n > 0 then break end
    end
    check(n == 1 and out[1].type == "rank_down" and out[1].from == 2 and out[1].to == 1 and out[1].cause == "decay", "decay C -> D")
    -- D -> none by decay
    fresh_style({ decay_scale = 4.0, grace_s = 0 })
    S.style = 5
    local got
    for _ = 1, 200 do
        style.tick(S, 0.1)
        if style.take_events(S, out) > 0 then got = out[1]; break end
    end
    check(got and got.from == 1 and got.to == 0 and got.cause == "decay" and S.style == 0, "D -> none")
    -- react / cart / reset
    fresh_style()
    S.style = 350
    style.react(S, nil, true)
    style.react(S, "none", true)
    style.react(S, nil, true)
    check(style.react(S, "knockdown", true) == "knockdown", "paid")
    check(style.take_events(S, out) == 1 and out[1].from == 5 and out[1].to == 4 and out[1].cause == "hit", "S -> A cause hit")
    style.cart(S)
    check(style.take_events(S, out) == 1 and out[1].from == 4 and out[1].to == 0 and out[1].cause == "cart", "cart: A -> none")
    S.style = 150
    style.reset(S)
    check(style.take_events(S, out) == 1 and out[1].cause == "reset" and out[1].from == 3, "reset event")
    style.reset(S)
    check(style.take_events(S, out) == 0, "none when already 0")
end)

case("style.lua: react 'damage' costs nothing, upgrade adds the difference", function()
    fresh_style()
    S.style = 350
    style.react(S, nil, true)
    style.react(S, "none", true)
    style.react(S, nil, true)
    check(style.react(S, "damage", true) == nil and S.style == 350, "damage is free in MHGU rules")
    check(style.react(S, "knockdown", true) == "knockdown", "a knockdown after it still pays")
    fresh_style()
    style.hit(S, { key = "m", heavy = false })
    local a = S.style
    style.upgrade(S, { key = "m" })
    check(S.style == a + 5 and S.last_heavy == true, "light 15 -> heavy 20")
    -- events pool reuse
    style.take_events(S, out)
    local first = out[1]
    fresh_style(); style.hit(S, { key = "n", heavy = true }); style.take_events(S, out)
    check(out[1] ~= nil, "events")
end)

case("multi-hit extras: a quarter of a light hit (DMC5 core), x repeat_mult after a repeat; MHGU core 3 / 1", function()
    fresh()
    dmc.hit(S, { key = "mh", heavy = false })
    local g = S.gauge
    S.grace_left = 0.0
    dmc.extra_hit(S, { key = "mh" })
    check(approx(S.gauge - g, 15) and approx(S.grace_left, S.tune.grace_after_hit_s), "+15 and grace")
    check(approx(S.last_points, 75), "last_points adds up")
    dmc.hit(S, { key = "mh", heavy = false })   -- repeat (timer running): x0.25
    g = S.gauge
    dmc.extra_hit(S, { key = "mh" })
    check(approx(S.gauge - g, 15 * 0.25), "repeat instance: extras x repeat_mult")
    g = S.gauge
    dmc.extra_hit(S, { key = "mh", extra_repeat_mult = 1.0 })
    check(approx(S.gauge - g, 15), "repeat instance, extra_repeat_mult 1: full extra (per-weapon MULTI)")
    S.grace_left = 0.0
    dmc.extra_hit(S, { key = "mh", no_grace = true })
    check(S.grace_left == 0.0, "no_grace (companion hits): the drain grace is not renewed")
    fresh({ pts_extra = 0 })
    dmc.hit(S, { key = "z", heavy = false }); g = S.gauge
    dmc.extra_hit(S, { key = "z" })
    check(approx(S.gauge, g), "pts_extra 0: nothing")
    local t = tune.copy(tune.defaults)
    local st = style.new(t)
    style.hit(st, { key = "a", heavy = false })
    local a = st.style
    style.extra_hit(st, { key = "a" })
    check(st.style == a + 3, "MHGU core +3")
    style.hit(st, { key = "a", heavy = false })   -- repeat
    a = st.style
    style.extra_hit(st, { key = "a" })
    check(st.style == a + 1, "MHGU core repeat: 3 // 2 = 1")
    a = st.style
    style.extra_hit(st, { key = "a", extra_repeat_mult = 1.0 })
    check(st.style == a + 3, "MHGU core repeat, extra_repeat_mult 1: full 3")
end)

case("big hit bonus: pts_heavy x scale (DMC5 core), x repeat_mult after a repeat; MHGU core floor(20 x scale)", function()
    fresh()
    dmc.hit(S, { key = "gs", heavy = true })
    local g = S.gauge
    S.grace_left = 0.0
    dmc.big_hit(S, { key = "gs", points_scale = 1.5 })
    check(approx(S.gauge - g, 150 * 1.5) and approx(S.grace_left, S.tune.grace_after_hit_s), "+225 and grace")
    dmc.hit(S, { key = "gs", heavy = true })   -- repeat
    g = S.gauge
    dmc.big_hit(S, { key = "gs", points_scale = 1.0 })
    check(approx(S.gauge - g, 150 * 0.25), "repeat: x repeat_mult")
    local st = style.new(tune.copy(tune.defaults))
    style.hit(st, { key = "g", heavy = true })
    local a = st.style
    style.big_hit(st, { key = "g", points_scale = 1.5 })
    check(st.style == a + 30, "MHGU core: 20 x 1.5")
end)

case("per-weapon repeat cut: move.repeat_mult replaces tune.repeat_mult for the hit and what follows it", function()
    fresh()
    local mv = { key = "r", heavy = false, repeat_mult = 0.5 }
    dmc.hit(S, mv)
    local g = S.gauge
    dmc.hit(S, mv)                                   -- repeat: 60 x 0.5
    check(approx(S.gauge - g, 30), "repeat pays x0.5, got " .. (S.gauge - g))
    g = S.gauge
    dmc.extra_hit(S, { key = "r" })                  -- extra of a repeat: the hit's 0.5, not 0.25
    check(approx(S.gauge - g, 7.5), "extra of a repeat x0.5")
    g = S.gauge
    dmc.upgrade(S, { key = "r" })                    -- (150 - 60) x 0.5
    check(approx(S.gauge - g, 45), "upgrade of a repeat x0.5")
    fresh()
    local plain = { key = "p", heavy = false }
    dmc.hit(S, plain); g = S.gauge; dmc.hit(S, plain)
    check(approx(S.gauge - g, 15), "no repeat_mult: tune's 0.25")
end)

case("skill bonus: flat points, grace, no timer, no meters; total counts every point", function()
    fresh()
    dmc.bonus(S, 300)
    check(S.rank == 1 or S.gauge > 0, "bonus scored")
    check(S.ntimers == 0, "no move timer")
    check(approx(S.total, 300), "total 300")
    check(S.grace_left > 0, "holds off the drain")
    local g, r = S.gauge, S.rank
    dmc.bonus(S, 0); dmc.bonus(S, -5); dmc.bonus(S, nil)
    check(S.gauge == g and S.rank == r and approx(S.total, 300), "zero / negative / nil add nothing")
end)

case("score.lua: success actions give one bonus per kind per gap; attempts and the follow-up attack give none", function()
    local score = require("DevilHunterWilds.score")
    fresh()
    local sc = score.new({ core = dmc, s = S, weapon_key = function() return "DB" end })
    score.action_changed(sc, 1, "Wp02Action.cKijinDodge", 0.0)
    check(S.total == 0, "a plain dodge: nothing")
    score.action_changed(sc, 2, "Wp02Action.cJustDodgeFront", 0.1)
    check(approx(S.total, score.BONUS_PTS.evade), "perfect evade pays")
    score.action_changed(sc, 3, "Wp02Action.cJustDodgeAttack", 0.3)
    score.action_changed(sc, 4, "Wp02Action.cJustDodgeBack", 0.6)
    check(approx(S.total, score.BONUS_PTS.evade), "follow-up attack and a second just-dodge inside the gap: nothing")
    score.action_changed(sc, 5, "Wp09Action.cGuardReaction_Tech", 0.7)
    check(approx(S.total, score.BONUS_PTS.evade + score.BONUS_PTS.guard), "perfect guard: its own kind")
    score.action_changed(sc, 6, "Wp06Action.cGuardReaction_Small", 0.8)
    score.action_changed(sc, 7, "Wp03Action.cMikiriSlash", 0.9)
    check(approx(S.total, score.BONUS_PTS.evade + score.BONUS_PTS.guard), "a plain guard reaction or a counter attempt: nothing")
    score.action_changed(sc, 8, "Wp11Action.cJustDodge", 2.0)
    check(approx(S.total, 2 * score.BONUS_PTS.evade + score.BONUS_PTS.guard), "Bow's Discerning Dodge after the gap pays")
    check(sc.bonus_n.evade == 2 and sc.bonus_n.guard == 1, "counts")
end)

case("score.lua: a counter and a perfect evade share one window; a guard has its own", function()
    local score = require("DevilHunterWilds.score")
    fresh()
    local sc = score.new({ core = dmc, s = S, weapon_key = function() return "DB" end })
    local P = score.BONUS_PTS
    check(score.bonus_event(sc, "counter", 1.0), "LS counter pays")
    check(not score.bonus_event(sc, "counter", 1.5), "second counter inside the gap: nothing")
    score.action_changed(sc, 1, "Wp02Action.cJustDodgeFront", 1.6)
    check(approx(S.total, P.counter), "perfect evade right after a counter (same dodge): nothing")
    check(score.bonus_event(sc, "guard", 1.7), "a guard has its own window")
    check(score.bonus_event(sc, "counter", 2.1), "after the gap: pays again")
    check(approx(S.total, 2 * P.counter + P.guard), "total")
    check(sc.bonus_n.counter == 2 and sc.bonus_n.guard == 1 and (sc.bonus_n.evade or 0) == 0, "counts by kind")
end)

case("score.lua: Switch Axe Counter Rising Slash: the success action pays counter, the stance does not", function()
    local score = require("DevilHunterWilds.score")
    fresh()
    local sc = score.new({ core = dmc, s = S, weapon_key = function() return "SA" end })
    score.action_changed(sc, 1, "app.Wp08Action.cSwordCounterSlash", 0.0)
    check(S.total == 0, "the stance (an attempt): nothing")
    score.action_changed(sc, 2, "app.Wp08Action.cSwordCounterSlashSuccess", 0.2)
    check(approx(S.total, score.BONUS_PTS.counter), "the success pays counter")
    check(sc.bonus_n.counter == 1, "counted as a counter")
    check(score.is_counter_stance("app.Wp08Action.cSwordCounterSlash"), "stance name")
    check(score.is_counter_stance("app.Wp08Action.cSwordCounterSlashSuccess"), "success name")
    check(not score.is_counter_stance("app.Wp08Action.cSwordUSlashRight") and not score.is_counter_stance(nil), "others")
end)

case("score.lua: Lance Charge Counter on the guard point pays +150 (guard window); the stance and the release don't", function()
    local score = require("DevilHunterWilds.score")
    fresh()
    local sc = score.new({ core = dmc, s = S, weapon_key = function() return "Lance" end })
    score.action_changed(sc, 1, "app.Wp06Action.cFinishStingerChargeSP_01", 0.0)
    score.action_changed(sc, 2, "app.Wp06Action.cFinishCounterStinger", 0.5)
    check(S.total == 0, "the stance and the released stinger (paid by damageMikiriSuccess): nothing here")
    score.action_changed(sc, 3, "app.Wp06Action.cFinishCounterToGuardPoint_Small_StabUp", 3.0)
    check(approx(S.total, 150) and score.BONUS_PTS.guardpoint == 150, "guard point counter pays 150")
    score.action_changed(sc, 4, "app.Wp06Action.cGuardReaction_Tech", 3.5)
    check(approx(S.total, 150), "a perfect guard inside the guard window: nothing more")
    score.action_changed(sc, 5, "app.Wp06Action.cFinishCounterToGuardPoint_Middle_Stab", 5.0)
    check(approx(S.total, 300) and sc.bonus_n.guardpoint == 2, "after the gap: pays again")
end)

case("score.lua: a won Power Clash (cBlockFinish) pays; the clash itself and its end do not", function()
    local score = require("DevilHunterWilds.score")
    fresh()
    local sc = score.new({ core = dmc, s = S, weapon_key = function() return "Lance" end })
    score.action_changed(sc, 1, "Wp06Action.cGuardReaction_Block", 0.0)
    score.action_changed(sc, 2, "Wp06Action.cBlockEnd", 0.5)
    check(S.total == 0, "clash start / end: nothing")
    score.action_changed(sc, 3, "Wp06Action.cBlockFinish", 2.5)
    score.action_changed(sc, 4, "Wp01Action.cBlockFinishChaseMoveSlash", 3.0)
    check(approx(S.total, score.BONUS_PTS.clash) and sc.bonus_n.clash == 1, "the finisher pays once")
end)

case("both cores answer the same functions", function()
    local fns = { "new", "reset", "cart", "hit", "upgrade", "extra_hit", "big_hit", "tick", "react", "add_meters", "view", "take_events" }
    for _, f in ipairs(fns) do
        check(type(dmc[f]) == "function", "dmc5rank." .. f)
        check(type(style[f]) == "function", "style." .. f)
    end
end)

print("ok " .. cases)
