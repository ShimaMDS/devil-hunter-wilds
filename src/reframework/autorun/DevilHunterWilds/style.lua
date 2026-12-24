-- Devil Hunter - Wilds: the style rating and meters. Pure logic, no game calls.
-- Rules from the MH World Vergil mod (world-rules.md), ported from the MHGU plugin's style.c.
-- Time is in seconds. Internally ranks are 1-based (1 = D ... 7 = SSS, M.RANKS[rank] is the letter) and style 0 is
-- still "D" there. The common core interface (view, events) uses 0 = none, 1 = D .. 7 = SSS: style 0 is rank 0.
-- Tuning lives in s.tune (see tune.lua) and is read at use time, so a reloaded tuning applies at once.

local tune_mod = require("DevilHunterWilds.tune")
local meters = require("DevilHunterWilds.meters")

local M = {}

M.STYLE_MAX = 630
M.METER_MAX = 100.0
M.DT_MAX_FRAME = 0.1     -- a frame's dt is clamped to 0.1 s so a loading hitch does not skip timers
M.MAX_MOVE_TIMERS = 16
M.RANKS = { "D", "C", "B", "A", "S", "SS", "SSS" }
M.RANK_COUNT = 7

-- the penalty rule's state (s.react); UNKNOWN is the state after a reset
M.REACT_UNKNOWN, M.REACT_CLEAR, M.REACT_UNCHARGED, M.REACT_CHARGED = 0, 1, 2, 3
local REACT_UNKNOWN, REACT_CLEAR, REACT_UNCHARGED, REACT_CHARGED = 0, 1, 2, 3

local STYLE_MAX, METER_MAX, DT_MAX_FRAME, MAX_TIMERS = 630, 100.0, 0.1, 16
local FLOOR_KEYS = { false, "floor_c", "floor_b", "floor_a", "floor_s", "floor_ss", "floor_sss" }
local DECAY_KEYS = { "decay_d", "decay_c", "decay_b", "decay_a", "decay_s", "decay_ss", "decay_sss" }
local DEFAULT_TUNE = tune_mod.defaults

local floor = math.floor
local EVENT_POOL = 16

-- ------------------------------------------------------------------ rank helpers (pure)

-- tune is optional (the built-in defaults when omitted)
local function rank_floor(rank, tune)
    if rank <= 1 then return 0 end
    return (tune or DEFAULT_TUNE)[FLOOR_KEYS[rank]]
end

local function rank_of(style, tune)
    tune = tune or DEFAULT_TUNE
    local r = 1
    while r < 7 and style >= tune[FLOOR_KEYS[r + 1]] do r = r + 1 end
    return r
end

M.rank_floor = rank_floor
M.rank = rank_of

function M.letter(rank) return M.RANKS[rank] or "?" end

-- World's points per decay tick at this style, before decay_scale
function M.decay_amount(style, tune)
    tune = tune or DEFAULT_TUNE
    return tune[DECAY_KEYS[rank_of(style, tune)]]
end

-- 0..1 through the rank's band (SSS: towards 630)
function M.rank_progress(style, tune)
    tune = tune or DEFAULT_TUNE
    local r = rank_of(style, tune)
    local lo = rank_floor(r, tune)
    local hi = r < 7 and tune[FLOOR_KEYS[r + 1]] or STYLE_MAX
    local f = (style - lo) / (hi - lo)
    return f < 0 and 0.0 or f > 1 and 1.0 or f
end

-- the tuning as the rules use it: inside its limits whatever a slider or a stray value says
local function tune_decay(s)
    local v = s.tune.decay_scale
    return not (v > 0) and 0.0 or v > 4.0 and 4.0 or v
end
local function tune_grace(s)
    local v = s.tune.grace_s
    return not (v > 0) and 0.0 or v > 30.0 and 30.0 or v
end

-- ------------------------------------------------------------------ state

local function reset_fields(s)
    s.style = 0
    meters.reset(s)
    s.power = 0                 -- later builds; the HUD reads it
    s.decay_armed = false
    s.decay_left, s.decay_period, s.decay_carry = 0.0, 0.0, 0.0
    s.grace_left = 0.0          -- seconds the decay still waits after the last hit that counted
    s.ntimers = 0
    s.linger = 0.0              -- seconds the HUD still shows after the last change
    s.hits, s.decay_ticks, s.penalties = 0, 0, 0
    s.nev = 0                   -- queued events (the pool is in s.ev)
    s.last_heavy, s.last_key, s.last_repeat = nil, nil, false
    s.react = REACT_UNKNOWN
    s.last_pen, s.last_pen_style, s.last_pen_conc = nil, 0, 0.0
    s.rank_up, s.rank_down = nil, nil
end

-- A fresh state. tune: a table from tune.merge (a copy of the defaults when omitted).
function M.new(tune)
    local s = { tune = tune or tune_mod.copy(DEFAULT_TUNE), timers = {}, ev = {}, outv = {} }
    for i = 1, MAX_TIMERS do s.timers[i] = { key = false, left = 0.0 } end  -- slots reused: no allocation later
    for i = 1, EVENT_POOL do s.ev[i] = { type = "", from = 0, to = 0, cause = "" } end
    s.outv.power, s.outv.guard = 0, false
    reset_fields(s)
    return s
end

-- quest start / left the quest: everything to 0 but the tuning
function M.reset(s)
    local r = s.style > 0 and rank_of(s.style, s.tune) or 0
    reset_fields(s)
    if r > 0 then M.push_event(s, "rank_down", r, 0, "reset") end
end

local function clamp_style(s)
    if s.style > STYLE_MAX then s.style = STYLE_MAX end
    if s.style <= 0 then  -- at 0 the decay stops, and re-arms when style rises again
        s.style = 0
        s.decay_armed = false
        s.decay_left, s.decay_period, s.decay_carry = 0.0, 0.0, 0.0
    end
end

local function arm_if_needed(s)
    if s.style > 0 and not s.decay_armed then
        s.decay_armed = true
        s.decay_left = s.tune.decay_first_s
        s.decay_period = s.decay_left
    end
end

-- queue an event from the pool (a full queue drops the new one: the caller drains it every frame)
function M.push_event(s, type_, from, to, cause)
    local n = s.nev
    if n >= EVENT_POOL then return end
    n = n + 1
    s.nev = n
    local e = s.ev[n]
    e.type, e.from, e.to, e.cause = type_, from, to, cause
end

-- the interface rank of a style value: 0 = none when the style is 0
local function iface_rank(style, tune)
    if style <= 0 then return 0 end
    return rank_of(style, tune)
end

-- Leave the rank change in s.rank_up / s.rank_down (internal ranks) and queue the interface events. `before` is the
-- internal rank and `style_before` the style before the change. A rise over several ranks is one event per rank.
local function note_rank(s, before, style_before, cause)
    local after = rank_of(s.style, s.tune)
    if after > before then s.rank_up = after elseif after < before then s.rank_down = after end
    local a, b = iface_rank(style_before, s.tune), iface_rank(s.style, s.tune)
    if b > a then
        for r = a, b - 1 do M.push_event(s, "rank_up", r, r + 1) end
    elseif b < a then
        M.push_event(s, "rank_down", a, b, cause)
    end
end

local function add_style(s, points)
    s.style = s.style + points
    clamp_style(s)
    arm_if_needed(s)
end

-- carted: style 0, power 0, meters kept (the penalty rule's state and the move timers stay)
function M.cart(s)
    local before, sb = rank_of(s.style, s.tune), s.style
    s.style = 0
    s.power = 0
    clamp_style(s)
    s.linger = s.tune.hud_linger_s
    note_rank(s, before, sb, "cart")
end

-- ------------------------------------------------------------------ meters

function M.add_meters(s, mp, skill, conc)
    meters.add(s, mp, skill, conc)
    s.linger = s.tune.hud_linger_s
end

-- ------------------------------------------------------------------ hits and uses

local function timer_find(s, key)
    local t = s.timers
    for i = 1, s.ntimers do
        if t[i].key == key then return i end
    end
    return nil
end

-- swap-remove: the last slot's values move into slot i (the slot tables are reused, never freed)
local function timer_remove(s, i)
    local t, n = s.timers, s.ntimers
    local a, b = t[i], t[n]
    a.key, a.left = b.key, b.left
    b.key = false
    s.ntimers = n - 1
end

-- The first hit of a move starts its timer and gives the first amounts (style, MP, skill); a hit while the timer
-- runs gives the repeat style only and deletes the timer, so the next hit is a first hit again.
-- move = { key = string|number, heavy = bool, use_gain = bool }
function M.hit(s, move)
    local tune = s.tune
    local heavy = move.heavy and true or false
    local key = move.key
    local before, sb = rank_of(s.style, tune), s.style
    local i = timer_find(s, key)
    s.hits = s.hits + 1
    s.last_heavy = heavy
    s.last_key = key
    s.last_repeat = i ~= nil
    s.grace_left = tune_grace(s)  -- a hit that counts, first or repeat: the decay waits
    s.linger = tune.hud_linger_s
    if i then
        timer_remove(s, i)
        add_style(s, heavy and tune.hit_repeat_heavy or tune.hit_repeat_light)
        note_rank(s, before, sb, "hit")
        return
    end
    if s.ntimers == MAX_TIMERS then  -- full: the one with the least time left goes
        local t, k = s.timers, 1
        for j = 2, s.ntimers do
            if t[j].left < t[k].left then k = j end
        end
        timer_remove(s, k)
    end
    local slot = s.timers[s.ntimers + 1]
    slot.key = key
    slot.left = tune.move_timer_s
    s.ntimers = s.ntimers + 1
    add_style(s, heavy and tune.hit_first_heavy or tune.hit_first_light)
    local meter = heavy and tune.first_meter_heavy or tune.first_meter_light
    M.add_meters(s, meter, meter, 0.0)
    note_rank(s, before, sb, "hit")
end

-- the same move instance turned out heavy after its first hit (light was counted): add the difference once
function M.upgrade(s, move)
    local tune = s.tune
    local before, sb = rank_of(s.style, tune), s.style
    -- (0.2.4) a repeat got the repeat amount, so it gets the repeat difference (it paid more than a repeated named heavy)
    local d = s.last_repeat and tune.hit_repeat_heavy - tune.hit_repeat_light or tune.hit_first_heavy - tune.hit_first_light
    if d ~= 0 then add_style(s, d) end
    s.last_heavy = true
    s.grace_left = tune_grace(s)
    s.linger = tune.hud_linger_s
    note_rank(s, before, sb, "hit")
end

-- a further hit of the same move instance (multi-hit): hit_extra style (half, rounded down, if the instance itself was
-- a repeat, unless score.lua's per-weapon MULTI keeps a repeat's extras whole: move.extra_repeat_mult >= 1); no meters,
-- no move timer. Counts as a hit for the decay grace.
function M.extra_hit(s, move)
    local tune = s.tune
    local before, sb = rank_of(s.style, tune), s.style
    local pts = tune.hit_extra
    if s.last_repeat and not (move and move.extra_repeat_mult and move.extra_repeat_mult >= 1) then pts = pts // 2 end
    if pts > 0 then add_style(s, pts) end
    if not (move and move.no_grace) then s.grace_left = tune_grace(s) end  -- companion hits: no grace
    s.linger = tune.hud_linger_s
    note_rank(s, before, sb, "hit")
end

-- a big hit's bonus (score.lua BIG_*): hit_first_heavy x move.points_scale (rounded down; halved after a repeat)
function M.big_hit(s, move)
    local tune = s.tune
    local before, sb = rank_of(s.style, tune), s.style
    local pts = math.floor(tune.hit_first_heavy * (move and move.points_scale or 1.0))
    if s.last_repeat then pts = pts // 2 end
    if pts > 0 then add_style(s, pts) end
    s.grace_left = tune_grace(s)
    s.linger = tune.hud_linger_s
    note_rank(s, before, sb, "hit")
end

-- entering a move: use_gain moves give MP +1 and skill +1
function M.use(s, move)
    if move.use_gain then M.add_meters(s, 1.0, 1.0, 0.0) end
end

-- ------------------------------------------------------------------ penalties

-- kind: nil (not in a hit reaction), "none" (a reaction that costs nothing), "knockdown" or "caught".
-- One charge per run of reactions; a "none" reaction does not use it up; nothing is charged for the first reaction
-- seen after a reset or when not alive. Returns the penalty charged ("knockdown" / "caught") or nil.
function M.react(s, kind, alive)
    local was = s.react
    if kind == nil then  -- out of every reaction: the next one is a new event
        s.react = REACT_CLEAR
        return nil
    end
    if was == REACT_CHARGED then return nil end  -- the same fall or pin, or the throw that ends a pin
    if kind ~= "knockdown" and kind ~= "caught" then  -- a reaction that costs nothing; a knockdown may still follow
        s.react = REACT_UNCHARGED
        return nil
    end
    s.react = REACT_CHARGED
    if was == REACT_UNKNOWN or not alive then return nil end  -- seen first after a reset, or the killing blow
    local tune = s.tune
    local caught = kind == "caught"
    local style_before, conc_before = s.style, s.conc
    local rank_before = rank_of(s.style, tune)
    if (caught and tune.caught_mode or tune.knockdown_mode) == "ranks" then
        local r = rank_before - (caught and tune.pen_caught_ranks or tune.pen_knockdown_ranks)
        s.style = rank_floor(r < 1 and 1 or r, tune)  -- to the start of the rank that many below (D: to 0)
    else
        s.style = s.style - (caught and tune.pen_caught_style or tune.pen_knockdown_style)  -- World's flat points
    end
    s.conc = s.conc - (caught and tune.pen_caught_conc or tune.pen_knockdown_conc)
    clamp_style(s)  -- at 0 the decay stops, as after any drop to 0
    if s.conc < 0.0 then s.conc = 0.0 end
    s.penalties = s.penalties + 1
    s.last_pen = kind
    s.last_pen_style = style_before - s.style
    s.last_pen_conc = conc_before - s.conc
    s.linger = tune.hud_linger_s
    note_rank(s, rank_before, style_before, "hit")
    return kind
end

-- ------------------------------------------------------------------ decay (once a frame, no allocations)

-- what the next decay tick takes: the scaled amount plus the carry, whole points
function M.next_decay(s)
    return floor(M.decay_amount(s.style, s.tune) * tune_decay(s) + s.decay_carry)
end

function M.tick(s, dt)
    if not (dt >= 0) then dt = 0.0 end  -- NaN or negative
    if dt > DT_MAX_FRAME then dt = DT_MAX_FRAME end
    local tune = s.tune
    local t = s.timers
    local i = 1
    while i <= s.ntimers do
        local left = t[i].left - dt
        t[i].left = left
        if left <= 0.0 then timer_remove(s, i) else i = i + 1 end
    end
    if s.linger > 0.0 then
        s.linger = s.linger - dt
        if s.linger < 0.0 then s.linger = 0.0 end
    end
    clamp_style(s)
    arm_if_needed(s)
    if not s.decay_armed then return end
    -- grace: after a hit that counted the tick's countdown waits, then goes on from where it was
    if s.grace_left > 0.0 then
        if s.grace_left >= dt then
            s.grace_left = s.grace_left - dt
            return
        end
        dt = dt - s.grace_left
        s.grace_left = 0.0
    end
    s.decay_left = s.decay_left - dt
    if s.decay_left > 0.0 then return end
    -- by the rank before the tick, as World, times the scale: whole points now, the rest carried over
    local before, sb = rank_of(s.style, tune), s.style
    local want = tune[DECAY_KEYS[before]] * tune_decay(s) + s.decay_carry
    local take = floor(want)
    s.decay_carry = want - take
    s.style = s.style - take
    s.decay_ticks = s.decay_ticks + 1
    local every = tune.decay_every_s
    s.decay_period = every
    s.decay_left = s.decay_left + every
    if s.decay_left <= 0.0 then s.decay_left = every end
    clamp_style(s)
    note_rank(s, before, sb, "decay")
end

-- style with the running tick's drain interpolated in (for the HUD)
function M.shown(s)
    local v = s.style + 0.0
    if s.decay_armed and s.decay_period > 0.0 then
        local elapsed = 1.0 - s.decay_left / s.decay_period
        if elapsed < 0.0 then elapsed = 0.0 end
        if elapsed > 1.0 then elapsed = 1.0 end
        v = v - M.next_decay(s) * elapsed
    end
    return v < 0.0 and 0.0 or v
end

-- ------------------------------------------------------------------ common interface

-- the interface rank now (0 = none .. 7 = SSS)
function M.iface_rank(s) return iface_rank(s.style, s.tune) end

-- A table reused between calls: read-only for the caller. Rank 0 is "none" (style 0).
function M.view(s)
    local v = s.outv
    local tune = s.tune
    local r = iface_rank(s.style, tune)
    local fill = 0.0
    if r > 0 then
        local lo = rank_floor(r, tune)
        local hi = r < 7 and tune[FLOOR_KEYS[r + 1]] or STYLE_MAX
        fill = (M.shown(s) - lo) / (hi - lo)  -- shown() includes the running decay tick
        if fill < 0.0 then fill = 0.0 elseif fill > 1.0 then fill = 1.0 end
    end
    v.rank, v.fill, v.caution = r, fill, nil
    meters.into_view(v, s)
    v.power = 0
    v.visible = r > 0 or s.linger > 0.0
    v.guard = false
    return v
end

-- Move the queued events into `out` (the caller's reused table; entries are pool tables valid until the next core
-- call that queues one). Returns the count and clears the queue.
function M.take_events(s, out)
    local n = s.nev
    for i = 1, n do out[i] = s.ev[i] end
    local i = n + 1
    while out[i] ~= nil do out[i] = nil; i = i + 1 end
    s.nev = 0
    return n
end

return M
