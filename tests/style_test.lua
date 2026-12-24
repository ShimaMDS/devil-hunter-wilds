-- Tests of the style core (style.lua) and the tuning (tune.lua). Run from .claude\dhw:  lua54 tests\style_test.lua
-- Ported from the MHGU plugin's core_test.c (the rule cases run with World's numbers, the tuning cases say theirs).
package.path = "src/reframework/autorun/?.lua;" .. package.path

local style = require("DevilHunterWilds.style")
local tune = require("DevilHunterWilds.tune")

local cases = 0
local function check(cond, what)
    if not cond then error("FAIL: " .. what, 2) end
end
local function approx(a, b, eps) return math.abs(a - b) <= (eps or 1e-9) end
local function case(name, fn)
    cases = cases + 1
    fn()
    print("  ok    " .. name)
end

local FRAME = 0.025  -- 40 fps; tick edges are checked a few frames either side, so float drift cannot matter

local S
local function world_tune()  -- World's numbers: no decay scaling, no grace, flat-point penalties
    local t = tune.copy(tune.defaults)
    t.decay_scale, t.grace_s, t.knockdown_mode, t.caught_mode = 1.0, 0.0, "points", "points"
    return t
end
local function fresh() S = style.new(world_tune()) end
local function fresh_mhgu() S = style.new(tune.copy(tune.defaults)) end
local function run(frames, dt)
    dt = dt or FRAME
    for _ = 1, frames do style.tick(S, dt) end
end
local function mv(key, heavy, use_gain) return { key = key, heavy = heavy or false, use_gain = use_gain or false } end

-- ------------------------------------------------------------------ 0.2.4

case("0.2.4: a repeated move that turns heavy pays what a repeated heavy move pays", function()
    fresh()
    style.hit(S, mv("a", true)); local s0 = S.style
    style.hit(S, mv("a", true)); local named = S.style - s0
    fresh()
    style.hit(S, mv("a")); style.upgrade(S, mv("a")); s0 = S.style
    style.hit(S, mv("a")); style.upgrade(S, mv("a"))
    check(approx(S.style - s0, named), "repeat + upgrade = " .. (S.style - s0) .. ", want " .. named)
end)

-- ------------------------------------------------------------------ ranks

case("ranks and floors", function()
    local at = { 0, 59, 60, 129, 130, 209, 210, 299, 300, 399, 400, 509, 510, 630 }
    local want = { 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7 }
    for i = 1, #at do check(style.rank(at[i]) == want[i], "rank " .. at[i]) end
    check(style.letter(1) == "D" and style.letter(6) == "SS" and style.letter(7) == "SSS", "letters")
    check(style.decay_amount(0) == 2 and style.decay_amount(59) == 2 and style.decay_amount(60) == 3
        and style.decay_amount(300) == 6 and style.decay_amount(509) == 7 and style.decay_amount(630) == 8, "amounts")
    check(style.rank_progress(0) == 0.0 and style.rank_progress(30) == 0.5 and style.rank_progress(60) == 0.0
        and style.rank_progress(570) == 0.5 and style.rank_progress(630) == 1.0, "progress")
    check(style.rank_floor(1) == 0 and style.rank_floor(7) == 510, "floor")
    local t = tune.copy(tune.defaults)
    t.floor_c = 100
    check(style.rank(99, t) == 1 and style.rank(100, t) == 2, "rank with a custom tune")
end)

-- ------------------------------------------------------------------ hits

case("light first / repeat / first again", function()
    fresh()
    style.hit(S, mv("a"))
    check(S.style == 15 and S.mp == 1.0 and S.skill == 1.0 and S.conc == 0.0 and S.ntimers == 1 and not S.last_repeat, "first")
    style.hit(S, mv("a"))
    check(S.style == 20 and S.mp == 1.0 and S.skill == 1.0 and S.ntimers == 0 and S.last_repeat, "repeat")
    style.hit(S, mv("a"))
    check(S.style == 35 and S.mp == 2.0 and S.skill == 2.0 and S.ntimers == 1, "first again")
end)

case("heavy hits and number keys", function()
    fresh()
    style.hit(S, mv(16, true))
    check(S.style == 20 and S.mp == 2.0 and S.skill == 2.0 and S.last_heavy == true, "heavy first")
    style.hit(S, mv(16, true))
    check(S.style == 27 and S.mp == 2.0 and S.last_repeat, "heavy repeat +7")
    style.hit(S, mv(87, true))
    check(S.style == 47 and S.mp == 4.0 and S.skill == 4.0, "another heavy first")
    style.hit(S, mv(4))
    check(S.style == 62 and S.mp == 5.0 and S.last_heavy == false, "light, its own first")
    style.hit(S, mv(16, true))
    check(S.style == 82 and S.mp == 7.0 and not S.last_repeat, "timer used up: first again")
end)

case("timer expiry after 5 s", function()
    fresh()
    style.hit(S, mv("a"))
    run(190)  -- 4.75 s
    check(S.ntimers == 1, "still running")
    run(20)   -- 5.25 s
    check(S.ntimers == 0, "gone")
    local st, mp = S.style, S.mp
    style.hit(S, mv("a"))
    check(S.style == st + 15 and S.mp == mp + 1.0, "a first hit again")
end)

case("style cap at 630", function()
    fresh()
    S.style = 625
    style.tick(S, 0.0)
    style.hit(S, mv(1, true))
    check(S.style == 630, "capped")
end)

case("16 timers: the one with least time left goes", function()
    fresh()
    for k = 1, 20 do style.hit(S, mv(100 + k)); style.tick(S, FRAME) end
    check(S.ntimers == 16 and S.hits == 20, "at most 16")
    -- keys 105..120 remain (101..104 were dropped, oldest first)
    S.style = 0
    style.hit(S, mv(101))
    check(not S.last_repeat, "101 was dropped: a first hit")
    style.hit(S, mv(120))
    check(S.last_repeat, "120 was still there: a repeat")
    -- 16 distinct keys, then a 17th evicts the oldest
    fresh()
    for k = 1, 16 do style.hit(S, mv(k)); style.tick(S, FRAME) end
    style.hit(S, mv(17))
    check(S.ntimers == 16, "still 16")
    style.hit(S, mv(2))
    check(S.last_repeat, "2 survived")
    style.hit(S, mv(1))
    check(not S.last_repeat, "1 (least time left) was evicted")
end)

-- ------------------------------------------------------------------ decay

case("decay timing: first tick 0.8 s, then every 0.5 s, disarm at 0", function()
    fresh()
    style.hit(S, mv("a"))  -- 15
    run(30)                -- 0.75 s
    check(S.style == 15, "no tick before 0.8 s")
    run(4)                 -- 0.85 s
    check(S.style == 13 and S.decay_ticks == 1, "first tick: D -2")
    run(16)                -- 1.25 s
    check(S.style == 13, "not yet")
    run(4)                 -- 1.35 s
    check(S.style == 11 and S.decay_ticks == 2, "+0.5 s")
    run(180)               -- 5.85 s: 15 -> 0 takes 8 ticks
    check(S.style == 0 and not S.decay_armed and S.decay_ticks == 8, "empty, disarmed")
    run(400)
    check(S.decay_ticks == 8, "nothing at 0")
    style.hit(S, mv("b"))
    run(30)
    check(S.style == 15, "re-armed: first tick 0.8 s away again")
    run(4)
    check(S.style == 13, "and it ticks")
end)

case("decay by rank, and at 30 fps", function()
    local start = { 59, 129, 209, 299, 399, 509, 630 }
    local drop = { 2, 3, 4, 5, 6, 7, 8 }
    for i = 1, 7 do
        fresh()
        S.style = start[i]
        style.tick(S, 0.0)  -- arms
        run(34)
        check(S.style == start[i] - drop[i], "rank " .. i)
    end
    fresh()
    S.style = 300
    run(177, 1 / 30)  -- 5.9 s: ticks at 0.8, 1.3 ... 5.8 s
    check(S.decay_ticks == 11 and S.style == 300 - 6 - 10 * 5, "11 ticks at 30 fps")
end)

case("dt clamping", function()
    fresh()
    style.hit(S, mv("a"))
    style.tick(S, 100000.0)  -- a hitch counts as one 0.1 s frame
    check(S.style == 15 and S.ntimers == 1 and S.timers[1].left == 5.0 - 0.1, "huge dt")
    local left = S.timers[1].left
    style.tick(S, 0 / 0)
    style.tick(S, -5.0)
    check(S.style == 15 and S.timers[1].left == left, "NaN and negative do nothing")
    style.tick(S, 0.05)
    check(approx(S.timers[1].left, left - 0.05), "normal dt")
end)

case("linger", function()
    fresh()
    check(S.linger == 0.0, "none at start")
    style.hit(S, mv("a"))
    check(S.linger == 3.0, "set on a change")
    run(120)
    check(S.linger > 0.0, "3 s not over yet (a frame left)")
    run(5)
    check(S.linger == 0.0, "counted down")
    style.add_meters(S, 1, 0, 0)
    check(S.linger == 3.0, "meters set it too")
end)

-- ------------------------------------------------------------------ meters

case("meter overflow", function()
    fresh()
    S.conc, S.mp, S.skill = 100.0, 50.0, 50.0
    style.add_meters(S, 0, 0, 1)
    check(S.conc == 100.0 and S.mp == 51.0 and S.skill == 51.0 and S.overflows == 1, "conc over: +1 MP +1 skill")
    fresh()
    S.skill, S.mp, S.conc = 100.0, 50.0, 20.0
    style.add_meters(S, 0, 2, 0)
    check(S.skill == 100.0 and S.mp == 51.0 and S.conc == 20.5, "skill over: +1 MP +0.5 conc")
    fresh()
    S.mp = 99.5
    style.add_meters(S, 2, 0, 0)
    check(S.mp == 100.0, "MP capped")
    fresh()
    S.conc, S.mp, S.skill = 100.0, 100.0, 99.5
    style.add_meters(S, 0, 0, 1)
    check(S.conc == 100.0 and S.mp == 100.0 and S.skill == 100.0 and S.overflows == 2, "chain")
    fresh()
    S.skill, S.mp, S.conc = 100.0, 100.0, 100.0
    style.hit(S, mv(1, true))
    check(S.skill == 100.0 and S.mp == 100.0 and S.conc == 100.0, "all full: nothing moves")
    fresh()
    style.add_meters(S, -5, -5, -5)
    check(S.mp == 0.0 and S.skill == 0.0 and S.conc == 0.0, "no negatives")
end)

case("use gains", function()
    fresh()
    style.use(S, mv("x", false, true))
    check(S.mp == 1.0 and S.skill == 1.0 and S.style == 0, "use_gain")
    style.use(S, mv("y", false, true))
    check(S.mp == 2.0 and S.skill == 2.0, "again")
    style.use(S, mv("z"))
    check(S.mp == 2.0 and S.skill == 2.0, "no use_gain: nothing")
end)

case("cart and reset", function()
    fresh()
    style.hit(S, mv(1, true))
    style.hit(S, mv(2))
    S.power = 120
    style.cart(S)
    check(S.style == 0 and S.power == 0 and S.mp == 3.0 and S.skill == 3.0 and not S.decay_armed, "cart keeps meters")
    S.tune.decay_scale = 2.5
    style.reset(S)
    check(S.style == 0 and S.mp == 0.0 and S.skill == 0.0 and S.conc == 0.0 and S.ntimers == 0 and S.last_key == nil
        and S.react == style.REACT_UNKNOWN and S.penalties == 0 and S.last_pen == nil, "reset clears state")
    check(S.tune.decay_scale == 2.5, "reset keeps the tuning")
end)

-- ------------------------------------------------------------------ events

case("rank-up and rank-down events", function()
    fresh()
    check(S.rank_up == nil and S.rank_down == nil, "none yet")
    S.style = 50
    style.tick(S, 0.0)
    style.hit(S, mv(1))      -- 65: D -> C
    check(S.rank_up == 2 and S.rank_down == nil, "hit crosses 60")
    S.rank_up = nil
    style.hit(S, mv(1))      -- repeat +5 inside C: no event
    check(S.rank_up == nil, "same rank: no event")
    style.hit(S, mv(2))      -- 85, still C
    S.style = 61
    S.rank_up, S.rank_down = nil, nil
    run(34)                  -- C decay takes 3: 58, down to D
    check(S.style == 58 and S.rank_down == 1 and S.rank_up == nil, "decay drops a rank")
    fresh()
    S.style = 300
    style.tick(S, 0.0)
    S.rank_up, S.rank_down = nil, nil
    style.hit(S, mv(1, true))  -- S: +20 stays S
    check(S.rank_up == nil, "heavy inside S")
    fresh()
    S.style = 500
    style.tick(S, 0.0)
    style.hit(S, mv(1, true))  -- 520: SS -> SSS
    check(S.rank_up == 7, "SS -> SSS")
    S.rank_up, S.rank_down = nil, nil
    style.cart(S)
    check(S.rank_down == 1 and S.rank_up == nil, "cart drops to D")
    -- a penalty that drops ranks
    fresh_mhgu()
    style.react(S, nil, true)
    S.style = 330
    S.rank_up, S.rank_down = nil, nil
    check(style.react(S, "knockdown", true) == "knockdown" and S.rank_down == 4, "react: S -> A")
    fresh()
    S.style = 5
    style.tick(S, 0.0)
    S.rank_down = nil
    style.hit(S, mv(1))
    check(S.rank_down == nil, "no event when the rank does not fall")
end)

-- ------------------------------------------------------------------ penalties

local function rich(st, conc, t)
    S = style.new(t or world_tune())
    check(S.react == style.REACT_UNKNOWN, "starts unknown")
    check(style.react(S, nil, true) == nil and S.react == style.REACT_CLEAR, "clear")
    S.style, S.conc, S.mp, S.skill, S.power = st, conc, 33.0, 44.0, 120
    style.tick(S, 0.0)  -- arms the decay, as a hit would have
    S.linger = 0.0
end
local function act(kind, alive)
    if alive == nil then alive = true end
    return style.react(S, kind, alive)
end

case("penalty amounts, World's points", function()
    rich(600, 80.0)
    check(act("knockdown") == "knockdown", "knockdown")
    check(S.style == 285 and S.conc == 65.0 and S.penalties == 1 and S.last_pen == "knockdown", "fixed 315, -15 conc")
    check(S.last_pen_style == 315 and S.last_pen_conc == 15.0 and S.linger == 3.0 and S.react == style.REACT_CHARGED, "last pen")
    check(S.mp == 33.0 and S.skill == 44.0 and S.power == 120 and S.decay_armed, "nothing else touched")
    rich(630, 100.0)
    check(act("caught") == "caught", "caught")
    check(S.style == 0 and S.conc == 70.0 and S.last_pen == "caught" and S.last_pen_style == 630
        and S.last_pen_conc == 30.0 and not S.decay_armed and S.linger == 3.0, "caught takes all")
end)

case("penalty clamps at 0", function()
    rich(100, 10.0)
    check(act("knockdown") == "knockdown" and S.style == 0 and S.conc == 0.0 and not S.decay_armed, "stops at 0")
    check(S.last_pen_style == 100 and S.last_pen_conc == 10.0, "took what there was")
    rich(0, 0.0)
    check(act("caught") == "caught" and S.style == 0 and S.penalties == 1 and S.last_pen_style == 0, "of nothing")
    rich(316, 15.5)
    check(act("knockdown") == "knockdown" and S.style == 1 and S.conc == 0.5 and S.decay_armed, "just over")
end)

case("penalty state machine: sequences", function()
    -- none -> knockdown pays
    rich(630, 100.0)
    check(act("none") == nil and S.react == style.REACT_UNCHARGED, "free reaction costs nothing")
    check(act("none") == nil and S.react == style.REACT_UNCHARGED, "and stays uncharged")
    check(act("knockdown") == "knockdown" and S.style == 315 and S.conc == 85.0, "none -> knockdown pays")
    -- knockdown -> knockdown in the same run pays once
    for _ = 1, 500 do check(act("knockdown") == nil, "held: once") end
    check(act("none") == nil and act("caught") == nil, "the rest of the run is free")
    check(S.style == 315 and S.conc == 85.0 and S.penalties == 1, "paid once")
    -- leaving the reactions makes the next one new
    check(act(nil) == nil and S.react == style.REACT_CLEAR, "up again")
    check(act("knockdown") == "knockdown" and S.style == 0 and S.conc == 70.0 and S.penalties == 2, "next fall pays")
    -- a pin: any phase is one charge, and the throw that ends it is not a second
    rich(630, 100.0)
    check(act("caught") == "caught", "pin")
    check(act("caught") == nil and act("knockdown") == nil and act("none") == nil, "phases and the throw")
    check(S.penalties == 1 and S.conc == 70.0, "one pin")
    -- fall straight into a grab: one event
    rich(630, 100.0)
    check(act("knockdown") == "knockdown" and act("caught") == nil and act("knockdown") == nil, "fall then grab")
    check(S.style == 315 and S.penalties == 1, "one charge")
    -- a free reaction then a grab pays
    rich(630, 100.0)
    check(act("none") == nil and act("caught") == "caught" and S.style == 0, "paralysed, then grabbed")
    -- one frame of nothing parts two falls
    rich(630, 100.0)
    check(act("knockdown") == "knockdown" and act(nil) == nil and act("knockdown") == "knockdown" and S.penalties == 2, "parted")
end)

case("first reaction after a reset pays nothing", function()
    S = style.new(world_tune())
    S.style, S.conc = 500, 50.0
    check(act("knockdown") == nil and S.react == style.REACT_CHARGED and S.style == 500, "seen first: noted only")
    check(act("knockdown") == nil and S.style == 500, "still the same fall")
    check(act(nil) == nil and act("knockdown") == "knockdown" and S.style == 185 and S.conc == 35.0, "the next one pays")
    S = style.new(world_tune())
    S.style = 500
    check(act("caught") == nil and act("knockdown") == nil and S.style == 500 and S.penalties == 0, "pin seen first")
    S = style.new(world_tune())
    check(act("none") == nil and S.react == style.REACT_UNCHARGED, "first seen free")
    check(act("knockdown") == "knockdown", "a knockdown after it still counts")
    style.reset(S)
    check(S.react == style.REACT_UNKNOWN and S.penalties == 0 and S.last_pen == nil, "reset forgets")
end)

case("dead pays nothing", function()
    rich(630, 100.0)
    check(act("knockdown", false) == nil and S.react == style.REACT_CHARGED, "the killing blow")
    check(S.style == 630 and S.conc == 100.0 and S.penalties == 0, "nothing taken")
    check(act("knockdown", true) == nil, "alive again in the same fall: still nothing")
    check(act(nil, false) == nil and S.react == style.REACT_CLEAR, "cleared while dead")
    check(act("caught", false) == nil and S.penalties == 0, "not charged for a pin either")
    rich(630, 100.0)
    check(act("none", false) == nil and act("knockdown", false) == nil and S.style == 630, "dead after a free reaction")
    -- the cart keeps the rule's state: the fall the hunter died in stays charged
    rich(630, 100.0)
    check(act("knockdown") == "knockdown", "paid")
    style.cart(S)
    check(S.style == 0 and S.conc == 85.0 and S.react == style.REACT_CHARGED and act("knockdown") == nil, "cart keeps it")
end)

case("penalties: ranks mode", function()
    local mhgu = tune.copy(tune.defaults)
    rich(330, 40.0, mhgu)  -- S -> start of A
    check(act("knockdown") == "knockdown" and S.style == 210 and S.conc == 25.0 and S.decay_armed, "one rank down")
    check(S.last_pen_style == 120 and S.last_pen_conc == 15.0 and S.penalties == 1 and S.linger == 3.0, "last pen")
    check(S.mp == 33.0 and S.skill == 44.0 and S.power == 120, "nothing else touched")
    check(act("knockdown") == nil and S.style == 210, "one charge per fall")
    local from = { 630, 510, 509, 400, 300, 210, 209, 130, 129, 60, 59, 1, 0 }
    local down1 = { 400, 400, 300, 300, 210, 130, 60, 60, 0, 0, 0, 0, 0 }
    local down2 = { 300, 300, 210, 210, 130, 60, 0, 0, 0, 0, 0, 0, 0 }
    for i = 1, #from do
        rich(from[i], 50.0, tune.copy(mhgu))
        check(act("knockdown") == "knockdown" and S.style == down1[i] and S.conc == 35.0, "down1 from " .. from[i])
        check(S.decay_armed == (down1[i] > 0) and S.last_pen_style == from[i] - down1[i], "down1 bookkeeping")
        rich(from[i], 50.0, tune.copy(mhgu))
        check(act("caught") == "caught" and S.style == down2[i] and S.conc == 20.0, "down2 from " .. from[i])
        check(S.decay_armed == (down2[i] > 0) and S.last_pen_style == from[i] - down2[i], "down2 bookkeeping")
    end
    rich(630, 100.0, tune.copy(mhgu))  -- each mode is a setting of its own
    S.tune.caught_mode = "points"
    check(act("knockdown") == "knockdown" and S.style == 400 and act(nil) == nil and act("caught") == "caught" and S.style == 0,
        "ranks knockdown, points caught")
    rich(630, 100.0, tune.copy(mhgu))
    S.tune.knockdown_mode = "points"
    check(act("knockdown") == "knockdown" and S.style == 315 and act(nil) == nil and act("caught") == "caught" and S.style == 130,
        "points knockdown, ranks caught")
    rich(630, 100.0, tune.copy(mhgu))  -- a value that is neither counts as World's points
    S.tune.knockdown_mode, S.tune.caught_mode = 7, false
    check(act("knockdown") == "knockdown" and S.style == 315 and act(nil) == nil and act("caught") == "caught" and S.style == 0,
        "stray modes act as points")
    rich(630, 100.0, tune.copy(mhgu))  -- after the fall the decay goes on from the new rank at the preset's strength
    check(act("knockdown") == "knockdown" and S.style == 400, "to SS")
    run(34)  -- SS: half of 7 = 3.5: 3 now, the half carried
    check(S.style == 397 and S.decay_carry == 0.5, "decay from the new rank")
end)

case("penalties with decay and hits", function()
    rich(630, 100.0)
    style.hit(S, mv(1, true))
    check(act("knockdown") == "knockdown" and S.style == 315 and S.ntimers == 1, "timers left alone")
    run(34)
    check(S.style == 309 and S.decay_ticks == 1, "S loses 6 from the new rank")
    check(act(nil) == nil and act("caught") == "caught" and S.style == 0 and not S.decay_armed, "caught empties")
    run(400)
    check(S.style == 0 and S.decay_ticks == 1, "nothing at 0")
    style.hit(S, mv(2))
    check(S.style == 15 and S.decay_armed and act("caught") == nil and S.style == 15, "scoring starts again while held")
end)

-- ------------------------------------------------------------------ tuning in the core

case("decay scale, carry and limits", function()
    local function scaled(scale, st)
        fresh()
        S.tune.decay_scale = scale
        S.style = st
        style.tick(S, 0.0)
    end
    scaled(0.5, 59)
    check(style.next_decay(S) == 1, "D: half of 2")
    run(30)
    check(S.style == 59, "not yet")
    run(4)
    check(S.style == 58 and S.decay_ticks == 1, "tick")
    run(20)
    check(S.style == 57 and S.decay_ticks == 2, "second tick")
    scaled(0.5, 129)  -- C: 1.5 a tick, the half carried: 1, 2, 1, 2
    check(style.next_decay(S) == 1, "C next 1")
    run(34)
    check(S.style == 128 and S.decay_carry == 0.5 and style.next_decay(S) == 2, "carry")
    run(20)
    check(S.style == 126 and S.decay_carry == 0.0, "second")
    run(40)
    check(S.style == 123 and S.decay_ticks == 4, "6 in four ticks")
    scaled(0.25, 50)
    run(94)
    check(S.style == 48 and S.decay_ticks == 4, "a point every second tick")
    scaled(0.5, 630)
    run(34)
    check(S.style == 626, "SSS: 4")
    scaled(0.0, 300)
    check(style.next_decay(S) == 0, "none")
    run(960)
    check(S.style == 300, "no decay at 0 scale")
    scaled(9.0, 59)
    run(34)
    check(S.style == 59 - 8, "above 4 counts as 4")
    scaled(-1.0, 59)
    run(120)
    check(S.style == 59, "negative: none")
    scaled(0 / 0, 59)
    run(120)
    check(S.style == 59, "NaN: none")
    scaled(0.5, 2)
    S.decay_carry = 0.75
    run(34)
    check(S.style == 1 and S.decay_carry == 0.75, "carry kept")
    run(20)
    check(S.style == 0 and S.decay_carry == 0.0 and not S.decay_armed, "carry goes at 0")
    scaled(0.5, 300)
    run(16)  -- 0.4 s: half-way through the first 0.8 s tick
    check(approx(style.shown(S), 298.5, 1e-6), "HUD's running drain")
    fresh()
    check(style.shown(S) == 0.0, "shown at rest")
end)

case("grace after a hit", function()
    fresh_mhgu()
    style.hit(S, mv("a"))
    check(S.style == 15 and S.decay_armed and S.decay_left == 0.8 and S.grace_left == 3.0, "armed, waiting 3 s")
    run(118)  -- 2.95 s
    check(S.style == 15 and S.decay_left == 0.8 and S.grace_left > 0.0, "countdown has not moved")
    run(4)    -- 3.05 s
    check(S.grace_left == 0.0 and S.decay_left < 0.8 and S.decay_ticks == 0, "wait over")
    run(40)   -- 4.05 s; first tick at 3.8 s
    check(S.style == 14 and S.decay_ticks == 1, "D: half of 2")
    run(14)   -- 4.4 s: 0.5 s tick due at 4.3 s
    check(S.decay_ticks == 2 and S.style == 13, "second tick 0.5 s after the first")
    -- a hit half-way: the countdown waits 3 s then goes on
    fresh_mhgu()
    style.hit(S, mv("a"))
    run(152)                 -- 3.8 s: right after the first tick
    S.decay_left = 0.3       -- (pin the countdown instead of chasing float drift)
    local st = S.style
    style.hit(S, mv("b"))
    check(S.style == st + 15 and S.grace_left == 3.0, "hit restarts the wait")
    run(118)
    check(S.style == st + 15 and S.decay_left == 0.3, "waiting")
    run(18)  -- 0.45 s more: the wait ended after 0.05 s, 0.3 s of countdown is long gone
    check(S.style == st + 15 - 1, "then the tick, from where it was")
    -- a repeat hit counts too
    S.grace_left = 0.0
    style.hit(S, mv("b"))
    check(S.last_repeat and S.grace_left == 3.0, "repeat hit restarts the wait")
    -- a frame across the end of the wait gives the rest to the countdown
    fresh_mhgu()
    style.hit(S, mv("a"))
    for _ = 1, 29 do style.tick(S, 0.1) end
    style.tick(S, 0.07)
    check(approx(S.grace_left, 0.03) and S.decay_left == 0.8, "0.03 s of wait left")
    style.tick(S, 0.1)
    check(S.grace_left == 0.0 and approx(S.decay_left, 0.8 - 0.07), "the rest goes to the countdown")
    -- limits
    fresh_mhgu()
    S.tune.grace_s = 100.0
    style.hit(S, mv("a"))
    check(S.grace_left == 30.0, "above 30 s counts as 30 s")
    S.tune.grace_s = -5.0
    style.hit(S, mv("b"))
    check(S.grace_left == 0.0, "negative: none")
    S.tune.grace_s = 0 / 0
    style.hit(S, mv("c"))
    check(S.grace_left == 0.0, "NaN: none")
    -- timers and linger run through the wait
    fresh_mhgu()
    style.hit(S, mv("a"))
    run(124)
    check(S.ntimers == 1 and S.linger == 0.0, "timer alive after 3 s, linger over")
    run(100)
    check(S.ntimers == 0, "timer gone after 5 s")
    -- World's numbers: no wait
    fresh()
    style.hit(S, mv("a"))
    check(S.grace_left == 0.0, "World: no wait")
end)

case("reset and cart keep the tuning, clear what it left", function()
    fresh_mhgu()
    style.hit(S, mv("a"))
    check(S.grace_left > 0.0, "grace set")
    style.cart(S)
    check(S.tune.decay_scale == 0.5 and S.tune.grace_s == 3.0, "cart keeps tuning")
    style.reset(S)
    check(S.tune.decay_scale == 0.5 and S.style == 0 and S.grace_left == 0.0 and S.decay_carry == 0.0, "reset")
end)

-- ------------------------------------------------------------------ tune.lua

case("tune: defaults are sane", function()
    local d = tune.defaults
    for key, lim in pairs(tune.limits) do
        check(type(d[key]) == "number" and d[key] >= lim[1] and d[key] <= lim[2], "default in limits: " .. key)
    end
    check(d.decay_scale == 0.5 and d.grace_s == 3.0 and d.knockdown_mode == "ranks" and d.caught_mode == "ranks", "MHGU preset")
    check(d.hit_first_light == 15 and d.hit_first_heavy == 20 and d.hit_repeat_light == 5 and d.hit_repeat_heavy == 7, "hits")
    check(d.move_timer_s == 5.0 and d.decay_first_s == 0.8 and d.decay_every_s == 0.5 and d.hud_linger_s == 3.0, "times")
    check(d.pen_knockdown_style == 315 and d.pen_caught_style == 630 and d.pen_knockdown_ranks == 1
        and d.pen_caught_ranks == 2 and d.pen_knockdown_conc == 15.0 and d.pen_caught_conc == 30.0, "penalties")
    check(d.decay_d == 2 and d.decay_sss == 8 and d.floor_c == 60 and d.floor_sss == 510, "tables")
end)

case("tune: merge clamps, ignores junk, rejects bad floors", function()
    local d = tune.defaults
    local m, problems = tune.merge(d, { decay_scale = 99, grace_s = -3, hud_linger_s = 5, bogus = 1,
        hit_first_light = "x", hit_first_heavy = 0 / 0, knockdown_mode = "points", caught_mode = "sideways",
        move_timer_s = true, pen_caught_ranks = 3.4 })
    check(m.decay_scale == 4.0 and m.grace_s == 0 and m.hud_linger_s == 5, "clamped / applied")
    check(m.hit_first_light == 15 and m.hit_first_heavy == 20, "wrong type and NaN keep the default")
    check(m.knockdown_mode == "points" and m.caught_mode == "ranks", "modes")
    check(m.move_timer_s == 5.0, "bool ignored")
    check(m.pen_caught_ranks == 3 and math.type(m.pen_caught_ranks) == "integer", "int keys are whole numbers")
    check(m.bogus == nil, "unknown key ignored")
    check(#problems >= 4, "problems reported")
    check(d.decay_scale == 0.5 and d.grace_s == 3.0, "defaults untouched")
    check(select("#", tune.merge(d, nil)) == 2 and tune.merge(d, nil).decay_scale == 0.5, "loaded nil -> defaults")
    check(tune.merge(d, "x").decay_scale == 0.5, "loaded not a table -> defaults")
    -- infinities clamp, ints
    local inf = tune.merge(d, { decay_scale = math.huge, pen_caught_conc = -math.huge, floor_c = 59.6 })
    check(inf.decay_scale == 4.0 and inf.pen_caught_conc == 0 and inf.floor_c == 60, "inf and rounding")
    -- floors
    local ok = tune.merge(d, { floor_c = 100, floor_b = 200, floor_a = 300, floor_s = 400, floor_ss = 500, floor_sss = 600 })
    check(ok.floor_c == 100 and ok.floor_sss == 600, "rising floors accepted")
    local bad, bp = tune.merge(d, { floor_c = 200, floor_b = 150 })
    check(bad.floor_c == 60 and bad.floor_b == 130 and bad.floor_a == 210 and bad.floor_sss == 510, "non-rising floors rejected")
    check(#bp >= 1, "and reported")
    local equal = tune.merge(d, { floor_b = 60 })
    check(equal.floor_c == 60 and equal.floor_b == 130, "equal floors rejected")
    local out = tune.merge(d, { floor_sss = 1 })
    check(out.floor_sss == 510, "floor below its neighbour rejected")
    -- the core uses a merged table
    S = style.new(ok)
    check(style.rank(99, ok) == 1 and style.rank(100, ok) == 2 and style.rank(599, ok) == 6 and style.rank(600, ok) == 7, "ranks follow it")
    S.style = 150
    check(style.rank(S.style, S.tune) == 2, "state rank")
end)

print("ok " .. cases)
