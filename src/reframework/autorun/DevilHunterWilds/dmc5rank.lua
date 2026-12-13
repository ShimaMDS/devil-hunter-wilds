-- Devil Hunter - Wilds: the DMC5 style-rank rules (docs/dmc5-style-data.md, docs/spec-b2.md). Pure logic, no game calls.
-- Each rank has its own gauge; gains fill it, overflow carries into the next rank; the gauge drains faster at high
-- ranks; an empty gauge starts a caution countdown that drops the rank one step; a paying hit drops two ranks.
-- Ranks: 0 = none, 1 = D .. 7 = SSS (the same numbers as the interface). Time is in seconds.
-- The tuning lives in s.tune (tune.dmc5_defaults) and is read at use time, so a reloaded tuning applies at once.
-- Same functions as style.lua: new, reset, cart, hit, upgrade, tick, react, add_meters, view, take_events.

local tune_mod = require("DevilHunterWilds.tune")
local meters = require("DevilHunterWilds.meters")

local M = {}

M.DT_MAX_FRAME = 0.1     -- a frame's dt is clamped so a loading hitch does not skip timers
M.MAX_MOVE_TIMERS = 16
M.RANKS = { [0] = "-", "D", "C", "B", "A", "S", "SS", "SSS" }
M.RANK_MAX = 7

local DT_MAX_FRAME, MAX_TIMERS, EVENT_POOL = 0.1, 16, 16
local EPS = 1e-9
local DEFAULTS = tune_mod.dmc5_defaults

-- penalty state machine (same as style.lua)
local REACT_UNKNOWN, REACT_CLEAR, REACT_UNCHARGED, REACT_CHARGED = 0, 1, 2, 3

-- per-rank key names, built once (no string work later)
local GAUGE_KEYS, SPEED_KEYS, MAG_KEYS = {}, {}, {}
for r = 0, 7 do
    GAUGE_KEYS[r] = "gauge_max_" .. r
    SPEED_KEYS[r] = "drain_speed_" .. r
    MAG_KEYS[r] = "repeat_mag_" .. r
end

function M.letter(rank) return M.RANKS[rank] or "?" end

-- gauge size at a rank
local function gauge_max(s, r) return s.tune[GAUGE_KEYS[r]] end

-- points per second the gauge loses at a rank (DMC5 DecreaseSpeed is per frame at 60 fps)
function M.drain_per_s(rank, tune)
    tune = tune or DEFAULTS
    return tune[SPEED_KEYS[rank]] * 60.0 * tune.drain_scale
end

local function caution_len(s, rank)
    return rank >= 5 and s.tune.caution_high_s or s.tune.caution_s
end

-- ------------------------------------------------------------------ state

local function reset_fields(s)
    s.rank, s.gauge = 0, 0.0
    meters.reset(s)
    s.power = 0
    s.guard_left = 0.0       -- no drain and no caution while > 0
    s.grace_left = 0.0       -- no drain after a hit that scored
    s.caution_on, s.caution_t = false, 0.0
    s.ntimers = 0
    s.linger = 0.0
    s.hits, s.penalties, s.decay_drops = 0, 0, 0
    s.last_heavy, s.last_key, s.last_repeat = nil, nil, false
    s.last_points = 0.0
    s.react = REACT_UNKNOWN
    s.last_pen, s.last_pen_ranks, s.last_pen_conc = nil, 0, 0.0
    s.nev = 0
end

function M.new(tune)
    local s = { tune = tune or tune_mod.copy(DEFAULTS), timers = {}, ev = {}, outv = {} }
    for i = 1, MAX_TIMERS do s.timers[i] = { key = false, left = 0.0 } end
    for i = 1, EVENT_POOL do s.ev[i] = { type = "", from = 0, to = 0, cause = "" } end
    s.outv.power = 0
    s.total = 0.0   -- every point ever added (replays and tests compare it; never reset)
    reset_fields(s)
    return s
end

local function push_event(s, type_, from, to, cause)
    local n = s.nev
    if n >= EVENT_POOL then return end  -- the caller drains every frame; a full queue drops the new one
    n = n + 1
    s.nev = n
    local e = s.ev[n]
    e.type, e.from, e.to, e.cause = type_, from, to, cause
end

function M.reset(s)
    local r = s.rank
    reset_fields(s)
    if r > 0 then push_event(s, "rank_down", r, 0, "reset") end
end

-- carted: rank 0, gauge 0, meters kept (the move timers and the penalty state stay)
function M.cart(s)
    local r = s.rank
    s.rank, s.gauge = 0, 0.0
    s.power = 0
    s.guard_left, s.grace_left = 0.0, 0.0
    s.caution_on, s.caution_t = false, 0.0
    s.linger = s.tune.hud_linger_s
    if r > 0 then push_event(s, "rank_down", r, 0, "cart") end
end

-- ------------------------------------------------------------------ meters

function M.add_meters(s, mp, skill, conc)
    meters.add(s, mp, skill, conc)
    s.linger = s.tune.hud_linger_s
end

-- ------------------------------------------------------------------ points

-- Add points to the current gauge; overflow carries into the next rank (several rank-ups possible); SSS caps.
-- no_grace: companion hits (score.lua COMPANION) add points without holding off the drain.
local function add_points(s, points, no_grace)
    if points <= 0 then return end
    local tune = s.tune
    s.total = (s.total or 0.0) + points
    s.caution_on, s.caution_t = false, 0.0  -- any gain cancels the countdown
    if not no_grace then s.grace_left = tune.grace_after_hit_s end
    s.linger = tune.hud_linger_s
    local gauge = s.gauge + points
    local r = s.rank
    while r < 7 do
        local mx = gauge_max(s, r)
        if gauge < mx then break end
        gauge = gauge - mx
        push_event(s, "rank_up", r, r + 1)
        r = r + 1
        s.guard_left = tune.guard_s
    end
    if r >= 7 then
        local mx = gauge_max(s, 7)
        if gauge > mx then gauge = mx end
    end
    s.rank, s.gauge = r, gauge
end

local function timer_find(s, key)
    local t = s.timers
    for i = 1, s.ntimers do
        if t[i].key == key then return i end
    end
    return nil
end

local function timer_remove(s, i)  -- swap-remove; the slot tables are reused
    local t, n = s.timers, s.ntimers
    local a, b = t[i], t[n]
    a.key, a.left = b.key, b.left
    b.key = false
    s.ntimers = n - 1
end

-- move = { key =, heavy = bool, use_gain = bool, points_scale = number|nil, repeat_mult = number|nil }
-- The first hit of a move key starts its timer (move_timer_s x the rank's repeat magnitude) and scores in full with
-- the first meter gain; a hit while the timer runs scores x repeat_mult and removes the timer. move.repeat_mult (score.lua
-- REPEAT_MULT, per weapon) replaces tune.repeat_mult for this hit and the upgrade / extras / big hit that follow it.
function M.hit(s, move)
    local tune = s.tune
    local rm = move.repeat_mult or tune.repeat_mult
    s.last_rm = rm
    local heavy = move.heavy and true or false
    local key = move.key
    local scale = move.points_scale or 1.0
    local base = (heavy and tune.pts_heavy or tune.pts_light) * scale
    local i = timer_find(s, key)
    s.hits = s.hits + 1
    s.last_heavy, s.last_key, s.last_repeat = heavy, key, i ~= nil
    if i then
        timer_remove(s, i)
        s.last_points = base * rm
        add_points(s, s.last_points)
        s.grace_left = tune.grace_after_hit_s  -- a repeat hit that scores nothing still counts as a hit
        s.linger = tune.hud_linger_s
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
    slot.left = tune.move_timer_s * tune[MAG_KEYS[s.rank]]
    s.ntimers = s.ntimers + 1
    s.last_points = base
    add_points(s, base)
    s.grace_left = tune.grace_after_hit_s
    s.linger = tune.hud_linger_s
    local meter = heavy and tune.first_meter_heavy or tune.first_meter_light
    M.add_meters(s, meter, meter, 0.0)
end

-- the move instance became heavy after its first hit: add the difference (scaled) once, x repeat_mult if the move was
-- a repeat (the user, 2026-12-13: a repeated move that turned heavy by MV paid the full difference, 2.8x a repeated
-- named heavy; same cut as extra_hit and big_hit now)
function M.upgrade(s, move)
    local tune = s.tune
    local d = (tune.pts_heavy - tune.pts_light) * (move and move.points_scale or 1.0)
    if s.last_repeat then d = d * (s.last_rm or tune.repeat_mult) end
    s.last_heavy = true
    s.last_points = s.last_points + d
    add_points(s, d)
end

-- a further hit of the same move instance (multi-hit): pts_extra (scaled), x repeat_mult if the instance itself was a
-- repeat (or x move.extra_repeat_mult when score.lua's per-weapon MULTI sets it); no meters, no move timer. Counts as a
-- hit for the drain grace.
function M.extra_hit(s, move)
    local tune = s.tune
    local pts = tune.pts_extra * (move and move.points_scale or 1.0)
    if s.last_repeat then pts = pts * (move and move.extra_repeat_mult or s.last_rm or tune.repeat_mult) end
    s.last_points = s.last_points + pts
    local ng = move and move.no_grace
    add_points(s, pts, ng)
    if not ng then s.grace_left = tune.grace_after_hit_s end  -- companion hits: no grace
    s.linger = tune.hud_linger_s
end

-- a big hit's bonus (score.lua BIG_*): pts_heavy x move.points_scale, x repeat_mult if the move was a repeat
function M.big_hit(s, move)
    local tune = s.tune
    local pts = tune.pts_heavy * (move and move.points_scale or 1.0)
    if s.last_repeat then pts = pts * (s.last_rm or tune.repeat_mult) end
    s.last_points = s.last_points + pts
    add_points(s, pts)
    s.grace_left = tune.grace_after_hit_s
    s.linger = tune.hud_linger_s
end

-- a skill bonus (score.lua BONUS: perfect evade, perfect guard, offset; DMC5's evade / block / parry bonuses): flat
-- points, no move timer, no meters; holds off the drain like a hit
function M.bonus(s, pts)
    if type(pts) ~= "number" or pts <= 0 then return end
    add_points(s, pts)
    s.grace_left = s.tune.grace_after_hit_s
    s.linger = s.tune.hud_linger_s
end

-- entering a move: use_gain moves give MP +1 and skill +1
function M.use(s, move)
    if move.use_gain then M.add_meters(s, 1.0, 1.0, 0.0) end
end

-- ------------------------------------------------------------------ penalties

-- kind: nil (not in a hit reaction), "none", "knockdown", "caught" or "damage" (a damaging hit). One charge per run of
-- reactions; a non-paying reaction does not use it up; nothing is charged for the first reaction seen after a reset or
-- when not alive. Which kinds pay: penalty_mode "every_hit" (default, DMC5: also "damage") or "knockdown_caught".
-- Returns the kind charged, or nil.
function M.react(s, kind, alive)
    local was = s.react
    if kind == nil then
        s.react = REACT_CLEAR
        return nil
    end
    if was == REACT_CHARGED then return nil end
    local tune = s.tune
    local pays = kind == "knockdown" or kind == "caught" or (kind == "damage" and tune.penalty_mode == "every_hit")
    if not pays then
        s.react = REACT_UNCHARGED
        return nil
    end
    s.react = REACT_CHARGED
    if was == REACT_UNKNOWN or not alive then return nil end
    local before, conc_before = s.rank, s.conc
    -- DMC5 (recorded 2026-12-09, hit_drops.mp4): a hit takes two ranks (B -> D, A -> C, C -> none), but anything at S or
    -- above lands on B (SSS -> B, SS -> B, S -> B). pen_cap_rank = 3 (B) is that cap.
    local after = before - tune.pen_ranks
    if before >= 5 and tune.pen_cap_rank and after > tune.pen_cap_rank then after = tune.pen_cap_rank end
    if after < 0 then after = 0 end
    s.rank, s.gauge = after, 0.0
    s.guard_left = tune.guard_s
    s.caution_on, s.caution_t = false, 0.0
    local c = kind == "caught" and tune.pen_conc_caught or kind == "damage" and tune.pen_conc_damage
        or tune.pen_conc_knockdown
    s.conc = s.conc - c
    meters.normalise(s)
    s.penalties = s.penalties + 1
    s.last_pen, s.last_pen_ranks, s.last_pen_conc = kind, before - after, conc_before - s.conc
    s.linger = tune.hud_linger_s
    if after < before then push_event(s, "rank_down", before, after, "hit") end
    return kind
end

-- ------------------------------------------------------------------ the frame (no allocations)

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
    if s.grace_left > 0.0 then
        s.grace_left = s.grace_left - dt
        if s.grace_left < 0.0 then s.grace_left = 0.0 end
    end
    if s.guard_left > 0.0 then  -- frozen: no drain, no countdown
        s.guard_left = s.guard_left - dt
        if s.guard_left < 0.0 then s.guard_left = 0.0 end
        return
    end
    if s.gauge > 0.0 then
        s.caution_on, s.caution_t = false, 0.0
        if s.grace_left > 0.0 then return end
        s.gauge = s.gauge - tune[SPEED_KEYS[s.rank]] * 60.0 * tune.drain_scale * dt
        if s.gauge > 0.0 then return end
        s.gauge = 0.0
    end
    -- empty gauge: below rank 1 there is nothing to lose
    if s.rank < 1 then
        s.caution_on, s.caution_t = false, 0.0
        return
    end
    if not s.caution_on then s.caution_on, s.caution_t = true, 0.0 end
    s.caution_t = s.caution_t + dt
    if s.caution_t + EPS >= caution_len(s, s.rank) then
        local r = s.rank
        s.rank = r - 1
        s.decay_drops = s.decay_drops + 1
        s.guard_left = tune.guard_s
        s.caution_on, s.caution_t = false, 0.0  -- the countdown restarts after the guard while the gauge stays empty
        s.linger = tune.hud_linger_s
        push_event(s, "rank_down", r, r - 1, "decay")
    end
end

-- ------------------------------------------------------------------ common interface

-- A table reused between calls: read-only for the caller.
function M.view(s)
    local v = s.outv
    local r = s.rank
    local mx = gauge_max(s, r)
    local fill = s.gauge / mx
    if fill < 0.0 then fill = 0.0 elseif fill > 1.0 then fill = 1.0 end
    v.rank, v.fill = r, fill
    v.caution = s.caution_on and (s.caution_t / caution_len(s, r)) or nil
    local left = s.caution_on and (caution_len(s, r) - s.caution_t) or nil   -- seconds until the drop (the HUD's dissolve runs on it)
    v.caution_left = left and (left > 0 and left or 0.0) or nil
    meters.into_view(v, s)
    v.power = 0
    v.visible = r > 0 or s.linger > 0.0
    v.guard = s.guard_left > 0.0
    return v
end

function M.take_events(s, out)
    local n = s.nev
    for i = 1, n do out[i] = s.ev[i] end
    local i = n + 1
    while out[i] ~= nil do out[i] = nil; i = i + 1 end
    s.nev = 0
    return n
end

return M
