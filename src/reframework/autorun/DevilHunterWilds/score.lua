-- Devil Hunter - Wilds: hit -> move classification. Pure logic (no engine calls): game.lua feeds it, the core receives
-- `core.hit(s, move)` / `core.upgrade(s, move)`.
--
-- The scoring unit is an ACTION INSTANCE (docs\weapons\*: multi-hit moves would otherwise score per hit). An instance
-- starts at each action change. Its first scoring hit calls core.hit as light (or heavy, see below) under the key
-- "<weapon>:<action class>"; the MVs of its hits are summed and when the sum reaches the weapon's threshold the core
-- is asked once to upgrade it (core.upgrade). Projectile hits join their instance for 2 s, later ones score once per
-- second per attack id. Ranged weapons score one event per shot burst.
-- Multi-hits (the user, 2026-12-09: "should count, at a lesser rate than full hits"): every further scoring hit of the
-- same instance calls core.extra_hit (a fraction of a light hit, set in the core's tuning), at most EXTRA_CAP per
-- instance, so a flurry is worth more than one hit but can't farm the gauge. Ranged bursts score once, and their
-- further hits are smaller extras (RANGED_EXTRA_SCALE / _CAP below).

local M = {}

-- provisional thresholds on the summed runtime MV (runtime MV includes the game's multipliers); tune.json: heavy_mv.<key>
M.DEFAULT_HEAVY_MV = { GS = 60, SnS = 60, DB = 50, LS = 45, Hammer = 60, HH = 60, Lance = 60, GL = 60, SA = 60, CB = 60, IG = 38 }
M.RANGED = { Bow = true, HBG = true, LBG = true }
M.DEFAULT_RANGED_HEAVY = { Bow = 30, HBG = 40, LBG = 40 }
M.HEAVY_ACTIONS = {  -- moves that are heavy from their first hit, whatever their MV
    ["Wp03Action.cKabutowariSlash"] = true, ["Wp03Action.cKabutowariLand"] = true,  -- Spirit Helm Breaker
    ["Wp03Action.cRenkiReleaseSlash"] = true,                                      -- Spirit Release Slash
}
M.HEAVY_PREFIXES = { "Wp03Action.cIaiKijinSlash" }  -- Iai Spirit Slash (counter), all colours
M.SHELL_JOIN_S = 2.0
M.SHELL_WINDOW_S = 1.0
M.BURST_S = 0.25
M.EXTRA_CAP = 8  -- extra hits that score per action instance
-- Ranged (the user, 2026-12-09, after a Bow hunt: "make multi-hits count very slightly like the LS, so there's at
-- least some response to the meter"): each further arrow / pellet hit of the same shot burst is an extra at this
-- fraction of the melee extra (core pts_extra x 0.5 = 11 points), at most RANGED_EXTRA_CAP per shot.
M.RANGED_EXTRA_SCALE = 0.5
M.RANGED_EXTRA_CAP = 6
-- Big hits (the user, 2026-12-09, after a Great Sword hunt that never passed B: "that needs to be tuned"). A melee move
-- instance whose biggest SINGLE hit reaches BIG_X x the weapon's heavy threshold earns a bonus of BIG_PER x the core's
-- heavy points for every threshold multiple above the first, up to BIG_MAX multiples (through core.big_hit). GS charged
-- slashes (139..187 MV vs 60) and the True Charged Slash (254) had been capped at one heavy hit. Single hit, not the
-- instance's MV sum: with the sum, Long Sword's many-hit moves (Spirit Release Slash) qualified too and its approved
-- pace doubled in the replays; by single hit only its finishers do (red Spirit finisher, Seikret finish: 19 of ~1500).
M.BIG_X = 2.0
M.BIG_PER = 1.0
M.BIG_MAX = 3.0

local function copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

-- opts: core (module), s (its state), weapon_key (function weapon number -> key), heavy_mv / ranged_heavy (override tables)
function M.new(opts)
    local sc = {
        core = opts.core, s = opts.s, weapon_key = opts.weapon_key,
        heavy_mv = copy(M.DEFAULT_HEAVY_MV), ranged_heavy = copy(M.DEFAULT_RANGED_HEAVY),
        move = { key = "", heavy = false, use_gain = false, points_scale = nil },
        keys = {}, shell_keys = {}, shell_t = {},
        inst_id = nil, inst_name = "", inst_t = -100.0, inst_named = false, inst_scored = false, inst_up = false,
        inst_sum = 0.0, inst_key = "", inst_extra = 0, inst_big = 0.0,
        burst_attack = nil, burst_t = -100.0, burst_sum = 0.0, burst_up = false, burst_extra = 0,
        last_key = "", last_heavy = false, last_sum = 0.0, scored = 0,
    }
    for k, v in pairs(opts.heavy_mv or {}) do sc.heavy_mv[k] = v end
    for k, v in pairs(opts.ranged_heavy or {}) do sc.ranged_heavy[k] = v end
    return sc
end

function M.set_thresholds(sc, heavy_mv, ranged_heavy)
    sc.heavy_mv, sc.ranged_heavy = copy(M.DEFAULT_HEAVY_MV), copy(M.DEFAULT_RANGED_HEAVY)
    for k, v in pairs(heavy_mv or {}) do if type(v) == "number" then sc.heavy_mv[k] = v end end
    for k, v in pairs(ranged_heavy or {}) do if type(v) == "number" then sc.ranged_heavy[k] = v end end
end

function M.reset(sc)
    sc.inst_id, sc.inst_scored, sc.inst_up, sc.inst_sum = nil, false, false, 0.0
    sc.inst_t = -100.0
    sc.burst_attack = nil
    for k in pairs(sc.shell_t) do sc.shell_t[k] = nil end
end

local function key_for(sc, wkey, name)  -- cached "<weapon>:<name>" (no string work after the first time)
    local c = sc.keys[wkey]
    if not c then c = {}; sc.keys[wkey] = c end
    local k = c[name]
    if not k then k = wkey .. ":" .. name; c[name] = k end
    return k
end

local function shell_key(sc, wkey, attack)
    local c = sc.shell_keys[wkey]
    if not c then c = {}; sc.shell_keys[wkey] = c end
    local k = c[attack]
    if not k then k = wkey .. ":shell:" .. tostring(attack); c[attack] = k end
    return k
end

local function is_named_heavy(name)
    if M.HEAVY_ACTIONS[name] then return true end
    for i = 1, #M.HEAVY_PREFIXES do
        if name:find(M.HEAVY_PREFIXES[i], 1, true) == 1 then return true end
    end
    return false
end

local function fire(sc, key, heavy, mv_sum)
    local mv = sc.move
    mv.key, mv.heavy = key, heavy
    sc.core.hit(sc.s, mv)
    sc.last_key, sc.last_heavy, sc.last_sum = key, heavy, mv_sum
    sc.scored = sc.scored + 1
end

local function upgrade(sc, mv_sum)
    sc.move.heavy = true
    sc.core.upgrade(sc.s, sc.move)  -- the caller has put the instance's key in sc.move
    sc.last_heavy, sc.last_sum = true, mv_sum
end

local function start_instance(sc, id, name, t)
    sc.inst_id, sc.inst_name, sc.inst_t = id, name, t
    sc.inst_named = is_named_heavy(name)
    sc.inst_scored, sc.inst_up, sc.inst_sum = false, false, 0.0
    sc.inst_extra, sc.inst_big = 0, 0.0
end

-- the big-hit bonus owed for this hit (see M.BIG_X); pays only the part the instance hasn't been paid yet
local function big_check(sc, thr, mv)
    if not sc.core.big_hit or M.BIG_PER <= 0 or thr <= 0 then return end
    local x = mv / thr
    if x < M.BIG_X then return end
    local mult = x - 1.0
    if mult > M.BIG_MAX then mult = M.BIG_MAX end
    local owed = mult - sc.inst_big
    if owed <= 0 then return end
    sc.inst_big = mult
    sc.move.key = sc.inst_key
    local ps = sc.move.points_scale
    sc.move.points_scale = owed * M.BIG_PER
    sc.core.big_hit(sc.s, sc.move)
    sc.move.points_scale = ps
end

-- A new base action began. LS spirit moves give MP +1 / skill +1 on entering (World's use_gain).
function M.action_changed(sc, id, name, t)
    if id == sc.inst_id then return end
    start_instance(sc, id, name, t)
    if name:find("^Wp03Action%.") and (name:find("Kijin", 1, true) or name:find("Renki", 1, true)) then
        sc.core.add_meters(sc.s, 1.0, 1.0, 0.0)
    end
end

local function ranged_hit(sc, rec, wkey, t)
    local thr = sc.ranged_heavy[wkey] or 40
    local attack = rec.attack
    if sc.burst_attack == attack and t - sc.burst_t <= M.BURST_S then
        sc.burst_sum = sc.burst_sum + rec.mv
        sc.move.key = key_for(sc, wkey, tostring(attack))
        if not sc.burst_up and sc.burst_sum >= thr then
            sc.burst_up = true
            upgrade(sc, sc.burst_sum)
        end
        if sc.core.extra_hit and sc.burst_extra < M.RANGED_EXTRA_CAP then
            sc.burst_extra = sc.burst_extra + 1
            local ps = sc.move.points_scale
            sc.move.points_scale = M.RANGED_EXTRA_SCALE
            sc.core.extra_hit(sc.s, sc.move)
            sc.move.points_scale = ps
        end
        return
    end
    sc.burst_attack, sc.burst_t, sc.burst_sum, sc.burst_extra = attack, t, rec.mv, 0
    sc.burst_up = rec.mv >= thr
    fire(sc, key_for(sc, wkey, tostring(attack)), sc.burst_up, rec.mv)
end

-- rec: game.lua's hit record; t: game time in seconds
function M.hit(sc, rec, t)
    if not (rec.mv > 0) then return end  -- helper hits (MV 0) never score
    local wkey = sc.weapon_key(rec.weapon)
    if M.RANGED[wkey] then return ranged_hit(sc, rec, wkey, t) end
    if rec.shell then
        if t - sc.inst_t > M.SHELL_JOIN_S then  -- a late projectile: its own key, once per window
            local last = sc.shell_t[rec.attack]
            if last and t - last < M.SHELL_WINDOW_S then return end
            sc.shell_t[rec.attack] = t
            fire(sc, shell_key(sc, wkey, rec.attack), rec.mv >= (sc.heavy_mv[wkey] or 60), rec.mv)
            return
        end
        if sc.inst_id == nil then return end
    elseif rec.action ~= sc.inst_id then  -- the hit came before the frame poll saw the action change
        start_instance(sc, rec.action, rec.action_name, t)
    end
    local thr = sc.heavy_mv[wkey] or 60
    sc.inst_sum = sc.inst_sum + rec.mv
    if not sc.inst_scored then
        sc.inst_scored = true
        sc.inst_up = sc.inst_named or sc.inst_sum >= thr
        sc.inst_key = key_for(sc, wkey, sc.inst_name)
        fire(sc, sc.inst_key, sc.inst_up, sc.inst_sum)
        big_check(sc, thr, rec.mv)
    else
        sc.last_sum = sc.inst_sum
        sc.move.key = sc.inst_key
        if not sc.inst_up and sc.inst_sum >= thr then
            sc.inst_up = true
            upgrade(sc, sc.inst_sum)
        end
        if sc.core.extra_hit and sc.inst_extra < M.EXTRA_CAP then
            sc.inst_extra = sc.inst_extra + 1
            sc.core.extra_hit(sc.s, sc.move)
        end
        big_check(sc, thr, rec.mv)
    end
end

return M
