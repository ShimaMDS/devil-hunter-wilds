-- Tests of the game glue (builder B): game.lua, score.lua, turbo.lua, announcer.lua, settings.lua and the main script
-- DevilHunterWilds.lua, against a faked engine (sdk / re / imgui / d2d / json / audio) and the real cores.
-- Run from .claude\dhw:  lua54 tests\glue_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what)
    if not cond then error("FAIL: " .. what, 2) end
end
local function eq(a, b, what)
    if a ~= b then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function case(name, fn)
    cases = cases + 1
    fn()
    print("  ok    " .. name)
end

local game = require("DevilHunterWilds.game")
local score = require("DevilHunterWilds.score")
local turbo = require("DevilHunterWilds.turbo")
local announcer = require("DevilHunterWilds.announcer")
local settings = require("DevilHunterWilds.settings")

-- ================================================================== game.lua pure helpers

case("game.classify: reaction kinds from action class names", function()
    eq(game.classify("PlayerCommonAction.cDamageSmashFront"), "knockdown", "smash")
    eq(game.classify("PlayerCommonAction.cLandSmashBack"), "knockdown", "land smash")
    eq(game.classify("PlayerCommonAction.cDamageBlowFront"), "knockdown", "blow")
    eq(game.classify("PlayerCommonAction.cDamageFlyUp"), "knockdown", "fly")
    eq(game.classify("PlayerCommonAction.cDamageCatchBoss"), "caught", "catch")
    eq(game.classify("PlayerCommonAction.cDamageEarSmall"), "none", "roar")
    eq(game.classify("PlayerCommonAction.cDamageSlipBack"), "none", "trip")
    eq(game.classify("PlayerCommonAction.cDieFront"), "cart", "die")
    eq(game.classify("Wp03Action.cSlash1"), false, "weapon move")
    eq(game.classify("PlayerCommonAction.cPorterRide"), false, "seikret")
    eq(game.classify(nil), false, "nil")
    -- weapon drawn: the reactions are the weapon's own classes (names from probe.log, 2026-12-09)
    eq(game.classify("Wp03Action.cDamageSmashLeft"), "knockdown", "drawn: smash")
    eq(game.classify("Wp03Action.cDamageSmashSmallFront"), "knockdown", "drawn: small smash")
    eq(game.classify("Wp03Action.cSmashSmallLandBack"), "knockdown", "drawn: small smash landing")
    eq(game.classify("Wp03Action.cLandSmashFront"), "knockdown", "drawn: land smash")
    eq(game.classify("Wp11Action.cDamageCatchBoss"), "caught", "drawn: caught (any weapon)")
    eq(game.classify("Wp03Action.cDamageEarStartS"), "none", "drawn: roar")
    eq(game.classify("PlayerCommonAction.cBattleRideDamageLow"), "none", "seikret hit")
    eq(game.classify("Wp03Action.cDownFaceUpToMove"), false, "getting up is not a new reaction")
    eq(game.classify("Wp03Action.cWeakHitSlash"), false, "a move named Hit is not a reaction")
end)

case("game.key_of_name: weapon enum names -> keys", function()
    -- Wilds' real internal names (seen in game): LONG_SWORD = Great Sword, TACHI = Long Sword, WHISTLE = Hunting Horn,
    -- TWIN_SWORD = Dual Blades, CHARGE_AXE = Charge Blade; the English names still map for safety.
    local want = { LONG_SWORD = "GS", TACHI = "LS", WHISTLE = "HH", TWIN_SWORD = "DB", CHARGE_AXE = "CB",
        GREAT_SWORD = "GS", SHORT_SWORD = "SnS", DUAL_BLADES = "DB", HAMMER = "Hammer",
        HUNTING_HORN = "HH", LANCE = "Lance", GUN_LANCE = "GL", SLASH_AXE = "SA", CHARGE_BLADE = "CB",
        ROD = "IG", INSECT_GLAIVE = "IG", BOW = "Bow", HEAVY_BOWGUN = "HBG", LIGHT_BOWGUN = "LBG", GUNLANCE = "GL" }
    for n, k in pairs(want) do eq(game.key_of_name(n), k, n) end
    eq(game.key_of_name("INVALID"), nil, "unknown")
    eq(game.weapon_key(3), "LS", "default order")
end)

-- ================================================================== score.lua

local function fake_core()
    local c = { calls = {}, meters = 0 }
    c.hit = function(s, m) c.calls[#c.calls + 1] = { "hit", m.key, m.heavy } end
    c.upgrade = function(s, m) c.calls[#c.calls + 1] = { "upgrade", m.key } end
    c.add_meters = function(s, mp, sk) c.meters = c.meters + 1 end
    return c
end
local function rec(t)
    local r = { weapon = 3, action = 1, action_name = "Wp03Action.cSlash1", attack = 5, resource = 1, mv = 20.0, parry = 0.0,
        shell = false, damage = 10.0, large = true, t = 0.0 }
    for k, v in pairs(t or {}) do r[k] = v end
    return r
end
local function new_sc(c) return score.new({ core = c, s = {}, weapon_key = game.weapon_key }) end

case("score: one scoring event per action instance, upgrade once when summed MV reaches the threshold", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc, rec({ mv = 20 }), 0.1)
    eq(#c.calls, 1, "first hit scores")
    eq(c.calls[1][1], "hit", "is a hit"); eq(c.calls[1][2], "LS:Wp03Action.cSlash1", "key"); eq(c.calls[1][3], false, "light")
    score.hit(sc, rec({ mv = 20 }), 0.2)
    eq(#c.calls, 1, "40 < 45: no upgrade yet")
    score.hit(sc, rec({ mv = 8 }), 0.3)
    eq(#c.calls, 2, "48 >= 45: upgrade"); eq(c.calls[2][1], "upgrade", "upgrade call"); eq(c.calls[2][2], "LS:Wp03Action.cSlash1", "same key")
    score.hit(sc, rec({ mv = 50 }), 0.4)
    eq(#c.calls, 2, "only once")
end)

case("score: multi-hits call core.extra_hit for every further hit, capped per instance; ranged bursts at half, capped", function()
    local c = fake_core()
    c.extras = 0
    c.extra_hit = function(s, m) c.extras = c.extras + 1; c.extra_key = m.key; c.extra_scale = m.points_scale end
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc, rec({ mv = 5 }), 0.1)
    eq(c.extras, 0, "the first hit is the full hit")
    for i = 1, 12 do score.hit(sc, rec({ mv = 5 }), 0.1 + i * 0.05) end
    eq(c.extras, score.EXTRA_CAP, "capped at EXTRA_CAP")
    eq(c.extra_key, "LS:Wp03Action.cSlash1", "the instance's key")
    eq(#c.calls, 2, "still one hit + one upgrade (65 MV >= 45)")
    score.action_changed(sc, 2, "Wp03Action.cSlash2", 1.0)
    score.hit(sc, rec({ action = 2, action_name = "Wp03Action.cSlash2", mv = 5 }), 1.1)
    score.hit(sc, rec({ action = 2, action_name = "Wp03Action.cSlash2", mv = 5 }), 1.2)
    eq(c.extras, score.EXTRA_CAP + 1, "a new instance has its own cap")
    eq(c.extra_scale, nil, "melee extras at full scale")
    local before = #c.calls
    local B = { weapon = 11, attack = 7, mv = 5, shell = true, shell_name = "Wp11Shell_Normal" }
    local cap = score.MULTI.Bow.cap
    score.hit(sc, rec(B), 2.0)   -- a ranged shot: one burst, arrows join it
    score.hit(sc, rec(B), 2.05)
    eq(#c.calls, before + 1, "the shot scores once")
    eq(c.extras, score.EXTRA_CAP + 2, "a further arrow is an extra")
    eq(c.extra_scale, score.RANGED_EXTRA_SCALE * score.POINTS_SCALE.Bow, "at the ranged scale x the Bow's points scale")
    eq(c.extra_key, "Bow:Wp11Shell_Normal", "under the arrow type's key")
    for i = 1, 20 do score.hit(sc, rec(B), 2.05 + i * 0.005) end
    eq(c.extras, score.EXTRA_CAP + 1 + cap, "capped per shot (the Bow's MULTI cap)")
    score.hit(sc, rec(B), 3.0)     -- a new shot: new burst, own cap
    score.hit(sc, rec(B), 3.05)
    eq(c.extras, score.EXTRA_CAP + 2 + cap, "a new shot has its own cap")
    local plain = fake_core()   -- a core without extra_hit is fine
    local sc2 = new_sc(plain)
    score.action_changed(sc2, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc2, rec({ mv = 5 }), 0.1); score.hit(sc2, rec({ mv = 5 }), 0.2)
    eq(#plain.calls, 1, "no extra calls without extra_hit")
end)

case("score: per-weapon MULTI sets the extra cap and marks extras to keep their points on a repeat; LS / GS unchanged", function()
    local c = fake_core()
    c.extras, c.reps = 0, {}
    c.extra_hit = function(s, m) c.extras = c.extras + 1; c.reps[#c.reps + 1] = m.extra_repeat_mult or false end
    local sc = new_sc(c)
    local DB = { weapon = 2, action = 1, action_name = "Wp02Action.cRanbu1" }
    score.action_changed(sc, 1, "Wp02Action.cRanbu1", 0.0)
    for i = 0, 15 do score.hit(sc, rec({ weapon = 2, action = 1, action_name = DB.action_name, mv = 10 }), 0.1 + i * 0.05) end
    eq(c.extras, score.MULTI.DB.cap, "DB capped at its own cap")
    eq(c.reps[1], score.MULTI.DB.rep, "DB extras carry the weapon's repeat rule")
    eq(c.calls[1][2], "DB:Wp02Action.cRanbu1", "DB key")
    local LS = new_sc(c)
    c.extras, c.reps = 0, {}
    score.action_changed(LS, 1, "Wp03Action.cSlash1", 0.0)
    for i = 0, 15 do score.hit(LS, rec({ mv = 5 }), 0.1 + i * 0.05) end
    eq(c.extras, score.EXTRA_CAP, "LS keeps EXTRA_CAP"); eq(c.reps[1], false, "LS: the core's repeat rule")
    c.extras, c.reps = 0, {}
    for i = 0, 15 do score.hit(LS, rec({ weapon = 13, attack = 3, mv = 5 }), 5.0 + i * 0.01) end
    eq(c.extras, score.MULTI.LBG.cap, "LBG: own cap per shot"); eq(c.reps[1], score.MULTI.LBG.rep, "LBG repeat rule")
    eq(score.MULTI.LS, nil, "LS not listed"); eq(score.MULTI.GS, nil, "GS not listed")
end)

case("score: HH performances are heavy from their first hit; basic swings and cMove are not", function()
    local c = fake_core()
    local sc = new_sc(c)
    local function first(id, name, mv)
        score.action_changed(sc, id, name, id * 1.0)
        score.hit(sc, rec({ weapon = 5, action = id, action_name = name, mv = mv }), id * 1.0 + 0.1)
        return c.calls[#c.calls][3]
    end
    eq(first(1, "Wp05Action.cMStart1", 10), true, "performance start")
    eq(first(2, "Wp05Action.cMMove", 10), true, "melody")
    eq(first(3, "Wp05Action.cNewAddMStartAttack00_01", 10), true, "Encore")
    eq(first(4, "Wp05Action.cFastPlaying", 10), true, "quick performance")
    eq(first(5, "Wp05Action.cFrontAttack", 32), false, "Forward Smash: light")
    eq(first(6, "Wp05Action.cMove", 10), false, "cMove is not a performance")
end)

case("score: Gunlance Wyvern's Fire, Wyrmstake, Burst Fire are heavy from their first hit; pokes and shells are not", function()
    local c = fake_core()
    local sc = new_sc(c)
    local function first(id, name, mv)
        score.action_changed(sc, id, name, id * 1.0)
        score.hit(sc, rec({ weapon = 7, action = id, action_name = name, mv = mv }), id * 1.0 + 0.1)
        return c.calls[#c.calls][3]
    end
    eq(first(1, "Wp07Action.cRyuugekiShoot", 67), true, "Wyvern's Fire")
    eq(first(2, "Wp07Action.cAimDrillMove", 9), true, "Wyrmstake tick")
    eq(first(3, "Wp07Action.cBulletFireReload", 8), true, "Full Blast")
    eq(first(4, "Wp07Action.cStab1", 32), false, "Lateral Thrust: light")
    eq(first(5, "Wp07Action.cShoot", 25), false, "normal shell: light")
end)

case("score: named light moves (SA sword Rising Slash) stay light whatever their MV and are never upgraded", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp08Action.cSwordUSlashRight", 0.0)
    score.hit(sc, rec({ weapon = 8, action = 1, action_name = "Wp08Action.cSwordUSlashRight", mv = 70 }), 0.1)
    score.hit(sc, rec({ weapon = 8, action = 1, action_name = "Wp08Action.cSwordUSlashRight", mv = 14, shell = true }), 0.3)
    eq(c.calls[1][3], false, "70 MV but light"); eq(#c.calls, 1, "no upgrade at 84")
    score.action_changed(sc, 2, "Wp08Action.cSwordVSlashNoMove", 1.0)
    score.hit(sc, rec({ weapon = 8, action = 2, action_name = "Wp08Action.cSwordVSlashNoMove", mv = 70 }), 1.1)
    eq(c.calls[2][3], true, "other sword moves keep the MV rule")
end)

case("score: CB sword Round Slash is a named light; CB axe moves keep the MV rule", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp09Action.cSwordRoundSlash", 0.0)
    score.hit(sc, rec({ weapon = 9, action = 1, action_name = "Wp09Action.cSwordRoundSlash", mv = 98 }), 0.1)
    eq(c.calls[1][3], false, "98 MV boosted Round Slash: light"); eq(#c.calls, 1, "no upgrade")
    score.action_changed(sc, 2, "Wp09Action.cAxeDischargeSlash", 1.0)
    score.hit(sc, rec({ weapon = 9, action = 2, action_name = "Wp09Action.cAxeDischargeSlash", mv = 166 }), 1.1)
    eq(c.calls[2][3], true, "AED: heavy")
end)

case("score: CB charge level (own / previous action) and red phial gauge scale the instance", function()
    local c = fake_core()
    c.ps = {}
    local hit0 = c.hit
    c.hit = function(s, m) c.ps[#c.ps + 1] = m.points_scale or 1.0; hit0(s, m) end
    local sc = new_sc(c)
    local function at(id, name, t, mv, gauge, attack)
        score.action_changed(sc, id, name, t)
        score.hit(sc, rec({ weapon = 9, action = id, action_name = name, mv = mv, gauge = gauge, attack = attack or 1 }), t + 0.1)
    end
    at(1, "Wp09Action.cSwordDoubleSlash", 0.0, 33, 1)           -- full Charged Double Slash, yellow gauge
    at(2, "Wp09Action.cSwordDoubleSlashFail", 1.0, 30, 0)       -- early release
    score.action_changed(sc, 3, "Wp09Action.cSwordEnergyCharge", 2.0)
    score.action_changed(sc, 4, "Wp09Action.cSwordEnergySlashCharge", 2.8)
    at(5, "Wp09Action.cSwordSlash2", 2.9, 36, 2)                -- full boost charge, red gauge
    score.action_changed(sc, 6, "Wp09Action.cSwordEnergyCharge", 4.0)
    at(7, "Wp09Action.cSwordSlash2", 4.8, 36, 1)                -- early boost release
    at(8, "Wp09Action.cSwordSlash1", 6.0, 20, 3)                -- plain slash, overcharged
    at(9, "Wp09Action.cAxeDischargeSlash", 7.0, 150, 3)         -- axe: the gauge doesn't count
    at(10, "Wp09Action.cSwordSlash1", 8.0, 20, -1)              -- no gauge read
    local want = { 1.25, 0.75, 1.25 * 1.15, 0.75, 1.15, 1.0, 1.0 }
    for i = 1, #want do eq(string.format("%.4f", c.ps[i]), string.format("%.4f", want[i]), "scale " .. i) end
end)

case("score: damaging kinsect hits (IG, MV 0 shells) are small no-grace extras, one per gap; others nothing", function()
    local c = fake_core()
    c.ex = {}
    c.extra_hit = function(s, m) c.ex[#c.ex + 1] = { key = m.key, scale = m.points_scale, ng = m.no_grace } end
    local sc = new_sc(c)
    local k = { weapon = 10, action = 1, action_name = "Wp10Action.cMove", attack = 5, shell = true, mv = 0, damage = 5 }
    score.hit(sc, rec(k), 1.0)
    eq(#c.ex, 1, "a damaging kinsect hit is an extra"); eq(#c.calls, 0, "not a move")
    eq(c.ex[1].key, "IG:companion", "companion key"); eq(c.ex[1].scale, score.COMPANION.IG.scale, "small")
    eq(c.ex[1].ng, true, "no drain grace")
    score.hit(sc, rec(k), 1.2)
    eq(#c.ex, 1, "inside the gap: nothing")
    score.hit(sc, rec(k), 1.0 + score.COMPANION.IG.gap)
    eq(#c.ex, 2, "after the gap: again")
    k.damage = 0
    score.hit(sc, rec(k), 5.0)
    eq(#c.ex, 2, "marking / extract hit (0 damage): nothing")
    score.hit(sc, rec({ weapon = 7, shell = true, mv = 0, damage = 5 }), 9.0)
    eq(#c.ex, 2, "another weapon's MV 0 shell: nothing")
    eq(sc.move.no_grace, nil, "flag cleared")
end)

case("score: bowgun shots are keyed by ammo + attack (same attack id, different ammo = different moves); Bow by attack", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.hit(sc, rec({ weapon = 12, attack = 0, shell = true, shell_name = "WpGunShell_Normal", mv = 20 }), 1.0)
    score.hit(sc, rec({ weapon = 12, attack = 0, shell = true, shell_name = "WpGunShell_ShotGun", mv = 20 }), 1.05)
    eq(#c.calls, 2, "other ammo within the burst time: a new shot, not a pellet of the first")
    eq(c.calls[1][2], "HBG:WpGunShell_Normal:0", "Normal key"); eq(c.calls[2][2], "HBG:WpGunShell_ShotGun:0", "Spread key")
    score.hit(sc, rec({ weapon = 11, attack = 2, shell = true, shell_name = "Wp11Shell_Normal", mv = 60 }), 2.0)
    eq(c.calls[3][2], "Bow:Wp11Shell_Normal", "Bow: the arrow type alone (charge level = attack id is not a move)")
    eq(c.calls[3][3], false, "a charged shot stays light whatever its MV")
    score.hit(sc, rec({ weapon = 11, attack = 0, shell = true, shell_name = "Wp11Shell_GoshaRapid", mv = 20 }), 3.0)
    eq(c.calls[4][3], true, "Power Volley is a heavy shot type")
    score.hit(sc, rec({ weapon = 11, attack = 0, shell = true, shell_name = "Wp11Shell_MultiLockonDerivation", mv = 5 }), 4.0)
    eq(c.calls[5][3], true, "Hail Storm family: heavy")
end)

case("score: Bow charge level (attack id) scales a charged shot; levels are one move (repeat rule applies)", function()
    local c = fake_core()
    c.hit = function(s, m) c.calls[#c.calls + 1] = { "hit", m.key, m.heavy, m.points_scale } end
    local sc = new_sc(c)
    local bow, ls = score.POINTS_SCALE.Bow, score.SHOT_TYPES.Bow.level_scale
    local function shot(id, name, t)
        score.hit(sc, rec({ weapon = 11, attack = id, shell = true, shell_name = name, mv = 12 }), t)
        return c.calls[#c.calls]
    end
    local a = shot(0, "Wp11Shell_Normal", 1.0)
    local b = shot(2, "Wp11Shell_Normal", 2.0)
    eq(a[2], b[2], "Lv1 and Lv3 share the move key")
    eq(a[4], bow * ls[0], "Lv1 scale"); eq(b[4], bow * ls[2], "Lv3 scale")
    check(b[4] > a[4], "Lv3 pays more than Lv1")
    local v = shot(2, "Wp11Shell_GoshaRapid", 3.0)
    eq(v[4], bow * ls[2], "Power Volley Lv3 scaled too")
    local h = shot(2, "Wp11Shell_MultiLockon", 4.0)
    eq(h[4], bow, "Hail Storm: no level scale (its id is not a charge level)")
end)

case("score: late shell ticks inside the window are extras for MULTI weapons (GL), silent for LS", function()
    local function run(weapon, name)
        local c = fake_core()
        c.extras = 0
        c.extra_hit = function(s, m) c.extras = c.extras + 1; c.key = m.key end
        local sc = new_sc(c)
        score.action_changed(sc, 1, name, 0.0)
        for i = 0, 20 do   -- ticks every 0.15 s from 2.1 s on: past SHELL_JOIN_S, all shell hits of one attack
            score.hit(sc, rec({ weapon = weapon, action = 1, action_name = name, attack = 22, shell = true, mv = 9 }),
                2.1 + i * 0.15)
        end
        return c
    end
    local gl = run(7, "Wp07Action.cAimDrillMove")
    eq(#gl.calls, 3, "GL: one shell event per second (2.1, 3.15, 4.2)")
    eq(gl.extras, 18, "GL: every other tick is an extra")
    eq(gl.key, "GL:shell:22", "under the shell's key")
    local ls = run(3, "Wp03Action.cRenkiReleaseSlash")
    eq(#ls.calls, 3, "LS: one shell event per second")
    eq(ls.extras, 0, "LS: the rest stay silent (approved)")
end)

case("score: POINTS_SCALE buffs every call of a listed weapon (SnS), extras multiply it; others stay nil", function()
    local c = fake_core()
    local seen = {}
    c.hit = function(s, m) seen[#seen + 1] = { "hit", m.points_scale } end
    c.upgrade = function(s, m) seen[#seen + 1] = { "upgrade", m.points_scale } end
    c.extra_hit = function(s, m) seen[#seen + 1] = { "extra", m.points_scale } end
    local sc = new_sc(c)
    local sns = score.POINTS_SCALE.SnS
    score.action_changed(sc, 1, "Wp01Action.cSlash1", 0.0)
    score.hit(sc, rec({ weapon = 1, action = 1, action_name = "Wp01Action.cSlash1", mv = 30 }), 0.1)
    score.hit(sc, rec({ weapon = 1, action = 1, action_name = "Wp01Action.cSlash1", mv = 35 }), 0.2)
    eq(seen[1][1], "hit", "hit"); eq(seen[1][2], sns, "SnS hit scaled")
    eq(seen[2][1], "upgrade", "upgrade at 65 >= 60"); eq(seen[2][2], sns, "upgrade scaled")
    eq(seen[3][1], "extra", "extra"); eq(seen[3][2], sns, "extra scaled")
    seen = {}
    score.action_changed(sc, 2, "Wp03Action.cSlash1", 1.0)
    score.hit(sc, rec({ action = 2, mv = 5 }), 1.1); score.hit(sc, rec({ action = 2, mv = 5 }), 1.2)
    eq(seen[1][2], nil, "LS hit unscaled"); eq(seen[2][2], nil, "LS extra unscaled")
    eq(score.POINTS_SCALE.LS, nil, "LS not listed"); eq(score.POINTS_SCALE.GS, nil, "GS")
end)

case("score: big single hits (>= 2x the heavy threshold) earn a bonus per threshold multiple, paid once, capped; MV sums don't", function()
    local c = fake_core()
    c.big = {}
    c.big_hit = function(s, m) c.big[#c.big + 1] = { key = m.key, scale = m.points_scale } end
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp00Action.cStrongVerticalSlash", 0.0)   -- GS (weapon 0), threshold 60
    score.hit(sc, rec({ weapon = 0, action_name = "Wp00Action.cStrongVerticalSlash", mv = 150 }), 0.1)
    eq(#c.big, 1, "150 MV = 2.5x: a bonus"); eq(c.big[1].scale, 1.5, "1.5 multiples above the first")
    eq(c.big[1].key, "GS:Wp00Action.cStrongVerticalSlash", "under the move's key")
    eq(c.calls[1][3], true, "and the hit itself is heavy")
    score.hit(sc, rec({ weapon = 0, action_name = "Wp00Action.cStrongVerticalSlash", mv = 120 }), 0.2)
    eq(#c.big, 1, "a smaller second hit owes nothing more")
    score.hit(sc, rec({ weapon = 0, action_name = "Wp00Action.cStrongVerticalSlash", mv = 300 }), 0.3)
    eq(#c.big, 2, "a bigger one pays the difference"); check(math.abs(c.big[2].scale - 1.5) < 1e-9, "up to the 3x cap (3 - 1.5)")
    score.action_changed(sc, 2, "Wp00Action.cSpiritVerticalSlash2", 1.0)
    score.hit(sc, rec({ weapon = 0, action = 2, action_name = "Wp00Action.cSpiritVerticalSlash2", mv = 110 }), 1.1)
    eq(#c.big, 2, "1.83x: below 2x, no bonus")
    score.action_changed(sc, 3, "Wp03Action.cRenkiReleaseSlash", 2.0)   -- LS, threshold 45: many small hits
    for i = 1, 10 do score.hit(sc, rec({ action = 3, action_name = "Wp03Action.cRenkiReleaseSlash", mv = 30 }), 2.0 + i * 0.05) end
    eq(#c.big, 2, "300 MV summed over 10 hits is not a big hit")
    local plain = fake_core()   -- a core without big_hit is fine
    local sc2 = new_sc(plain)
    score.action_changed(sc2, 1, "Wp00Action.cX", 0.0)
    score.hit(sc2, rec({ weapon = 0, action_name = "Wp00Action.cX", mv = 250 }), 0.1)
    eq(#plain.calls, 1, "no big call without big_hit")
end)

case("score: a new action starts a new instance; same key again is the core's repeat", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0); score.hit(sc, rec({ mv = 10 }), 0.1)
    score.action_changed(sc, 2, "Wp03Action.cSlash2", 0.5); score.hit(sc, rec({ action = 2, action_name = "Wp03Action.cSlash2", mv = 10 }), 0.6)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 1.0); score.hit(sc, rec({ mv = 10 }), 1.1)
    eq(#c.calls, 3, "three instances, three hit calls")
    eq(c.calls[3][2], c.calls[1][2], "same key as the first")
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 1.2)
    eq(#c.calls, 3, "same id again is not a change")
end)

case("score: a hit before the poll saw the action change starts the instance itself", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc, rec({ action = 2, action_name = "Wp03Action.cUSlash", mv = 10 }), 0.1)
    eq(c.calls[1][2], "LS:Wp03Action.cUSlash", "key of the hit's own action")
    score.action_changed(sc, 2, "Wp03Action.cUSlash", 0.11)  -- the poll catches up: no second instance
    score.hit(sc, rec({ action = 2, action_name = "Wp03Action.cUSlash", mv = 10 }), 0.2)
    eq(#c.calls, 1, "one scoring event")
end)

case("score: MV 0 never scores; a big first hit is heavy at once; named heavy actions are heavy", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc, rec({ mv = 0 }), 0.1)
    eq(#c.calls, 0, "helper hit")
    score.hit(sc, rec({ mv = 55 }), 0.2)
    eq(c.calls[1][3], true, "55 >= 45 heavy from the first hit"); eq(#c.calls, 1, "no extra upgrade")
    score.action_changed(sc, 9, "Wp03Action.cKabutowariSlash", 1.0)
    score.hit(sc, rec({ action = 9, action_name = "Wp03Action.cKabutowariSlash", mv = 15 }), 1.1)
    eq(c.calls[2][3], true, "Helm Breaker heavy at 15 MV")
    score.action_changed(sc, 10, "Wp03Action.cIaiKijinSlashYellow", 2.0)
    score.hit(sc, rec({ action = 10, action_name = "Wp03Action.cIaiKijinSlashYellow", mv = 17 }), 2.1)
    eq(c.calls[3][3], true, "Iai Spirit Slash heavy (prefix)")
    score.action_changed(sc, 11, "Wp03Action.cRenkiReleaseSlash", 3.0)
    score.hit(sc, rec({ action = 11, action_name = "Wp03Action.cRenkiReleaseSlash", mv = 5 }), 3.1)
    eq(c.calls[4][3], true, "Release Slash heavy")
end)

case("score: per-weapon thresholds and overrides", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp00Action.cX", 0.0)
    score.hit(sc, rec({ weapon = 0, action = 1, action_name = "Wp00Action.cX", mv = 59 }), 0.1)
    eq(c.calls[1][3], false, "GS 59 < 60")
    score.hit(sc, rec({ weapon = 0, action = 1, action_name = "Wp00Action.cX", mv = 2 }), 0.2)
    eq(c.calls[2][1], "upgrade", "GS 61 upgrades")
    score.set_thresholds(sc, { GS = 100 }, nil)
    score.action_changed(sc, 2, "Wp00Action.cY", 1.0)
    score.hit(sc, rec({ weapon = 0, action = 2, action_name = "Wp00Action.cY", mv = 80 }), 1.1)
    eq(c.calls[3][3], false, "GS threshold 100 from tune.json")
end)

case("score: tune.json thresholds are clamped to >= 1 and NaN is ignored (0.2.1)", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.set_thresholds(sc, { GS = 0, LS = -50, SnS = 0 / 0 }, { Bow = 0, LBG = -3 })
    eq(sc.heavy_mv.GS, 1.0, "0 -> 1"); eq(sc.heavy_mv.LS, 1.0, "negative -> 1")
    eq(sc.heavy_mv.SnS, score.DEFAULT_HEAVY_MV.SnS, "NaN: the default stays")
    eq(sc.ranged_heavy.Bow, 1.0, "ranged 0 -> 1"); eq(sc.ranged_heavy.LBG, 1.0, "ranged negative -> 1")
    score.set_thresholds(sc, { GS = 100 }, nil)
    eq(sc.heavy_mv.GS, 100, "a sensible value passes unchanged")
end)

case("score: projectile hits join the instance for 2 s, later ones score once per second per attack", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc, rec({ mv = 10 }), 0.1)
    score.hit(sc, rec({ mv = 40, shell = true, attack = 77 }), 1.5)  -- joins: sum 50 >= 45
    eq(#c.calls, 2, "joined the instance"); eq(c.calls[2][1], "upgrade", "and upgraded it")
    score.hit(sc, rec({ mv = 10, shell = true, attack = 77 }), 3.0)  -- late: own key
    eq(c.calls[3][2], "LS:shell:77", "late shell key")
    score.hit(sc, rec({ mv = 10, shell = true, attack = 77 }), 3.5)
    eq(#c.calls, 3, "same attack inside 1 s ignored")
    score.hit(sc, rec({ mv = 10, shell = true, attack = 77 }), 4.2)
    eq(#c.calls, 4, "next window scores")
    score.hit(sc, rec({ mv = 10, shell = true, attack = 78 }), 4.2)
    eq(#c.calls, 5, "another attack id has its own window")
end)

case("score: ranged weapons score one event per shot burst", function()
    local c = fake_core()
    local sc = new_sc(c)
    local function shot(w, mv, t, att) score.hit(sc, rec({ weapon = w, action = 4, action_name = "Wp12Action.cShoot", mv = mv, shell = true, attack = att or 9 }), t) end
    shot(12, 10, 0.00); shot(12, 10, 0.10); shot(12, 10, 0.20)
    eq(#c.calls, 1, "pellets of one shot are one event")
    eq(c.calls[1][2], "HBG:9", "key weapon:attack"); eq(c.calls[1][3], false, "first pellet light")
    shot(12, 15, 0.24)
    eq(c.calls[2][1], "upgrade", "burst sum 45 >= 40")
    shot(12, 10, 0.5)
    eq(#c.calls, 3, "after 0.25 s a new burst");
    score.hit(sc, rec({ weapon = 11, mv = 31, shell = true, attack = 3, shell_name = "Wp11Shell_Normal" }), 1.0)
    eq(c.calls[4][3], false, "Bow: heavy by arrow type, not MV (charged shot 31 MV: light)")
    score.hit(sc, rec({ weapon = 11, mv = 5, shell = true, attack = 4, shell_name = "Wp11Shell_Normal" }), 1.0)
    eq(#c.calls, 5, "another attack id (charge level) is a new burst"); eq(c.calls[5][2], "Bow:Wp11Shell_Normal", "same key")
end)

case("score: Long Sword spirit moves give MP +1 / skill +1 on entering", function()
    local c = fake_core()
    local sc = new_sc(c)
    score.action_changed(sc, 1, "Wp03Action.cKijinSlash1", 0.0)
    score.action_changed(sc, 2, "Wp03Action.cSlash1", 0.5)
    score.action_changed(sc, 3, "Wp00Action.cKijinX", 0.6)
    score.action_changed(sc, 4, "Wp03Action.cRenkiReleaseSlash", 0.7)
    eq(c.meters, 2, "two LS spirit entries")
end)

-- ================================================================== turbo.lua

local function fake_hunter(speed)
    local h = { speed = speed or 1.0, sets = 0, addr = "h1" }
    function h:call(name, v)
        if name == "get_ActionMotionSpeed" then return self.speed end
        if name == "set_ActionMotionSpeed" then self.speed = v; self.sets = self.sets + 1 return end
        error("no method " .. name)
    end
    function h:get_address() return self.addr end
    return h
end

case("turbo: scales the game's base once, follows new bases, restores on disable", function()
    local h, t = fake_hunter(1.0), turbo.new()
    turbo.update(t, h, false, 1.2)
    eq(h.sets, 0, "off: untouched")
    turbo.update(t, h, true, 1.2)
    check(math.abs(h.speed - 1.2) < 1e-9, "x1.2 written")
    local n = h.sets
    for _ = 1, 100 do turbo.update(t, h, true, 1.2) end
    eq(h.sets, n, "no writes while the value is ours")
    h.speed = 1.0  -- the game starts a new action
    turbo.update(t, h, true, 1.2)
    check(math.abs(h.speed - 1.2) < 1e-9, "new base scaled again")
    h.speed = 0.5
    turbo.update(t, h, true, 1.2)
    check(math.abs(h.speed - 0.6) < 1e-9, "another base value")
    turbo.update(t, h, true, 1.3)
    check(math.abs(h.speed - 0.65) < 1e-9, "factor change re-applies on the same base")
    turbo.update(t, h, true, 2.0)
    check(math.abs(h.speed - 0.65) < 1e-9, "factor clamped to 1.3")
    turbo.update(t, h, false, 1.2)
    check(math.abs(h.speed - 0.5) < 1e-9, "restored to the base")
    turbo.update(t, h, false, 1.2)
    eq(h.sets, h.sets, "idle after restore")
end)

case("turbo: another hunter object forgets the old base; engine errors disable it once", function()
    local h, t = fake_hunter(1.0), turbo.new()
    turbo.update(t, h, true, 1.2)
    local h2 = fake_hunter(1.0); h2.addr = "h2"
    turbo.update(t, h2, true, 1.2)
    check(math.abs(h2.speed - 1.2) < 1e-9, "new hunter scaled")
    local bad = { get_address = function() return "x" end, call = function() error("boom") end }
    local logged = 0
    log = { error = function() logged = logged + 1 end }
    turbo.update(t, bad, true, 1.2); turbo.update(t, bad, true, 1.2)
    eq(logged, 1, "logged once"); check(t.failed, "disabled")
    log = nil
end)

-- ================================================================== announcer.lua

local manifest = {
    dante = { rank = { D = {}, C = {}, B = { "dante/rank_B_1.ogg", "dante/rank_B_2.ogg" }, A = { "dante/rank_A_1.ogg" },
        S = { "dante/rank_S_1.ogg" }, SS = { "dante/rank_SS_1.ogg" }, SSS = { "dante/rank_SSS_1.ogg" } },
        drop = { "dante/drop_1.ogg", "dante/drop_2.ogg", "dante/drop_3.ogg", "dante/drop_4.ogg", "dante/drop_5.ogg", "dante/drop_6.ogg" } },
    default = { rank = { D = { "default/rank_D_1.ogg" } }, drop = {} },
    nico = { rank = { B = { "nico/rank_B_1.ogg" } }, drop = { "nico/drop_1.ogg", "nico/drop_2.ogg" } },
    morrison = { rank = { B = { "morrison/rank_B_1.ogg" } }, drop = { "morrison/drop_1.ogg", "morrison/drop_2.ogg", "morrison/drop_3.ogg",
        "morrison/drop_4.ogg", "morrison/drop_5.ogg", "morrison/drop_6.ogg", "morrison/drop_7.ogg" } },
}
local function fake_audio()
    local a = { loaded = {}, played = {}, vols = {}, deleted = 0 }
    a.api = {
        load = function(name, path) a.loaded[name] = path; return true end,
        play = function(name) a.played[#a.played + 1] = name; return true end,
        vol = function(name, v) a.vols[name] = v end,
        del = function(name) a.loaded[name] = nil; a.deleted = a.deleted + 1 end,
        rand = function() return 1 end,
    }
    return a
end

case("announcer: loads the chosen set with the data path, volume 0..128", function()
    local fa = fake_audio()
    local a = announcer.new(fa.api)
    a.data = manifest
    announcer.configure(a, "dante", 100, true)
    eq(a.nloaded, 6 + 6, "files of dante (D and C are empty)")
    eq(fa.loaded["dhw/dante/rank_B_1.ogg"], "reframework/data/DevilHunterWilds/sound/dante/rank_B_1.ogg", "path form")
    eq(fa.vols["dhw/dante/rank_B_1.ogg"], 128, "100% = 128")
    announcer.configure(a, "dante", 50, true)
    eq(fa.vols["dhw/dante/rank_B_1.ogg"], 64, "50% = 64")
    announcer.configure(a, "nico", 50, true)
    check(fa.loaded["dhw/dante/rank_B_1.ogg"] == nil, "old set unloaded"); eq(a.nloaded, 3, "nico loaded")
    announcer.configure(a, "off", 50, true)
    eq(a.nloaded, 0, "off unloads")
    -- (0.2.4) no sound device yet: tried again after RETRY_S, not every frame
    local clock0, now, tries, up = os.clock, 1000.0, 0, false
    os.clock = function() return now end
    a.load = function() tries = tries + 1; return up end
    announcer.configure(a, "nico", 50, true); local first = tries
    check(first > 0 and a.nloaded == 0, "nothing loads")
    for _ = 1, 100 do now = now + 0.01; announcer.configure(a, "nico", 50, true) end
    eq(tries, first, "not every frame")
    up = true; now = now + announcer.RETRY_S; announcer.configure(a, "nico", 50, true)
    eq(a.nloaded, 3, "the device is there: loaded")
    os.clock = clock0
end)

case("announcer: rank-up voices, drop lines per rank, one sound at a time, no retry of a failing set", function()
    local fa = fake_audio()
    local a = announcer.new(fa.api)
    a.data = manifest
    announcer.configure(a, "dante", 100, true)
    check(announcer.on_event(a, { type = "rank_up", from = 2, to = 3 }), "B plays"); eq(a.last, "dante/rank_B_1.ogg", "B file")
    check(not announcer.on_event(a, { type = "rank_up", from = 0, to = 1 }), "D has no dante line")
    check(not announcer.on_event(a, { type = "rank_down", from = 3, to = 1, cause = "hit" }), "no drop line below S")
    check(not announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "decay" }), "decay is silent")
    -- DMC5 picks the drop line at random whatever the rank (live run 2026-12-13): any drop line at S, SS and SSS
    for from = 5, 7 do
        a.last = nil
        announcer.on_event(a, { type = "rank_down", from = from, to = 3, cause = "hit" })
        check(a.last and a.last:find("^dante/drop_%d"), "a Dante drop line at rank " .. from)
    end
    do   -- every line can come at every rank, drop_5 / 6 too (DMC5 never plays those two; kept on purpose, 2026-12-23)
        local seen, r = {}, a.rand
        local k = 0
        a.rand = function(n) k = k % n + 1; return k end
        for _ = 1, 12 do announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" }); seen[a.last] = true end
        a.rand = r
        local n = 0
        for _ in pairs(seen) do n = n + 1 end
        check(n >= 6, "all six Dante drop lines reachable from S (got " .. n .. ")")
    end
    announcer.configure(a, "dante", 100, false)
    local n = #fa.played
    announcer.on_event(a, { type = "rank_down", from = 7, to = 5, cause = "hit" })
    eq(#fa.played, n, "drop lines off")
    announcer.configure(a, "morrison", 100, true)
    for from = 5, 7 do
        a.last = nil
        announcer.on_event(a, { type = "rank_down", from = from, to = 3, cause = "hit" })
        check(a.last and a.last:find("^morrison/drop_%d"), "a Morrison drop line at rank " .. from)
    end
    announcer.configure(a, "nico", 100, true)
    announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" }); check(a.last:find("^nico/drop_"), "Nico any drop")
    announcer.configure(a, "default", 100, true)
    check(not announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" }), "Default has no drop lines")
    announcer.on_event(a, { type = "rank_up", from = 0, to = 1 }); eq(a.last, "default/rank_D_1.ogg", "Default D")
    -- a set whose files fail to load is tried once only
    local loads = 0
    local bad = announcer.new({ load = function() loads = loads + 1; return false end, play = function() end, vol = function() end, del = function() end })
    bad.data = manifest
    announcer.configure(bad, "dante", 100, true); announcer.configure(bad, "dante", 100, true)
    eq(loads, 12, "12 files tried once"); check(bad.err ~= "", "error text kept")
end)

-- the dhw_audio backend (DevilHunterWildsAudio.dll): volume 0..1, names play at once so the previous line is stopped
local function fake_dhw_audio()
    local a = { loaded = {}, played = {}, vols = {}, stopped = {}, unloaded = 0, playing = {}, calls = {} }
    a.api = {
        native = true,
        load = function(name, path)
            if a.fail_load then return false, "cannot load " .. path end
            a.loaded[name] = path; return true
        end,
        play = function(name, vol)
            a.played[#a.played + 1] = name; a.calls[#a.calls + 1] = { name, vol }; a.playing[name] = true; return true
        end,
        vol = function(name, v) a.vols[name] = v; return true end,
        del = function(name) a.loaded[name] = nil; a.unloaded = a.unloaded + 1; return true end,
        stop = function(name) a.stopped[#a.stopped + 1] = name; a.playing[name] = nil; return true end,
        rand = function() return 1 end,
    }
    return a
end

case("announcer (dhw_audio): .flac paths, volume 0..1, previous line stopped, no seek tricks", function()
    local flac = {
        dante = { rank = { B = { "dante/rank_B_1.flac", "dante/rank_B_2.flac" }, A = { "dante/rank_A_1.flac" } },
            drop = { "dante/drop_1.flac", "dante/drop_2.flac", "dante/drop_3.flac", "dante/drop_4.flac" } },
    }
    local fa = fake_dhw_audio()
    local a = announcer.new(fa.api)
    check(a.native, "native backend")
    a.data = flac
    announcer.configure(a, "dante", 100, true)
    eq(a.nloaded, 3 + 4, "files of dante")
    eq(fa.loaded["dhw/dante/rank_B_1.flac"], "reframework/data/DevilHunterWilds/sound/dante/rank_B_1.flac", "path form")
    eq(fa.vols["dhw/dante/rank_B_1.flac"], 1.0, "100% = 1.0")
    announcer.configure(a, "dante", 50, true)
    eq(fa.vols["dhw/dante/rank_B_1.flac"], 0.5, "50% = 0.5")
    check(announcer.on_event(a, { type = "rank_up", from = 2, to = 3 }), "B plays")
    eq(fa.calls[1][1], "dhw/dante/rank_B_1.flac", "played the B line"); eq(fa.calls[1][2], 0.5, "with the volume")
    eq(#fa.stopped, 0, "nothing to stop before the first line")
    check(announcer.on_event(a, { type = "rank_up", from = 3, to = 4 }), "A plays")
    eq(fa.stopped[1], "dhw/dante/rank_B_1.flac", "the B line was stopped before the A line")
    announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" })
    eq(fa.stopped[2], "dhw/dante/rank_A_1.flac", "A line stopped before the drop line")
    check(a.last and a.last:find("^dante/drop_%d%.flac"), "S -> a drop line")
    announcer.configure(a, "off", 50, true)
    eq(a.nloaded, 0, "off unloads"); eq(fa.unloaded, 7, "all unloaded")
    -- a failing load keeps the plugin's message
    local bad = fake_dhw_audio(); bad.fail_load = true
    local b = announcer.new(bad.api); b.data = flac
    announcer.configure(b, "dante", 100, true)
    eq(b.nloaded, 0, "nothing loaded"); check(b.err:find("cannot load", 1, true), "plugin message kept: " .. b.err)
end)

case("announcer: backend choice (dhw_audio when present, ReframeworkAudio only as the fallback)", function()
    local save_dhw, save_load, save_play, save_log = dhw_audio, loadAudio, playAudio, log
    local lines = {}
    log = { info = function(m) lines[#lines + 1] = m end, error = function() end }
    dhw_audio = { load = function() return true end, play = function() return true end, set_volume = function() return true end,
        unload = function() return true end, stop = function() return true end }
    loadAudio, playAudio = function() return true end, function() return true end
    local a = announcer.new()
    check(a.native, "dhw_audio present: native")
    eq(a.load, dhw_audio.load, "uses dhw_audio.load"); eq(a.stop, dhw_audio.stop, "uses dhw_audio.stop")
    dhw_audio = nil
    local b = announcer.new()
    check(not b.native, "dhw_audio missing: legacy"); eq(b.load, loadAudio, "uses loadAudio")
    check(b.seek == nil or type(b.seek) == "function", "legacy seek optional")
    loadAudio, playAudio = nil, nil
    local c = announcer.new()
    check(not c.native and c.load == nil, "no plugin at all: nothing to call")
    c.data = { dante = { rank = { B = { "dante/rank_B_1.flac" } }, drop = {} } }
    announcer.configure(c, "dante", 100, true)  -- must not raise
    eq(c.nloaded, 0, "nothing loads without a plugin"); check(c.err ~= "", "error text kept")
    dhw_audio, loadAudio, playAudio, log = save_dhw, save_load, save_play, save_log
    check(#lines <= 1, "backend logged once")
end)

-- ================================================================== settings.lua

case("settings: sanitize ignores unknown keys and wrong types, clamps ranges", function()
    local v = settings.sanitize({ enabled = "yes", rules = "mhgu", penalty = "nope", hud_x = 250, hud_scale = -4, volume = 40.5,
        announcer = "morrison", turbo = true, turbo_factor = 9, bogus = 1 })
    eq(v.enabled, true, "wrong type: default"); eq(v.rules, "mhgu", "valid enum"); eq(v.penalty, "every_hit", "bad enum: default")
    eq(v.hud_x, 100, "clamped"); eq(v.hud_scale, 0.3, "clamped low"); eq(v.volume, 40.5, "kept"); eq(v.announcer, "morrison", "enum")
    eq(v.turbo, true, "bool"); eq(v.turbo_factor, 1.3, "clamped"); eq(v.bogus, nil, "unknown key dropped")
    local d = settings.sanitize(nil)
    eq(d.announcer, "dante", "default announcer"); eq(d.volume, 100, "default volume"); eq(d.turbo, false, "turbo off by default")
    eq(d.turbo_factor, 1.2, "turbo 1.2"); eq(d.penalty, "every_hit", "default penalty is DMC5's"); eq(d.rules, "dmc5", "default rules")
end)

case("settings: load, debounced save (only the persisted keys), failing io is survivable", function()
    local saved, dumps = nil, 0
    local S = settings.new({ load = function() return { volume = 30, junk = 1 } end,
        dump = function(path, t) dumps = dumps + 1; saved = t end })
    settings.load(S)
    eq(S.v.volume, 30, "loaded")
    S.v.hud_test = "cycle"  -- runtime, must not be saved
    S.v.volume = 20; settings.tick(S, 10.0); settings.touch(S)
    settings.tick(S, 10.5); eq(dumps, 0, "not yet")
    settings.tick(S, 11.1); eq(dumps, 1, "saved after a quiet second")
    eq(saved.volume, 20, "value saved"); eq(saved.hud_test, nil, "runtime key not saved"); eq(saved.junk, nil, "junk not saved")
    settings.tick(S, 20.0); eq(dumps, 1, "no repeat")
    local S2 = settings.new({ load = function() error("no file") end, dump = function() error("disk full") end })
    settings.load(S2); eq(S2.v.volume, 100, "defaults after a failed load")
    settings.touch(S2); settings.tick(S2, 5.0); check(S2.err:find("disk full"), "error kept, no crash")
end)

-- ================================================================== the main script on a faked engine

local now_t = 0.0
local frame_fns, ui_fns, draw_fns, init_fns, reset_fns, hooks = {}, {}, {}, {}, {}, {}
local audio = fake_audio()
loadAudio, playAudio, setVolume, deleteAudio = audio.api.load, audio.api.play, audio.api.vol, audio.api.del
local logs = {}
log = { error = function(m) logs[#logs + 1] = m end, info = function() end }
local saved_settings = nil
local function seg_node(id, ms)
    return { type = "segment", silent = false, duration_ms = ms, entry_ms = 0, exit_ms = ms, cues_ms = {}, volume_db = 0, rtpc = {},
        stems = { { file = "audio/" .. id .. "_0.flac", volume_db = 0, rtpc = {} } } }
end
local music_manifest = {   -- a tiny straight track under the id "nero": one looping 8 s segment, silent outro / off
    format = "dhw-music-1", title = "Test Theme", character = "Nero", type = "straight", rank_names = { "SR_E", "SR_D", "SR_C", "SR_B", "SR_A", "SR_S", "SR_SS", "SR_SSS" },
    states = { pre_combat = 10, outro = 11, off = 11, silence = 11, combat_by_rank = { SR_E = 10, SR_D = 10, SR_C = 10, SR_B = 10, SR_A = 10, SR_S = 10, SR_SS = 10, SR_SSS = 10 } },
    switch = { meter = { tempo = 120, beats_per_bar = 4 }, props = { Volume = 0 }, rules = { { src = { -1 }, dst = { -1 }, src_sync = "Immediate",
        fade_out = { time_ms = 0, offset_ms = 0 }, fade_in = { time_ms = 0, offset_ms = 0 }, play_post_exit = true } } },
    nodes = {
        ["10"] = { type = "playlist", silent = false, volume_db = 0, items = { { item_id = 1, mode = "ContinuousSequence", loop = 1,
            children = { { item_id = 2, segment = 20, loop = 0 } } } } },
        ["20"] = seg_node(20, 8000),
        ["11"] = { type = "playlist", silent = true, volume_db = 0, items = {} },
    },
}
json = {
    load_file = function(path)
        if path == "DevilHunterWilds/sound/announcers.json" then return manifest end
        if path == "DevilHunterWilds/music/nero/manifest.json" then return music_manifest end
        return nil
    end,
    dump_file = function(path, t) saved_settings = t end,
}

local function obj(t, typename)
    t.call = function(self, name, ...)
        local f = self[name] or self[name:match("^[^(]+")]
        if type(f) == "function" then return f(self, ...) end
        error("no method " .. name)
    end
    t.get_type_definition = function() return { get_full_name = function() return typename or "app.Stub" end } end
    t.get_field = function(self, n) return rawget(self, n) end
    t.get_address = function(self) return self._addr or tostring(self) end
    return t
end

local action_id = obj({ _Category = 3, _Index = 1 })
local action_class = "app.Wp03Action.cSlash1"
local base = obj({
    get_CurrentActionID = function() return action_id end,
    get_CurrentAction = function() return obj({}, action_class) end,
})
local weapon = obj({ _WpType = 3 })
local speed = 1.0
local hunter = obj({
    _addr = "master",
    get_BaseActionController = function() return base end,
    get_Weapon = function() return weapon end,
    get_ActionMotionSpeed = function() return speed end,
    set_ActionMotionSpeed = function(_, v) speed = v end,
})
local ai_hunter = obj({ _addr = "ai", get_Weapon = function() return weapon end })
local mission = obj({ get_IsPlayingQuest = function() return false end, get_IsQuestEndShowing = function() return false end })
local playing, endshow = false, false
mission.get_IsPlayingQuest = function() return playing end
mission.get_IsQuestEndShowing = function() return endshow end

local function make_hit(mv, attack, owner_name, dmg_type)
    local dd = nil
    if dmg_type ~= false then dd = obj({ FinalDamage = 33.0 }, dmg_type or "app.cDamageParamEm") end
    local ad = obj({ _Attack = mv, _ParryDamage = 0 })
    local em = obj({ get_IsBoss = function() return true end })
    local comp = obj({ _Context = obj({ _Em = em }) })
    return obj({
        get_DamageData = function() return dd end,
        get_AttackIndex = function() return { _Index = attack, _Resource = 2 } end,
        ["<AttackData>k__BackingField"] = ad,
        get_AttackOwner = function() return obj({ get_Name = function() return owner_name or "MasterPlayer" end }) end,
        get_DamageOwner = function() return obj({ getComponent = function() return comp end }) end,
    })
end

local function td(name)
    local t = {
        get_full_name = function() return name end,
        get_method = function(_, m) return { name = m } end,
        get_fields = function() return {} end,
    }
    if name == "app.cHunterWp12Handling" then   -- the Heavy Bowgun declares its own onParrySuccess (seen in game)
        t.get_methods = function(self) return { { name = "Wp12:onParrySuccess",
            get_name = function() return "onParrySuccess" end, get_declaring_type = function() return self end } } end
    elseif name == "app.cHunterWp00Handling" then   -- inherits it: the method's declaring type is the base
        t.get_methods = function() return { { name = "Wp00:onParrySuccess",
            get_name = function() return "onParrySuccess" end, get_declaring_type = function() return "base" end } } end
    end
    return t
end
local master_info = obj({ get_Character = function() return hunter end })
local pm_stub = obj({ getMasterPlayer = function() return master_info end })  -- created once: the stubs must not allocate
local extra_singletons = {}   -- set by later cases (app.SoundMusicManager)
sdk = {
    find_type_definition = function(n) return td(n) end,
    hook = function(m, pre) hooks[m.name] = pre end,
    to_managed_object = function(x) return x end,
    to_int64 = function(x) return x end,
    to_ptr = function(x) return x end,
    get_native_field = function(o, _, f) return o[f] end,
    typeof = function(n) return n end,
    get_managed_singleton = function(n)
        if n == "app.PlayerManager" then return pm_stub
        elseif n == "app.MissionManager" then return mission end
        return extra_singletons[n]
    end,
}
-- via.Application.get_UpTimeSecond() is read through td():get_method(...):call(nil)
local base_td = td
td = function(name)
    local t = base_td(name)
    if name == "via.Application" then
        t.get_method = function() return { call = function() return now_t end } end
    end
    return t
end
re = {
    on_frame = function(f) frame_fns[#frame_fns + 1] = f end,
    on_draw_ui = function(f) ui_fns[#ui_fns + 1] = f end,
    on_script_reset = function(f) reset_fns[#reset_fns + 1] = f end,
}
local ui_calls = 0
imgui = setmetatable({}, { __index = function(_, k)
    return function(...)
        ui_calls = ui_calls + 1
        if k == "tree_node" then return true end
        if k == "checkbox" then local _, v = ...; return false, v end
        if k == "combo" then local _, i = ...; return false, i end
        if k == "slider_float" or k == "slider_int" then local _, v = ...; return false, v end
        if k == "button" or k == "is_item_hovered" then return false end
    end
end })
local hud_draws, hud_last_events, hud_inits = 0, {}, 0
package.loaded["DevilHunterWilds.hud"] = {
    init = function() hud_inits = hud_inits + 1 end,
    draw = function(view, events, set)
        hud_draws = hud_draws + 1
        for i = 1, events.n do hud_last_events[#hud_last_events + 1] = events[i].type .. ":" .. tostring(events[i].to) end
        hud_last_events.view, hud_last_events.set = view, set
    end,
}
d2d = { register = function(i, d) init_fns[#init_fns + 1] = i; draw_fns[#draw_fns + 1] = d end }
-- fake Wilds panels and bar drawing, for the bars watchdog case (the real ones have bars_test.lua)
local FBG = { hidden = false, failed = false, hides = 0, restores = 0 }
function FBG.read(inp) inp.ok, inp.hp, inp.red, inp.st = true, 100.0, 100.0, 100.0 end
function FBG.panels(inp, hide)
    inp.game_shows, inp.heat, inp.cold, inp.danger = true, false, false, false
    if hide then FBG.hidden = true; FBG.hides = FBG.hides + 1 end
end
function FBG.restore() if FBG.hidden then FBG.restores = FBG.restores + 1 end; FBG.hidden = false end
function FBG.retry() FBG.failed = false end
package.loaded["DevilHunterWilds.bars_game"] = FBG
local FHB = { draws = 0, throw = false }
function FHB.init() return 1, 0 end
function FHB.counts() return 1, 0 end
function FHB.draw() if FHB.throw then error("draw broke") end end
function FHB.draw_party(sts, inps, n) FHB.party_draws = FHB.party_draws + 1; if FHB.party_throw then error("party draw broke") end end
FHB.party_draws = 0
package.loaded["DevilHunterWilds.hud_bars"] = FHB
-- fake Devil Trigger gauge drawing (the real one has dt_test.lua): records the last view it was given
local FHD = { draws = 0, inits = 0 }
function FHD.init() FHD.inits = FHD.inits + 1; return 70, 0 end
function FHD.counts() return 70, 0 end
function FHD.draw(view) FHD.draws = FHD.draws + 1; FHD.view = view end
-- (0.2.2 step 3) the real module's per-bar-count set names and its rule for which count is drawn (pure; its init and
-- draw are not used here)
do
    local RHD = dofile("src/reframework/autorun/DevilHunterWilds/hud_dt.lua")
    FHD.SET_POSSIBLE, FHD.SET_LIGHTNING, FHD.SETS = RHD.SET_POSSIBLE, RHD.SET_LIGHTNING, RHD.SETS
    FHD.possible_n, FHD.lightning_n = RHD.possible_n, RHD.lightning_n
end
package.loaded["DevilHunterWilds.hud_dt"] = FHD
-- fake party gauges (the real ones have party_test.lua): row 1 is a support hunter with key FPG.key, rows 2-4 are empty
local FPG = { hidden = false, failed = false, rows = 0, hides = 0, restores = 0, key = 5001, hp = 80.0 }
function FPG.read(rows)
    for i = 1, 4 do rows[i].ok = false end
    local r = rows[1]
    r.ok, r.shown, r.hp, r.red, r.max, r.max_nom, r.x, r.y, r.key = true, true, FPG.hp, FPG.hp, 100.0, 100.0, 97.0, 246.2, FPG.key
    FPG.rows = 1
    return true
end
function FPG.hide(on) if on then FPG.hidden = true; FPG.hides = FPG.hides + 1 else FPG.restore() end end
function FPG.restore() if FPG.hidden then FPG.restores = FPG.restores + 1 end; FPG.hidden = false end
function FPG.retry() FPG.failed = false end
package.loaded["DevilHunterWilds.party_game"] = FPG

dofile("src/reframework/autorun/DevilHunterWilds.lua")
local R = _G.DevilHunterWilds
R.settings.v.bars_on = false   -- the bars have their own test (bars_test.lua); this stub engine has no health or GUI objects
R.settings.v.boss_on = false   -- likewise the monster bar (boss_test.lua)
R.settings.v.party_bars_on = false   -- and the party bars (party_test.lua)
for _, f in ipairs(init_fns) do f() end

local function step(n)
    for _ = 1, n or 1 do
        now_t = now_t + 1 / 60
        for _, f in ipairs(frame_fns) do f() end
        for _, f in ipairs(draw_fns) do f() end
    end
end
local function hit(mv, attack, owner, who) hooks["evHit_AttackPostProcess(app.HitInfo)"]({ nil, who or hunter, make_hit(mv, attack, owner) }) end
local function taken(dmg) hooks["evHit_Damage(app.HitInfo)"]({ nil, hunter, make_hit(1, 1, nil, dmg ~= false and "app.cDamageParamPl" or false) }) end
local function act(cat, idx, class) action_id._Category, action_id._Index, action_class = cat, idx, class end
local n_act = 0
local function new_move_hit(mv)  -- a new action (own key) then a hit on it
    n_act = n_act + 1
    act(3, 100 + n_act, "app.Wp03Action.cMove" .. n_act)
    step(1)
    hit(mv, n_act)
    step(1)
end

case("main: loads, hooks both hit events, builds the DMC5 core by default", function()
    check(R and R.core and R.s, "core built")
    eq(R.rules, "dmc5", "default rules")
    check(hooks["evHit_AttackPostProcess(app.HitInfo)"] and hooks["evHit_Damage(app.HitInfo)"], "hooks")
    eq(#logs, 0, "no errors logged: " .. table.concat(logs, "; "))
    eq(hud_inits, 1, "hud init called from the d2d init")
    step(5)
    eq(game.weapon_key(3), "LS", "weapon keys")
    eq(R.settings.v.music_on, false, "music is off by default")
    check(hooks["executeBattleAction"], "Wilds' battle state is followed all the same (0.2.4)")
end)

case("main: hits from AI support hunters, non-monster hits and MV 0 do not score", function()
    local before = R.sc.scored
    hit(40, 1, nil, ai_hunter); step(1)
    hooks["evHit_AttackPostProcess(app.HitInfo)"]({ nil, hunter, make_hit(40, 2, nil, "app.cDamageParamOther") }); step(1)
    hit(0, 3); step(1)
    eq(R.sc.scored, before, "nothing scored")
    eq(R.core.view(R.s).rank, 0, "rank none")
end)

case("main: scoring raises the rank, plays the announcer, delivers events to the HUD once", function()
    for _ = 1, 12 do new_move_hit(80) end
    local v = R.core.view(R.s)
    check(v.rank >= 3, "rank B or better after 12 heavy moves (got " .. v.rank .. ")")
    check(#audio.played >= 1, "a rank-up voice played")
    check(#hud_last_events >= 3, "HUD saw rank_up events")
    local n = #hud_last_events
    step(10)
    eq(#hud_last_events, n, "events are delivered once")
    eq(hud_last_events.view, v, "the HUD gets the core's reused view table")
    eq(hud_last_events.set.hud_x, 90.0, "settings table reaches the HUD with flat hud_ keys")
    eq(hud_last_events.set.hud_test, false, "no HUD test")
end)

case("main: a damaging hit costs ranks (default every hit); one charge per hit; drop line from S", function()
    -- climb to S or better
    local guard = 0
    while R.core.view(R.s).rank < 5 and guard < 200 do new_move_hit(80); guard = guard + 1 end
    check(R.core.view(R.s).rank >= 5, "reached S")
    local from = R.core.view(R.s).rank
    local played = #audio.played
    taken(); step(1)
    eq(R.core.view(R.s).rank, from - 2, "two ranks down")
    eq(#audio.played, played + 1, "a drop line played")
    check(audio.played[#audio.played]:find("drop_"), "it is a drop line")
    step(3)
    eq(R.core.view(R.s).rank, from - 2, "one charge for one hit")
    taken(false); step(2)
    eq(R.core.view(R.s).rank, from - 2, "a contact without damage costs nothing")
    taken(); step(1)
    eq(R.core.view(R.s).rank, from - 4 < 0 and 0 or from - 4, "the next separate hit is a new charge")
end)

case("main: Wilds' real hits (no damage data): contact + HP drop = one damaging hit, either order; poison and harmless contacts are free", function()
    local hp = 200.0
    local hm = obj({ get_Health = function() return hp end })
    local hh = obj({ get_HealthMgr = function() return hm end })
    hunter.get_HunterHealth = function() return hh end
    step(150)   -- the master and its HP manager are re-resolved every 2 s
    local function climb()
        while R.core.view(R.s).rank < 5 do new_move_hit(80) end
        step(100)   -- past the guard after the last rank-up
        while R.core.view(R.s).rank < 5 do new_move_hit(80) end
        return R.core.view(R.s).rank
    end
    local from = climb()
    taken(false); hp = hp - 30; step(1)
    eq(R.core.view(R.s).rank, from - 2, "contact + HP drop: two ranks down")
    step(3)
    eq(R.core.view(R.s).rank, from - 2, "counted once")
    from = climb()
    hp = hp - 10; step(12); taken(false); step(1)
    eq(R.core.view(R.s).rank, from - 2, "HP drop first, contact 0.2 s later: one hit")
    from = climb()
    for _ = 1, 5 do hp = hp - 2; step(30) end
    step(60)
    check(R.core.view(R.s).rank >= from - 1, "poison ticks (HP drops, no contact) cost no hit penalty")
    from = R.core.view(R.s).rank
    taken(false); step(40)
    eq(R.core.view(R.s).rank, from, "a contact without an HP drop costs nothing")
    hunter.get_HunterHealth = nil
    step(150)
end)

case("main: charge grace: a hit while charging is held 1.5 s; landing an attack forgives it, no trade pays; a knockdown pays at once", function()
    eq(game.is_charge("Wp00Action.cStrongCharge"), true, "GS strong charge")
    eq(game.is_charge("Wp00Action.cTackle"), true, "GS tackle")
    eq(game.is_charge("Wp00Action.cStrongVerticalSlash"), false, "the release is not a charge")
    eq(game.is_charge("Wp09Action.cChargeBottleFill"), false, "a Charge Blade phial action is not a charge-up")
    local function climb()
        while R.core.view(R.s).rank < 5 do new_move_hit(80) end
        return R.core.view(R.s).rank
    end
    local function rank() return R.core.view(R.s).rank end
    local n = 600
    local function charge() n = n + 1; act(3, n, "app.Wp03Action.cStrongCharge"); step(2) end
    local from = climb()
    charge(); taken(); step(1)
    eq(rank(), from, "held while charging")
    new_move_hit(80); step(120)
    check(rank() >= from, "the charged attack landed within the grace: forgiven")
    from = climb()
    charge(); taken(); step(1)
    eq(rank(), from, "held")
    step(95)
    eq(rank(), 3, "no attack landed in 1.5 s: the hit pays (S+ lands on B)")
    from = climb()
    charge(); n = n + 1; act(5, n, "app.Wp03Action.cDamageSmashFront"); taken(); step(1)
    eq(rank(), 3, "knocked out of the charge: pays at once")
    n = n + 1; act(3, n, "app.Wp03Action.cSlash1"); step(2)
end)

case("main: counter grace: a hit in the SA counter stance is forgiven when the success action follows, pays when not", function()
    local function climb()
        while R.core.view(R.s).rank < 5 do new_move_hit(80) end
        return R.core.view(R.s).rank
    end
    local function rank() return R.core.view(R.s).rank end
    local n = 700
    local function a(name) n = n + 1; act(3, n, name) end
    local from = climb()
    a("app.Wp08Action.cSwordCounterSlash"); step(2); taken(); step(1)
    eq(rank(), from, "held in the stance")
    a("app.Wp08Action.cSwordCounterSlashSuccess"); step(60)
    check(rank() >= from, "the success followed: forgiven (and the counter bonus paid)")
    eq(score.is_counter_stance(game.action_name), true, "still in the success action")
    from = climb()
    a("app.Wp08Action.cSwordCounterSlash"); step(2); taken(); step(1)
    eq(rank(), from, "held")
    step(45)
    check(rank() < from, "no success in 0.6 s: the hit pays")
    from = climb()
    a("app.Wp08Action.cSwordUSlashRight"); step(2); taken(); step(1)
    check(rank() < from, "outside the stance: pays at once")
    a("app.Wp08Action.cSwordVSlash"); step(2)
end)

case("game: onParrySuccess is also hooked on handlers that override it (HBG), not on ones that inherit it", function()
    eq(table.concat(game.parry_overrides, ","), "12", "only Wp12 declares its own")
    check(hooks["Wp12:onParrySuccess"] ~= nil and hooks["Wp00:onParrySuccess"] == nil, "hooks")
    local wh = obj({ get_Hunter = function() return hunter end })
    local n0 = R.sc.bonus_n.offset or 0
    step(120)   -- past any earlier offset's window
    hooks["Wp12:onParrySuccess"]({ nil, wh, 1 }); step(1)
    eq(R.sc.bonus_n.offset or 0, n0 + 1, "a won Wyverncounter pays the offset bonus")
    hooks["onParrySuccess"]({ nil, wh, 1 }); step(1)
    eq(R.sc.bonus_n.offset or 0, n0 + 1, "the base call from the same offset (if the override calls it): once")
end)

case("main: blocked hits are free: chip damage while guarding costs nothing unless a damage reaction follows", function()
    local function climb()
        while R.core.view(R.s).rank < 5 do new_move_hit(80) end
        return R.core.view(R.s).rank
    end
    local function rank() return R.core.view(R.s).rank end
    local n = 800
    local function a(name) n = n + 1; act(3, n, name) end
    eq(score.is_guarding("app.Wp06Action.cGuard"), true, "guard")
    eq(score.is_guarding("app.Wp06Action.cSuperGuardLoop"), true, "Lance Power Guard")
    eq(score.is_guarding("app.Wp06Action.cGuardEnd"), false, "lowering the shield is not a guard")
    eq(score.is_guarding("app.Wp06Action.cFinishStingerChargeSP_01"), true, "Lance Charge Counter stance (guard point)")
    eq(score.is_guarding("app.Wp06Action.cFinishCounterToGuardPoint_Small_StabUp"), true, "its absorbed-hit counter")
    eq(score.is_guarding("app.Wp06Action.cFinishCounterStinger"), false, "the released counter is an attack")
    eq(score.is_guarding("app.Wp06Action.cStab2"), false, "an attack")
    local from = climb()
    a("app.Wp06Action.cGuard"); step(2); taken(); step(1)
    a("app.Wp06Action.cGuardReaction_Small"); step(30)
    eq(rank(), from, "blocked (guard reaction): free")
    a("app.Wp00Action.cGuardReaction_Large"); step(1); taken(); step(30)
    eq(rank(), from, "chip damage after the guard reaction began: free")
    a("app.Wp06Action.cGuard"); step(2); taken(); step(30)
    eq(rank(), from, "chip damage, the guard goes on: free")
    a("app.Wp06Action.cGuard"); step(2); taken(); step(1)
    a("app.Wp06Action.cDamageSmall"); step(2)
    check(rank() < from, "the guard failed (damage reaction): pays")
    -- 0.2.5: a roar or a tremor right after a blocked hit is not a failed guard
    for _, r in ipairs({ "app.Wp06Action.cDamageEarStartS", "app.PlayerCommonAction.cDamageEarSmall", "app.Wp06Action.cDamageQuakeSS" }) do
        from = climb()
        a("app.Wp06Action.cGuard"); step(2); taken(); step(1); a(r); step(30)
        eq(rank(), from, "blocked, then " .. r .. ": free")
    end
    eq(score.is_damage_reaction("app.Wp06Action.cDamageSmashFront"), true, "sent flying is one")
    from = climb()
    a("app.Wp06Action.cStab2"); step(2); taken(); step(1)
    check(rank() < from, "hit while attacking: pays at once")
    a("app.Wp06Action.cStab3"); step(2)
end)

case("main: knockdown reaction takes precedence and charges once for the run; 'knockdown and caught only' ignores plain hits", function()
    while R.core.view(R.s).rank < 5 do new_move_hit(80) end
    local from = R.core.view(R.s).rank
    act(5, 1, "app.PlayerCommonAction.cDamageSmashFront"); taken(); step(1)
    eq(R.core.view(R.s).rank, from - 2, "knockdown pays once with the damage hit")
    step(20)
    eq(R.core.view(R.s).rank, from - 2, "the long reaction does not pay again")
    act(3, 7, "app.Wp03Action.cSlash1"); step(2)
    -- switch the option live
    R.settings.v.penalty = "knockdown_caught"
    step(1)
    while R.core.view(R.s).rank < 4 do new_move_hit(80) end
    local r = R.core.view(R.s).rank
    taken(); step(2)
    eq(R.core.view(R.s).rank, r, "a plain hit is free in this mode")
    act(5, 2, "app.PlayerCommonAction.cDamageSmashBack"); step(1)
    eq(R.core.view(R.s).rank, r - 2, "a knockdown still pays")
    act(3, 8, "app.Wp03Action.cSlash1"); step(2)
    R.settings.v.penalty = "every_hit"; step(1)
end)

case("main: cart resets the rank; quest start and end reset it too", function()
    while R.core.view(R.s).rank < 2 do new_move_hit(80) end
    act(9, 1, "app.PlayerCommonAction.cDieFront"); step(2)
    eq(R.core.view(R.s).rank, 0, "cart: rank none")
    check(not game.alive, "not alive while dying")
    act(3, 9, "app.Wp03Action.cSlash1"); step(2)
    check(game.alive, "alive again")
    while R.core.view(R.s).rank < 2 do new_move_hit(80) end
    playing = true; step(16)
    eq(R.core.view(R.s).rank, 0, "quest start resets")
    while R.core.view(R.s).rank < 2 do new_move_hit(80) end
    step(20)
    check(R.core.view(R.s).rank >= 2, "kept through the quest")
    endshow = true; step(16)
    eq(R.core.view(R.s).rank, 0, "quest end screen resets")
    playing, endshow = false, false; step(16)
    -- 2026-12-16: a quest that starts while a fight is on (a field hunt becoming a quest) leaves the fight alone
    while R.core.view(R.s).rank < 2 do new_move_hit(80) end
    local battle0 = game.bgm.battle
    game.bgm.battle = true
    playing = true; step(16)
    check(R.core.view(R.s).rank >= 2, "quest start during a fight: rank kept (and the music not silenced)")
    game.bgm.battle = battle0
    endshow = true; step(16)
    eq(R.core.view(R.s).rank, 0, "its quest end still resets")
    playing, endshow = false, false; step(16)
end)

case("main: Turbo through the main loop; setting off restores; HUD test mirrors into the settings table", function()
    R.settings.v.turbo = true; step(2)
    check(math.abs(speed - 1.2) < 1e-9, "x1.2 applied")
    speed = 1.0; step(1)
    check(math.abs(speed - 1.2) < 1e-9, "scaled again for the next action")
    R.settings.v.turbo = false; step(1)
    check(math.abs(speed - 1.0) < 1e-9, "restored")
    -- multiplayer gate (the user, 2026-12-09): off in multiplayer only when switched on AND other people are in
    local g = package.loaded["DevilHunterWilds.game"]
    check(g.turbo_allowed(0, true) and g.turbo_allowed(2, false) and not g.turbo_allowed(1, true), "gate rule")
    eq(R.settings.v.turbo_mp_off, false, "hunter: Turbo stays on online by default")
    eq(R.settings.v.turbo_monster_mp_off, true, "monsters: off online by default")
    R.settings.v.turbo, R.settings.v.turbo_mp_off = true, true
    local saved_others = g.others
    g.others = 1
    local saved_poll = g.poll
    g.poll = function(t) g.t = t; g.others = 1 end  -- keep the fake count through the frame
    step(2)
    check(math.abs(speed - 1.0) < 1e-9, "another person in the session: Turbo off")
    g.poll = function(t) g.t = t; g.others = 0 end
    step(2)
    check(math.abs(speed - 1.2) < 1e-9, "alone again: Turbo back on")
    g.poll, g.others = saved_poll, saved_others
    R.settings.v.turbo, R.settings.v.turbo_mp_off = false, false
    step(1)
    check(math.abs(speed - 1.0) < 1e-9, "restored after the gate test")
    R.settings.test.mode = 2; step(1)
    eq(hud_last_events.set.hud_test, 0, "cycle test: this script drives a forced rank (0 at the start)")
    local before = #audio.played
    step(60 * 9)  -- Dante has no D or C voice: B is reached after 6 s
    check(#audio.played > before or R.settings.v.announcer == "off", "the cycle plays rank-up voices")
    R.settings.test.mode = 1; R.settings.test.rank = 4; step(1)
    eq(hud_last_events.set.hud_test, 4, "forced rank")
    R.settings.test.mode = 0; step(1)
    eq(hud_last_events.set.hud_test, false, "test off")
end)

case("main: Rules switch rebuilds the core; disabled mod scores nothing; menu draws; settings saved", function()
    R.settings.v.rules = "mhgu"; step(2)
    eq(R.rules, "mhgu", "MHGU core"); check(R.core.view(R.s), "its view works")
    hit(100, 99); step(2)
    new_move_hit(80)
    check(R.core.view(R.s).rank >= 0, "scoring runs on the MHGU core")
    R.settings.v.rules = "dmc5"; step(2); eq(R.rules, "dmc5", "back")
    R.settings.v.enabled = false; step(1)
    local sc = R.sc.scored
    new_move_hit(80)
    eq(R.sc.scored, sc, "disabled: nothing scored")
    R.settings.v.enabled = true; step(1)
    for _, f in ipairs(ui_fns) do f() end
    check(ui_calls > 20, "menu rows drawn")
    settings.touch(R.settings); step(70)
    check(saved_settings and saved_settings.rules == "dmc5", "settings saved after a quiet second")
    eq(saved_settings.hud_test, nil, "runtime key not saved")
    for _, f in ipairs(reset_fns) do f() end
    eq(#logs, 0, "no errors logged: " .. table.concat(logs, "; "))
end)

case("main: audio-reactive rings (hud_fx_audio): capture started once, spectrum + audio_level on the view, retry and stop", function()
    local fa = { state = "off", starts = 0, stops = 0, fail = true, spec_calls = 0 }
    dhw_audio = {
        capture_start = function()
            fa.starts = fa.starts + 1
            if fa.fail then fa.state = "failed: no loopback here"; return false, "no loopback here" end
            fa.state = "running"; return true
        end,
        capture_stop = function() fa.stops = fa.stops + 1; fa.state = "off" end,
        capture_state = function() return fa.state end,
        spectrum = function(t)
            fa.spec_calls = fa.spec_calls + 1
            for i = 1, 16 do t[i] = i / 16 end
            return 0.5
        end,
    }
    local v = R.settings.v
    eq(v.hud_fx_audio, true, "default on")
    check(settings.sanitize({ hud_fx_audio = false }).hud_fx_audio == false, "setting is persisted / sanitized")
    local before_logs = #logs
    step(2)
    eq(fa.starts, 1, "tried to start once")
    eq(R.core.view(R.s).spectrum, nil, "no spectrum while capture is not running")
    check(#logs == before_logs + 1 and logs[#logs]:find("no loopback here", 1, true), "failure logged once")
    step(60 * 5)
    eq(fa.starts, 1, "no retry before the delay (10 s)")
    step(60 * 6)
    eq(fa.starts, 2, "retried after 10 s"); eq(#logs, before_logs + 1, "same error not logged again")
    fa.fail = false
    step(60 * 21)
    eq(fa.starts, 3, "third try (20 s later) succeeds"); eq(fa.state, "running", "running")
    local calls = fa.spec_calls
    step(3)
    eq(fa.starts, 3, "start is not repeated while running"); eq(fa.spec_calls, calls + 3, "one spectrum call per frame")
    local view = R.core.view(R.s)
    check(type(view.spectrum) == "table" and #view.spectrum == 16, "view.spectrum is a 16-entry table")
    eq(view.spectrum[16], 1.0, "filled by dhw_audio.spectrum"); eq(view.audio_level, 0.5, "view.audio_level")
    eq(hud_last_events.view.spectrum, view.spectrum, "the HUD receives it with the view")
    local tbl = view.spectrum
    step(5)
    eq(R.core.view(R.s).spectrum, tbl, "the same table is reused every frame")
    v.hud_effects = false; step(2)
    eq(R.core.view(R.s).spectrum, nil, "rings off: no spectrum"); eq(fa.stops, 1, "capture stopped")
    v.hud_effects = true; step(2)
    eq(fa.state, "running", "setting back on: capture restarts"); check(R.core.view(R.s).spectrum ~= nil, "spectrum again")
    v.hud_fx_audio = false; step(2)
    eq(fa.stops, 2, "setting off: capture stopped"); eq(R.core.view(R.s).spectrum, nil, "no spectrum"); eq(R.core.view(R.s).audio_level, nil, "no level")
    v.hud_fx_audio = true; step(2)
    check(R.core.view(R.s).spectrum ~= nil, "setting on again: spectrum")
    -- a throwing plugin must not break the frame
    dhw_audio.spectrum = function() error("boom") end
    step(2)
    eq(R.core.view(R.s).spectrum, nil, "plugin error: view without spectrum, frame survives")
    dhw_audio.spectrum = function(t) for i = 1, 16 do t[i] = 0.25 end return 0.1 end
    -- the old plugin without capture: nothing happens
    local keep = dhw_audio
    dhw_audio = { load = function() return true end }
    step(2); eq(R.core.view(R.s).spectrum, nil, "plugin 1.0.0: no spectrum, no error")
    dhw_audio = keep
    step(2)
    for _, f in ipairs(reset_fns) do f() end
    eq(fa.state, "off", "script reset stops the capture")
    step(2)
    eq(#logs, before_logs + 1, "only the one failure was logged: " .. table.concat(logs, "; "))
end)

case("main: music (B4): the Music test plays through the main loop, stops on disable, script reset unloads everything", function()
    local mu = require("DevilHunterWilds.music")
    local logs0 = #logs
    local P = R.music
    check(P, "player exists"); eq(#P.lib.list, 1, "library found the one extracted track"); eq(P.lib.list[1].id, "nero", "its id")
    local fa = { plays = 0, stops = 0, unloaded = 0, loaded = {}, group = nil }
    local keep = dhw_audio
    dhw_audio = {
        time = function() return now_t end,
        load_stream = function(name) fa.loaded[name] = true; return true end,
        unload = function(name) fa.loaded[name] = nil; fa.unloaded = fa.unloaded + 1; return true end,
        play_at = function() fa.plays = fa.plays + 1; return fa.plays end,
        stop_at = function() fa.stops = fa.stops + 1; return true end,
        set_voice_volume = function() return true end,
        set_group_volume = function(_, v) fa.group = v end,
    }
    local v = R.settings.v
    eq(v.music_on, false, "off by default"); eq(v.music_volume, 70, "volume 70"); eq(v.music_riser, true, "riser on"); eq(v.music_theme, "random", "theme random")
    eq(#v.music_random_pool, 4, "pool: the four character themes")
    step(5)
    eq(fa.plays, 0, "nothing plays while the setting and the test are off"); eq(P.state, "off", "idle")
    mu.test_start(P)
    step(5)
    eq(P.state, "pre", "Music test: pre-combat " .. mu.status(P) .. " " .. tostring(P.want) .. tostring(P.test)); check(fa.plays >= 1, "a voice was scheduled"); eq(fa.group, 0.7, "music volume reaches the group")
    step(60 * 5)
    eq(P.state, "combat", "full combat after 4 s")
    -- the HUD test's rank drives the music when following
    R.settings.test.mode = 1; R.settings.test.rank = 5; step(2)
    eq(P.rank, 5, "follows the HUD test rank"); R.settings.test.mode = 0
    R.settings.test.mfollow = false; R.settings.test.mrank = 2; R.settings.test.mfill = 0.5; step(2)
    eq(P.rank, 2, "manual test rank"); near_p = P.p; eq(P.p, 2.5, "manual p"); R.settings.test.mfollow = true
    for _, f in ipairs(ui_fns) do f() end   -- the menu draws with the music rows
    R.settings.v.enabled = false; step(2)
    check(fa.stops >= 1, "disabling the mod fades the music out"); step(60)
    eq(P.state, "off", "off"); eq(next(fa.loaded), nil, "all streams unloaded after the fade")
    R.settings.v.enabled = true; step(2)
    mu.test_start(P); step(5)
    check(next(fa.loaded) ~= nil, "playing again")
    for _, f in ipairs(reset_fns) do f() end
    eq(next(fa.loaded), nil, "script reset unloads every stream"); eq(P.T, nil, "no track")
    -- a v1.1 plugin without the 1.2.0 calls: the feature stays off, no error
    local old = { time = function() return now_t end, load_stream = function() return true end }
    dhw_audio = old
    P.avail = nil; P.logged = {}
    mu.test_start(P); step(3)
    eq(P.state, "off", "old plugin: stays off"); eq(P.test, nil, "test cancelled")
    dhw_audio = keep
    P.avail = nil
    eq(#logs, logs0, "no new errors logged: " .. table.concat(logs, "; "))
end)

case("settings: music keys sanitize (pool is a list of ids, theme any id, volume clamped) and save", function()
    local v = settings.sanitize({ music_on = true, music_volume = 250, music_theme = "dmc3_battle_1", music_riser = false,
        music_random_pool = { "nero", "nero", 5, "bad id!", "vergil" } })
    eq(v.music_on, true); eq(v.music_volume, 200, "clamped to the 200 cap"); eq(v.music_theme, "dmc3_battle_1", "free id string"); eq(v.music_riser, false)
    eq(#v.music_random_pool, 2, "dups and junk dropped"); eq(v.music_random_pool[2], "vergil", "order kept")
    local d = settings.sanitize({ music_theme = "bad theme!", music_random_pool = "x" })
    eq(d.music_theme, "random", "bad id: default"); eq(#d.music_random_pool, 4, "bad list: default")
    local d2 = settings.sanitize(nil); d2.music_random_pool[1] = "changed"
    eq(settings.sanitize(nil).music_random_pool[1], "nero", "the default list is not shared")
    local S2 = settings.new({ load = function() return nil end, dump = function(_, t) saved = t end })
    settings.save(S2)
    eq(saved.music_volume, 70, "volume persisted"); eq(#saved.music_random_pool, 4, "pool persisted")
end)

case("game: battle_signal (pure): pre at engage, combat at a hit or after 4 s, outro at the end, a mid-fight START keeps going (hold / resume 0)", function()
    local st = {}
    eq(game.battle_signal(st, false, 0, false, 0.0, 4.0, 0, 0), nil, "no fight")
    eq(game.battle_signal(st, true, 1, false, 1.0, 4.0, 0, 0), "pre", "engage")
    eq(game.battle_signal(st, true, 1, false, 2.0, 4.0, 0, 0), nil, "still pre")
    eq(game.battle_signal(st, true, 1, true, 2.5, 4.0, 0, 0), "combat", "first hit")
    eq(game.battle_signal(st, true, 2, false, 3.0, 4.0, 0, 0), nil, "Seikret chase START: no restart")
    eq(game.battle_signal(st, false, 2, false, 9.0, 4.0, 0, 0), "outro", "end")
    eq(game.battle_signal(st, false, 2, false, 9.5, 4.0, 0, 0), nil, "once")
    eq(game.battle_signal(st, true, 3, false, 10.0, 4.0, 0, 0), "pre", "new fight")
    eq(game.battle_signal(st, true, 3, false, 14.0, 4.0, 0, 0), "combat", "4 s without a hit")
    local s2 = {}
    eq(game.battle_signal(s2, true, 7, false, 0.0, 4.0, 0, 0), "pre", "switched on mid-fight: engage at once")
end)

case("game: battle_signal: a drop shorter than the hold is ignored, a fight resuming within RESUME_S continues in combat (story fights)", function()
    local st = {}
    eq(game.battle_signal(st, true, 1, true, 0.0, 4.0), "pre", "engage")
    eq(game.battle_signal(st, true, 1, true, 0.1, 4.0), "combat", "hit")
    eq(game.battle_signal(st, false, 1, false, 5.0, 4.0), nil, "END: held")
    eq(game.battle_signal(st, false, 1, false, 6.5, 4.0), nil, "still held at 1.5 s")
    eq(game.battle_signal(st, true, 2, false, 6.6, 4.0), nil, "START again within the hold: nothing happens")
    eq(game.battle_signal(st, false, 2, false, 10.0, 4.0), nil, "END: held")
    eq(game.battle_signal(st, false, 2, false, 12.0, 4.0), "outro", "2 s later: outro")
    eq(game.battle_signal(st, true, 3, false, 20.0, 4.0), "combat", "START 8 s after the outro: resume in combat, no intro")
    eq(game.battle_signal(st, true, 3, false, 21.0, 4.0), nil, "steady")
    eq(game.battle_signal(st, false, 3, false, 30.0, 4.0), nil, "END: held")
    eq(game.battle_signal(st, false, 3, false, 32.0, 4.0), "outro", "outro")
    eq(game.battle_signal(st, true, 4, false, 60.0, 4.0), "pre", "28 s later: a new fight starts from the top")
    eq(game.battle_signal(st, true, 4, false, 64.0, 4.0), "combat", "4 s without a hit")
end)

case("game: battle_signal: a fight that ended with a kill / capture never resumes, even within RESUME_S", function()
    local st = {}
    eq(game.battle_signal(st, true, 1, true, 0.0, 4.0), "pre", "engage")
    eq(game.battle_signal(st, true, 1, true, 0.1, 4.0), "combat", "hit")
    st.no_resume = true   -- what game.music_no_resume sets while the selected monster is dead / captured
    eq(game.battle_signal(st, false, 1, false, 5.0, 4.0), nil, "END: held")
    eq(game.battle_signal(st, false, 1, false, 7.0, 4.0), "outro", "outro")
    eq(game.battle_signal(st, true, 2, false, 10.0, 4.0), "pre", "next monster 3 s later: from the top")
    eq(st.no_resume, nil, "cleared for the new fight")
end)

case("game: Wilds' battle music: hook START / END, mute with Wilds' own END action, give back with its START action", function()
    local ran = {}
    local function action(name, group, state)
        return obj({ _StateGroupId = group, _StateId = state, execute = function() ran[#ran + 1] = name end })
    end
    local function list(items) return obj({ get_elements = function() return items end }) end
    local function arr(items) return obj({ _ActionList = list(items) }) end
    local G, BATTLE, SILENCE = game.BGM_GROUP, game.BGM_BATTLE, game.BGM_SILENCE
    local is_battle = false
    local bm = obj({
        get_IsBattle = function() return is_battle end,
        _BattleActionListData = obj({ _BattleActionList = list({
            arr({ action("start_other", 111, 222), action("start_battle", G, BATTLE) }),   -- START
            arr({ action("end_battle", G, SILENCE) }),                                     -- END
        }) }),
    })
    extra_singletons["app.SoundMusicManager"] = obj({ get_BattleMusic = function() return bm end })
    local b = game.bgm
    b.bm, b.act, b.battle, b.silenced, b.reported, b.hit = nil, {}, false, false, nil, false
    -- the clock doesn't move here: no outro hold / resume window (both covered by the pure battle_signal cases)
    local hold0, resume0 = game.OUTRO_HOLD_S, game.RESUME_S
    game.OUTRO_HOLD_S, game.RESUME_S = 0, 0
    game.battle_music_silence(true)
    eq(#ran, 0, "not hooked yet: nothing")
    eq(game.music_battle(), nil, "hub: no signal")
    check(hooks["executeBattleAction"], "hooked on first use")
    hooks["executeBattleAction"]({ nil, bm, game.BGM_START })
    eq(game.music_battle(), "pre", "START -> pre")
    game.battle_music_silence(true)
    eq(ran[1], "end_battle", "Wilds' own END battle-group action mutes it"); eq(#ran, 1, "only that action")
    game.battle_music_silence(true)
    eq(#ran, 1, "once per START")
    hooks["executeBattleAction"]({ nil, bm, game.BGM_START })   -- Seikret chase
    eq(game.music_battle(), nil, "no restart")
    game.battle_music_silence(true)
    eq(#ran, 2, "muted again after the new START")
    b.hit = true
    eq(game.music_battle(), "combat", "a hit: combat")
    game.battle_music_silence(false)
    eq(ran[3], "start_battle", "turned off mid-fight: Wilds' START battle action gives it back")
    game.battle_music_silence(false)
    eq(#ran, 3, "once")
    hooks["executeBattleAction"]({ nil, bm, game.BGM_END })
    eq(game.music_battle(), "outro", "END -> outro")
    game.battle_music_silence(true)
    eq(#ran, 3, "no fight: nothing to mute")
    -- missed START (feature switched on mid-fight): the IsBattle poll finds it
    is_battle = true
    b.poll_n = 0
    game.track_battle()   -- (0.2.4) polled with every game.poll, not by music_battle
    eq(game.music_battle(), "pre", "poll: engage")
    game.battle_music_silence(true)
    eq(ran[4], "end_battle", "and mutes")
    is_battle = false
    hooks["executeBattleAction"]({ nil, bm, game.BGM_END })
    eq(game.music_battle(), "outro", "end")
    extra_singletons["app.SoundMusicManager"] = nil
    b.bm, b.act = nil, {}
    game.OUTRO_HOLD_S, game.RESUME_S = hold0, resume0
end)

case("0.2.5: a capture that always fails is given up; a slow old plugin after one try; the new plugin starts in the background", function()
    local v = R.settings.v
    local keep, clock = dhw_audio, os.clock
    local n, st, now = 0, "off", 0.0
    local function cycle() v.hud_fx_audio = false; step(2); v.hud_fx_audio = true end
    local function spectrum(t) for i = 1, 16 do t[i] = 0.5 end return 0.5 end
    -- plugin 1.2.3 and older, failing quickly
    dhw_audio = { capture_start = function() n = n + 1; st = "failed: no"; return false, "no" end,
        capture_stop = function() st = "off" end, capture_state = function() return st end, spectrum = spectrum }
    cycle(); step(60 * 60 * 12)
    eq(n, 5, "12 minutes: five tries, then given up")
    cycle(); step(2); eq(n, 6, "the setting cycled: tried again")
    -- the same, each call blocking for 5 s
    os.clock = function() return now end
    n = 0; dhw_audio.capture_start = function() n = n + 1; now = now + 5.0; return false, "did not start within 5 s" end
    cycle(); step(60 * 60 * 3); eq(n, 1, "one slow failure is enough")
    os.clock = clock
    -- plugin 1.2.4
    local begins = 0
    n = 0; st = "off"
    dhw_audio.capture_begin = function() begins = begins + 1; st = "starting"; return true end
    cycle(); step(30); eq(begins, 1, "begun once while starting"); eq(n, 0, "the blocking call isn't used")
    eq(R.core.view(R.s).spectrum, nil, "no spectrum yet")
    st = "running"; step(2); check(R.core.view(R.s).spectrum ~= nil, "running: spectrum")
    st = "failed: device gone"; step(2); eq(R.core.view(R.s).spectrum, nil, "lost: none")
    step(60 * 11); check(begins == 2 and st == "starting", "begun again after 10 s")
    st = "failed: timed out"; step(60 * 60 * 12 // 10)
    v.hud_fx_audio = false; step(2); eq(st, "off", "setting off stops it")
    v.hud_fx_audio = true
    dhw_audio = keep
    step(2)
    for i = #logs, 1, -1 do if logs[i]:find("capture failed", 1, true) then table.remove(logs, i) end end
end)

-- every text the two menus draw, as one string
local function menu_texts()
    local real, t = imgui, {}
    imgui = setmetatable({
        text = function(s) t[#t + 1] = tostring(s) end,
        tree_node = function() return true end, begin_window = function() return true end, button = function() return false end,
        checkbox = function(_, x) return false, x end, combo = function(_, x) return false, x end,
        slider_float = function(_, x) return false, x end, slider_int = function(_, x) return false, x end,
    }, { __index = function() return function() return false end end })
    for _, f in ipairs(ui_fns) do f() end
    imgui = real
    return table.concat(t, "\n")
end

case("0.2.5: the d2d plugin loaded but not drawing: logged once, said in the menu, gone when it draws again", function()
    step(5); check(not menu_texts():find("WARNING", 1, true), "drawing: no warning")
    local n = #logs
    for _ = 1, 60 * 6 do now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end end
    eq(#logs, n + 1, "one log line"); check(logs[#logs]:find("hasn't drawn", 1, true), logs[#logs])
    check(menu_texts():find("WARNING: the HUD isn't being drawn", 1, true), "in the menu")
    step(2); check(not menu_texts():find("WARNING", 1, true), "drawing again: gone")
    now_t = now_t + 40; step(1)      -- a long load: no frames at all
    check(not R.d2d_watch.stuck, "a load isn't a plugin that stopped")
    table.remove(logs)
end)

case("0.2.5: bar images missing: Wilds' bars stay, hidden view or not, and the menu says which", function()
    local S, IM = R.settings, package.loaded["DevilHunterWilds.images"]
    local total = IM.missing_total
    S.v.bars_on = true; step(5); check(FBG.hidden, "fine: Wilds' bars hidden")
    FHB.ready, FHB.broken = function() return false end, function() return true end
    IM.missing_total = function() return 482, "DevilHunterWilds\\bars\\cell\\cell_empty.png" end
    step(30); check(not FBG.hidden, "broken: Wilds' bars are back")
    local hides = FBG.hides
    step(300); eq(FBG.hides, hides, "and never hidden again")
    local t = menu_texts()
    check(t:find("482 HUD image(s) are missing", 1, true) and t:find("cell_empty.png", 1, true) and t:find("own health bars stay", 1, true), "menu: " .. t:sub(1, 300))
    FHB.ready, FHB.broken, IM.missing_total = nil, nil, total
    step(5); check(FBG.hidden, "images there: ours again")
    S.v.bars_on = false; step(5)
    FBG.hides, FBG.restores = 0, 0      -- the watchdog case below counts from here
end)

case("0.2.5: without an audio plugin the announcer's message is readable", function()
    local A = require("DevilHunterWilds.announcer")
    local a = A.new({})
    a.load = nil
    A.configure(a, "vergil", 80, true)
    check(a.err:find("DevilHunterWildsAudio.dll isn't loaded", 1, true), a.err)
    A.configure(a, "off", 80, true)
end)

case("main: no allocation in the idle frame loop", function()
    step(120)
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    step(3000)
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 20, ("3000 idle frames allocated %.1f KB (stub engine included)"):format(grown))
    print(("        (3000 idle frames: %.1f KB total, %.3f KB per frame, stubs included)"):format(grown, grown / 3000))
end)

case("bars watchdog: Wilds' bars are hidden only while ours really draw; a broken frame() gives them back", function()
    local S = R.settings
    local function frames_only(n)       -- the d2d callback never runs: no d2d plugin
        for _ = 1, n do now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end end
    end
    S.v.bars_on = true
    R.bars_drawn = 0                    -- as on a fresh start: the draw callback has never run
    frames_only(120)
    check(not FBG.hidden and FBG.hides == 0, "no d2d: Wilds' bars never hidden")
    step(3)
    check(FBG.hidden, "drawing: hidden")
    FHB.throw = true
    step(20)
    check(not FBG.hidden, "the draw keeps throwing: restored within 0.25 s")
    FHB.throw = false
    step(3)
    check(FBG.hidden, "drawing again: hidden again")
    frames_only(20)
    check(not FBG.hidden, "the d2d callback stopped: restored")
    step(3)
    check(FBG.hidden, "hidden again")
    -- 500 fps with d2d capped at 60 redraws a second (a draw every 8th frame): stays hidden, no flicker
    local restores = FBG.restores
    for i = 1, 400 do
        now_t = now_t + 1 / 500
        for _, f in ipairs(frame_fns) do f() end
        if i % 8 == 0 then for _, f in ipairs(draw_fns) do f() end end
    end
    check(FBG.hidden and FBG.restores == restores, "high fps, capped d2d: hidden throughout")
    local settings_mod = package.loaded["DevilHunterWilds.settings"]
    local tick = settings_mod.tick
    settings_mod.tick = function() error("frame broke") end
    step(1)
    settings_mod.tick = tick
    check(not FBG.hidden, "frame() threw: Wilds' bars back at once")
    eq(R.bars.view.visible, false, "frame() threw: our frozen bars blanked")
    S.v.bars_on = false
    step(3)
    check(not FBG.hidden, "off: not hidden")
end)

case("hud_full_rate: lifts the d2d plugin's redraw limit every frame while on, leaves it alone when off", function()
    local S = R.settings
    local rates = {}
    -- the fake d2d: its script's slider value (cfg) is re-applied in every draw; our setter writes the live rate
    local D = { cfg = 60, live = 60 }
    local function frames(n)
        for _ = 1, n do
            now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end
            D.live = D.cfg                       -- the d2d script's draw puts its own value back
        end
    end
    d2d.detail = { set_max_updaterate = function(r) rates[#rates + 1] = r; D.live = r end,
        get_max_updaterate = function() return D.live end }
    S.v.hud_full_rate = true
    local q0 = game.in_quest
    game.in_quest = false
    frames(3)
    eq(#rates, 0, "hub (no quest, no rank, no DT): never lifted (2026-12-16, hub fps report)")
    game.in_quest = true
    frames(3)
    eq(#rates, 3, "default 60: lifted once per frame"); eq(rates[3], 1000, "to 1000 (every frame)")
    D.cfg, D.live = 240, 240; frames(3)        -- (the slider moved; the d2d draw applied it)
    eq(#rates, 3, "the player raised it to 240: left alone"); eq(R.d2d_rate, 240, "the player's value is read live")
    D.cfg, D.live = 30, 30; frames(3)
    eq(#rates, 3, "the player lowered it to 30: left alone")
    D.cfg, D.live = 60, 60; frames(2)
    eq(#rates, 5, "back at the default: lifted again")
    S.v.hud_full_rate = false
    frames(3)
    eq(#rates, 5, "off: never set")
    d2d.detail = { set_max_updaterate = function() error("old d2d build") end, get_max_updaterate = function() return 60 end }
    S.v.hud_full_rate = true
    for _ = 1, 2 do now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end end
    d2d.detail = nil
    for _ = 1, 2 do now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end end
    check(true, "a throwing or missing setter is harmless")
    game.in_quest = q0
end)

case("party bars watchdog: Wilds' gauges are hidden only while ours draw; setting off, a failure and a broken frame() give them back", function()
    local S = R.settings
    local function frames_only(n)
        for _ = 1, n do now_t = now_t + 1 / 60; for _, f in ipairs(frame_fns) do f() end end
    end
    S.v.bars_on = false
    S.v.party_bars_on = true
    R.party_drawn = 0
    FPG.hidden, FPG.hides, FPG.restores = false, 0, 0
    frames_only(120)
    check(not FPG.hidden and FPG.hides == 0, "no d2d: Wilds' party gauges never hidden")
    step(3)
    check(FPG.hidden, "drawing: hidden")
    check(R.party[1].view.visible, "the party model shows the row")
    local d0 = FHB.party_draws
    step(2)
    check(FHB.party_draws > d0, "the d2d callback draws the party bars")
    FHB.party_throw = true
    step(20)
    check(not FPG.hidden, "the party draw keeps throwing: restored within 0.25 s")
    FHB.party_throw = false
    step(3)
    check(FPG.hidden, "drawing again: hidden again")
    frames_only(20)
    check(not FPG.hidden, "the d2d callback stopped: restored")
    step(3)
    check(FPG.hidden, "hidden again")
    -- a hunter swapped in the same row: the model forgets the jump (no chunk, no flash)
    check(R.party[1].have_prev, "tracking the row")
    FPG.key, FPG.hp = 7777, 30.0           -- another hunter with much less health appears in the row
    frames_only(1)
    eq(R.party_input[1].key, 7777, "the key arrived")
    check(R.party[1].have_prev, "tracking again right after the reset")
    check(not R.party[1].view.chunk_on, "no damage chunk from the swap")
    FPG.hp = 10.0                          -- the same hunter really takes a hit
    frames_only(1)
    check(R.party[1].view.chunk_on, "a real hit on the same hunter still makes its chunk")
    FPG.hp = 80.0
    -- settings off: gauges back at once, the bars fade and the draw stops counting hits
    S.v.party_bars_on = false
    step(1)
    check(not FPG.hidden, "setting off: Wilds' gauges back at once")
    for _ = 1, 30 do step(1) end
    check(not R.party[1].view.visible, "setting off: our bars faded out")
    S.v.party_bars_on = true
    step(3)
    check(FPG.hidden, "on again: hidden again")
    -- a broken frame() gives them back and blanks the views
    local settings_mod = package.loaded["DevilHunterWilds.settings"]
    local tick2 = settings_mod.tick
    settings_mod.tick = function() error("frame broke") end
    step(1)
    settings_mod.tick = tick2
    check(not FPG.hidden, "frame() threw: Wilds' gauges back at once")
    eq(R.party[1].view.visible, false, "frame() threw: our frozen party bars blanked")
    -- the feature failing (repeated read failures) restores and logs once
    step(3)
    FPG.failed = true
    FPG.read = function(rows) for i = 1, 4 do rows[i].ok = false end end
    local nlogs = #logs
    step(5)
    check(not FPG.hidden, "failed feature: gauges stay Wilds'")
    eq(#logs, nlogs + 1, "failure logged once")
    S.v.party_bars_on = false
    S.v.bars_on = false
end)

case("main: Devil Trigger: key press, gauge cost and drain, sounds, ends on cart / quest / hunter / disabled, hidden with the HUD", function()
    local S = R.settings
    local key_down, ui_open = false, false
    reframework = { is_key_down = function(_, vk) return key_down and vk == 0x41 end, is_drawing_ui = function() return ui_open end }
    S.v.bars_on = false
    S.v.dt_on, S.v.dt_key, S.v.dt_pad_combo, S.v.dt_sound_set, S.v.hud_show = true, 0x41, 0, "vergil", true
    step(2)
    local played0 = #audio.played
    local function played_last() if #audio.played == played0 then return nil end return audio.played[#audio.played] end
    R.s.mp = 20.0; step(1)
    key_down = true; step(1); key_down = false; step(1)
    check(not R.dt.on, "below 3 bars: no DT")
    eq(R.dt_view.t_empty > 0, true, "the empty event reached the view")
    eq(played_last(), nil, "no sound for an empty press (DMC5 has none)")
    R.s.mp = 60.0; step(2)
    eq(R.dt_view.visible, true, "gauge visible with the HUD on")
    key_down = true; step(1); key_down = false
    check(R.dt.on, "3+ bars: on"); check(math.abs(R.s.mp - 45.0) < 0.5, "cost 15 (got " .. R.s.mp .. ")")
    eq(played_last(), "dhw/dt/vergil/on.flac", "on cue")
    check(R.dt_view.on and R.dt_view.t_on > 0, "view says on")
    eq(game.key_block.vk, 0x41, "DT on: the key is blocked from the game")
    local g0 = R.s.mp
    step(60)
    check(R.dt.on and R.s.mp < g0 - 4.0 and R.s.mp > g0 - 6.5, "drains about 5 per second (" .. g0 .. " -> " .. R.s.mp .. ")")
    ui_open = true; key_down = true; step(1); key_down = false; ui_open = false; step(1)
    check(R.dt.on, "no press while the REFramework menu is open")
    -- cart ends it and keeps the gauge
    local mp = R.s.mp
    -- after 0.2.1: a cart doesn't re-engage the music at once (it restarted from the intro during the cart animation);
    -- it remembers the cart, and the music may come back once the hunter is alive again and CART_REENGAGE_S have passed
    act(9, 1, "app.PlayerCommonAction.cDieFront"); step(2)
    check(not R.dt.on, "cart ends DT"); eq(R.dt.last_end, "cart", "cause cart")
    check(game.bgm.cart_t ~= nil, "cart: remembered for the re-engage check")
    check(R.s.mp > 0, "the gauge is kept through a cart"); act(3, 9, "app.Wp03Action.cSlash1"); step(2)
    step(240)   -- alive again and past CART_REENGAGE_S (music off here: nothing to re-engage)
    eq(game.bgm.cart_t, nil, "the cart check is done once the hunter is back")
    -- the cooldown, then on again; quest edge ends it silently
    step(70)
    R.s.mp = 80.0; key_down = true; step(1); key_down = false; check(R.dt.on, "on again after the cooldown")
    local n = #audio.played
    playing = true; step(16)
    check(not R.dt.on, "quest start ends DT"); eq(R.dt.last_end, "quest", "cause quest")
    eq(#audio.played, n, "no off sound for a scene change")
    eq(game.in_quest, true, "in a quest")
    playing = false; step(80)
    eq(game.in_quest, false, "a quest left without the end screen: in_quest false (0.2.1)")
    -- the master hunter object changes
    R.s.mp = 80.0; step(1); key_down = true; step(1); key_down = false; check(R.dt.on, "on")
    game.addr = "another hunter"; step(1)
    check(not R.dt.on, "hunter change ends DT"); eq(R.dt.last_end, "hunter", "cause hunter")
    step(80)
    -- press again ends it with the off sound; the setting ends it ("disabled")
    R.s.mp = 80.0; step(1); key_down = true; step(1); key_down = false; check(R.dt.on, "on")
    step(1); key_down = true; step(1); key_down = false
    check(not R.dt.on, "second press ends"); eq(R.dt.last_end, "press", "cause press")
    eq(played_last(), "dhw/dt/vergil/off.flac", "off cue")
    step(80)
    R.s.mp = 80.0; step(1); key_down = true; step(1); key_down = false; check(R.dt.on, "on")
    game.pad_block.combo = 2048 | 64   -- 0.2.1: a combo / key left blocked must be released when DT goes off
    S.v.dt_on = false; step(1)
    check(not R.dt.on, "setting off ends DT"); eq(R.dt.last_end, "disabled", "cause disabled"); eq(R.dt_view.visible, false, "gauge hidden")
    eq(game.pad_block.combo, 0, "DT off: the pad combo is no longer blocked (0.2.1)")
    eq(game.key_block.vk, 0, "DT off: the key is no longer blocked (0.2.1)")
    S.v.dt_on = true; step(80)
    R.s.mp = 80.0; step(1); key_down = true; step(1); key_down = false; check(R.dt.on, "on")
    eq(game.key_block.vk, 0x41, "DT on again: blocked again")
    check(game.active == true, "the mod is enabled: the hit hooks are active (0.2.1)")
    S.v.enabled = false; step(1)
    check(not R.dt.on, "mod off ends DT"); eq(game.key_block.vk, 0, "mod off: the key is released too (0.2.1)")
    eq(game.active, false, "mod off: the hit hooks are told to do nothing (0.2.1)")
    local hits0, taken0 = game.stats.hits, game.stats.taken
    hit(80, 4242); taken(); step(1)
    eq(game.stats.hits, hits0, "mod off: the hit hook returns at once"); eq(game.stats.taken, taken0, "mod off: the damage hook too")
    S.v.enabled = true; step(2)
    eq(game.active, true, "mod back on: hooks active")
    -- (0.2.4) hud_show off hides the rank letter only; the HUD callbacks draw the gauge while it is visible
    S.v.hud_show = false; step(2)
    eq(R.dt_view.visible, true, "hud_show off: the gauge stays")
    S.v.hud_show = true; step(2)
    check(R.dt_view.visible, "back"); check(FHD.draws > 0, "the drawing module was called"); eq(FHD.view, R.dt_view, "with the view")
    -- no master hunter (title screen, 2026-12-15 in game): no gauge
    local gc = master_info.get_Character
    master_info.get_Character = function() return nil end
    step(200)
    eq(R.dt_view.visible, false, "no hunter: no gauge")
    master_info.get_Character = gc
    step(200)
    check(R.dt_view.visible, "hunter back: gauge back")
    check(#audio.played > played0, "sounds played")
    -- the binding capture through the menu: the key lands in the settings
    S.v.dt_key = 0
    local ui = nil
    for _, f in ipairs(ui_fns) do f() end
    R.dt_input.cap = nil
    local DI = require("DevilHunterWilds.dt_input")
    DI.start_capture(R.dt_input, "key", now_t)
    key_down = true; step(2); key_down = false; step(2)
    eq(S.v.dt_key, 0x41, "captured key stored")
    reframework = nil
    S.v.dt_key = 0
    step(2)
end)

-- the HUD modules are fakes here: stand-in sets (one image each) so the wants can be read and the loads / frees watched
-- (the real modules have images_test.lua)
local IMG_SETS = { "style_fx", "style_halo_pink", "bars", "bars_glass", "boss", "dt_gauge", "dt_ready_break" }
for r = 1, 7 do
    IMG_SETS[#IMG_SETS + 1] = "style_r" .. r
    IMG_SETS[#IMG_SETS + 1] = "style_dis_r" .. r
    IMG_SETS[#IMG_SETS + 1] = "style_rankup_r" .. r
end
-- (step 3) the DT outline and lightning per bar count
local function dt_pos(n) return ("dt_possible_n%02d"):format(n) end
local function dt_lt(b) return ("dt_lightning_n%02d"):format(b) end
for n = 3, 10 do IMG_SETS[#IMG_SETS + 1] = dt_pos(n) end
for b = 1, 10 do IMG_SETS[#IMG_SETS + 1] = dt_lt(b) end
-- which outline (3..10) / strip (1..10) sets are wanted, as a list ("3,4" / "") (step 3)
local function wanted_counts(IM, name, lo)
    local s = {}
    for n = lo, 10 do if IM.wanted(name(n)) then s[#s + 1] = tostring(n) end end
    return table.concat(s, ",")
end
local function stand_in_sets(IM)
    for _, n in ipairs(IMG_SETS) do
        if not IM.get(n) then IM.set(n, function() return { n .. "/1.png" } end, function() end) end
    end
end
-- which of style_r1..7 / style_dis_r1..7 / style_rankup_r1..7 are wanted, as a string of ranks ("234")
local function wanted_ranks(IM, prefix)
    local s = ""
    for r = 1, 7 do if IM.wanted(prefix .. r) then s = s .. r end end
    return s
end

case("image sets (0.2.2): the hub wants no rank-HUD art, a quest or a fight does; settings and the mod off want nothing", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local S = R.settings
    S.v.images_keep = false                         -- (0.2.3) the 0.2.2 cases read 0.2.2's behaviour: images_keep has its own cases
    local q0, b0 = game.in_quest, game.bgm.battle
    R.rules = nil                                   -- a fresh core: no rank left over from the cases above
    game.in_quest, game.bgm.battle = false, false
    step(3)
    eq(wanted_ranks(IM, "style_r"), "", "hub: no rank letters")
    eq(IM.wanted("style_fx"), false, "hub: no rank effects")
    eq(IM.wanted("boss"), false, "hub: no monster bar")
    eq(IM.wanted("bars"), false, "bars off (this file's setting): no bar art")
    game.in_quest = true; step(2)
    eq(wanted_ranks(IM, "style_r"), "12", "quest: D (and C) are wanted (loaded before the first rank)")
    eq(IM.wanted("style_fx"), true, "quest: the effects too")
    eq(IM.wanted("style_halo_pink"), false, "the caution halo is off by default: its art isn't wanted")
    S.v.hud_caution_halo = true; step(1)
    eq(IM.wanted("style_halo_pink"), true, "caution halo on: wanted"); S.v.hud_caution_halo = false
    S.v.hud_effects = false; step(1)
    eq(IM.wanted("style_fx"), false, "effects off: not wanted"); S.v.hud_effects = true
    S.v.hud_show = false; step(1)
    eq(wanted_ranks(IM, "style_r"), "", "the rank hidden: not wanted"); S.v.hud_show = true
    game.in_quest, game.bgm.battle = false, true; step(1)
    eq(wanted_ranks(IM, "style_r"), "12", "a fight outside a quest (Wilds' battle music) wants them too")
    game.bgm.battle = false; step(1)
    eq(wanted_ranks(IM, "style_r"), "", "back to the hub")
    S.v.bars_on = true; step(3)
    eq(IM.wanted("bars"), true, "bars on and Wilds would show its bars: the bar art stays, hub or not")
    S.v.bars_glass = true; step(1)
    eq(IM.wanted("bars_glass"), true, "the glass with its setting"); S.v.bars_glass = false
    S.v.bars_on = false
    -- the DT gauge: its art while it shows, the effects from 2 bars on
    step(1)
    check(R.dt_view.visible, "the DT gauge shows (hub or not)")
    eq(IM.wanted("dt_gauge"), true, "so its art is wanted")
    R.s.mp = 25.0; step(1)
    check(IM.wanted(dt_pos(3)) and IM.wanted("dt_ready_break") and IM.wanted(dt_lt(2)), "2.5 bars: the effects preload")
    R.s.mp = 5.0; step(1)
    check(wanted_counts(IM, dt_pos, 3) == "" and wanted_counts(IM, dt_lt, 1) == "", "half a bar: not wanted")
    S.v.dt_on = false; step(1)
    eq(IM.wanted("dt_gauge"), false, "Devil Trigger off: no gauge art"); S.v.dt_on = true
    game.in_quest = true
    S.v.enabled = false; step(2)
    for _, n in ipairs(IMG_SETS) do
        eq(IM.wanted(n), false, "mod off: " .. n .. " not wanted")
    end
    S.v.enabled = true
    game.in_quest, game.bgm.battle = q0, b0
    step(2)
end)

-- the rank the core shows, held still: a frozen gauge (guard) so nothing drains, decays or counts down
local function hold_rank(r, fill)
    local s = R.s
    s.rank, s.gauge, s.guard_left, s.caution_on, s.caution_t = r, (fill or 0.5) * 1000, 1e6, false, 0.0
end

case("image sets (0.2.2 step 2): per rank: the current rank (urgent), r - 1, r + 1, a hit's landing rank; caution -> its dissolve; the next rank's landing art", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local S = R.settings
    local q0 = game.in_quest
    R.rules = nil; step(1)                          -- a fresh core
    game.in_quest = true
    hold_rank(0); step(1)
    eq(wanted_ranks(IM, "style_r"), "12", "rank 0: D for the first hits, and C")
    check(IM.urgent("style_r1") and not IM.urgent("style_r2"), "D is urgent, C is not")
    eq(wanted_ranks(IM, "style_dis_r"), "", "no caution: no dissolve")
    eq(wanted_ranks(IM, "style_rankup_r"), "2", "the next rank's landing art (C has none on disk: its chain just ends)")
    hold_rank(1); step(1)
    eq(wanted_ranks(IM, "style_r"), "12", "D: D and C (a hit at D lands on nothing)")
    hold_rank(2); step(1)
    eq(wanted_ranks(IM, "style_r"), "123", "C: B, C, D")
    hold_rank(3); step(1)
    eq(wanted_ranks(IM, "style_r"), "1234", "B: A, B, C and D (a hit takes two ranks)")
    check(IM.urgent("style_r3") and not IM.urgent("style_r1") and not IM.urgent("style_r4"), "only the current rank is urgent")
    eq(wanted_ranks(IM, "style_rankup_r"), "4", "B: A's landing art preloads")
    hold_rank(4); step(1)
    eq(wanted_ranks(IM, "style_r"), "2345", "A: S, A, B, C")
    hold_rank(5); step(1)
    eq(wanted_ranks(IM, "style_r"), "3456", "S: SS, S, A, and B (a hit at S lands on B)")
    hold_rank(6); step(1)
    eq(wanted_ranks(IM, "style_r"), "3567", "SS: SSS, SS, S, and B (the hit cap), not A")
    eq(wanted_ranks(IM, "style_rankup_r"), "7", "SS: SSS's landing art")
    hold_rank(7); step(1)
    eq(wanted_ranks(IM, "style_r"), "367", "SSS: SSS, SS, B")
    eq(wanted_ranks(IM, "style_rankup_r"), "", "SSS: nothing above")
    -- caution: an empty gauge at S starts the countdown; the current rank's dissolve is wanted, urgent
    R.s.rank, R.s.gauge, R.s.guard_left = 5, 0.0, 0.0; step(1)
    check(R.s.caution_on, "(the countdown runs)")
    eq(wanted_ranks(IM, "style_dis_r"), "5", "caution at S: S's dissolve")
    check(IM.urgent("style_dis_r5"), "the dissolve is urgent")
    hold_rank(5); step(1)
    eq(wanted_ranks(IM, "style_dis_r"), "", "the gauge refilled: no dissolve wanted (the loaded one stays for its grace)")
    -- effects off: no landing art (and no style_fx)
    S.v.hud_effects = false; step(1)
    eq(wanted_ranks(IM, "style_rankup_r"), "", "effects off: no landing art")
    eq(IM.wanted("style_fx"), false, "effects off: no style_fx")
    S.v.hud_effects = true
    -- the HUD test's forced rank decides (in the hub too)
    hold_rank(0); game.in_quest = false
    S.test.mode, S.test.rank = 1, 6; step(1)
    eq(wanted_ranks(IM, "style_r"), "3567", "HUD test at SS: the sets around SS")
    check(IM.urgent("style_r6"), "the forced rank is urgent")
    S.test.mode = 0; step(1)
    eq(wanted_ranks(IM, "style_r"), "", "test off in the hub: nothing")
    -- priorities: bars, DT gauge, monster bar, ranks, dissolve, effects, landing art, DT effects, the rest
    eq(IM.prio("bars"), 1, "bars 1"); eq(IM.prio("dt_gauge"), 2, "DT gauge 2"); eq(IM.prio("boss"), 3, "monster bar 3")
    eq(IM.prio("style_r1"), 4, "ranks 4"); eq(IM.prio("style_dis_r1"), 6, "dissolve 6"); eq(IM.prio("style_fx"), 7, "fx 7")
    eq(IM.prio("style_rankup_r4"), 8, "landing art 8"); eq(IM.prio(dt_lt(2)), 9, "DT effects 9")
    eq(IM.prio("bars_glass"), 10, "the rest 10")
    game.in_quest = q0
    step(2)
end)

case("image sets (0.2.2 step 2): a fight's sets load in the d2d draw and are freed back in the hub after the grace", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local q0 = game.in_quest
    local made = 0
    d2d.Image = { new = function(p) made = made + 1; return { path = p } end }   -- (this stub engine had no image API)
    game.in_quest = true
    hold_rank(4); step(2)
    check(IM.ready("style_r4") and IM.ready("style_r3") and IM.ready("style_r5") and IM.ready("style_r2"), "A's sets loaded")
    check(not IM.ready("style_r7") and not IM.ready("style_r1"), "SSS and D not loaded")
    check(made > 0, "(created in the draw)")
    hold_rank(0); game.in_quest = false; step(2)
    check(IM.ready("style_r4"), "back in the hub: still held during the grace")
    step(math.ceil(IM.FREE_AFTER_S * 60) + 2)
    for r = 1, 7 do check(not IM.ready("style_r" .. r), "freed after the grace: style_r" .. r) end
    check(not IM.ready("style_fx") and not IM.ready("boss"), "the effects and the monster bar too")
    d2d.Image = nil
    game.in_quest = q0
    step(2)
end)

-- 0.2.2 step 3 (2026-12-16)
case("image sets (0.2.2 step 3): the DT outline and strip per bar count (now, next, the trigger's strip); 10 s grace for per-rank / per-bar sets", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local S = R.settings
    local q0 = game.in_quest
    S.v.dt_on, S.v.hud_show = true, true
    R.dt.on = false
    local function at(mp) R.s.mp = mp; step(1) end
    at(15.0)
    check(R.dt_view.visible, "(the gauge shows)")
    eq(wanted_counts(IM, dt_pos, 3), "", "1.5 bars: no outline"); eq(wanted_counts(IM, dt_lt, 1), "", "no strip")
    at(25.0)
    eq(wanted_counts(IM, dt_pos, 3), "3,4", "2.5 bars: outlines 3 and 4 preload (2 ahead since the pop-in report)")
    check(not IM.urgent(dt_pos(3)), "not drawn yet: not urgent")
    check(not IM.urgent(dt_lt(2)), "DT cannot trigger yet: its strip is not urgent")
    eq(wanted_counts(IM, dt_lt, 1), "2", "a trigger at 3 bars pays 1.5: the 2-bar strip")
    at(30.0)
    eq(wanted_counts(IM, dt_pos, 3), "3,4,5", "3 bars: outline 3 (drawn), 4 and 5 (the gauge only fills while off)")
    eq(IM.prio(dt_pos(4)), 5, "the next outline loads right after the ranks"); eq(IM.prio(dt_pos(5)), 9, "two ahead: 9")
    check(IM.urgent(dt_lt(2)), "DT can trigger: its strip is urgent")
    check(IM.urgent(dt_pos(3)) and not IM.urgent(dt_pos(4)), "the drawn one is urgent")
    eq(wanted_counts(IM, dt_lt, 1), "2", "trigger now: 1.5 bars left, the 2-bar strip")
    at(37.0); eq(wanted_counts(IM, dt_lt, 1), "3", "3.7 bars: a trigger leaves 2.2: the 3-bar strip")
    at(64.0)
    eq(wanted_counts(IM, dt_pos, 3), "6,7,8", "6.4 bars: outlines 6, 7 and 8"); eq(wanted_counts(IM, dt_lt, 1), "5", "strip 5 (4.9 left)")
    at(100.0)
    eq(wanted_counts(IM, dt_pos, 3), "10", "full: outline 10 only"); eq(wanted_counts(IM, dt_lt, 1), "9", "strip 9 (8.5 left)")
    -- DT on: the strip drawn now (urgent) and the next one down; no outline
    R.dt.on = true
    at(64.0)
    eq(wanted_counts(IM, dt_lt, 1), "6,7", "on at 6.4 bars: strip 7 (drawn) and 6 (it drains)")
    check(IM.urgent(dt_lt(7)) and not IM.urgent(dt_lt(6)), "the drawn strip is urgent")
    eq(wanted_counts(IM, dt_pos, 3), "", "on: no outline")
    at(59.0); eq(wanted_counts(IM, dt_lt, 1), "5,6", "5.9 bars: strips 6 and 5")
    at(5.0); eq(wanted_counts(IM, dt_lt, 1), "1", "half a bar: the 1-bar strip only")
    check(IM.wanted("dt_gauge") and not IM.wanted("dt_ready_break"), "the gauge stays; ready / break only from 2 bars (as before)")
    R.dt.on = false
    -- free delays: 4 s for the strips, 10 s for the per-rank sets and outlines, 30 s for the rest
    eq(IM.free_after(dt_lt(1)), 4.0, "4 s: the lightning strips")
    for _, n in ipairs({ dt_pos(3), "style_r1", "style_dis_r1", "style_rankup_r4" }) do
        eq(IM.free_after(n), 10.0, "10 s: " .. n)
    end
    for _, n in ipairs({ "dt_gauge", "dt_ready_break", "style_fx", "bars", "boss" }) do
        eq(IM.free_after(n), 30.0, "30 s: " .. n)
    end
    -- a rank left behind is freed 10 s later (a climb from A to SSS: B stays wanted as a hit's landing rank)
    d2d.Image = { new = function(p) return { path = p } end }
    game.in_quest = true
    hold_rank(4); step(2)
    check(IM.ready("style_r4") and IM.ready("style_r5") and IM.ready("style_r2"), "A's sets loaded")
    hold_rank(7); step(2)
    eq(wanted_ranks(IM, "style_r"), "367", "SSS")
    step(9 * 60)
    check(IM.ready("style_r4") and IM.ready("style_r2"), "A and C 9 s after: still held")
    step(60 + 2)
    -- (0.2.3) images_keep is off in the 0.2.2 cases (set in the first one), so this is still 0.2.2's behaviour
    check(not IM.ready("style_r4") and not IM.ready("style_r5") and not IM.ready("style_r2"), "10 s after: A, S, C freed")
    check(IM.ready("style_r7") and IM.ready("style_r3") and IM.ready("style_fx"), "the wanted ones stay")
    -- (0.2.3) the same climb with images_keep on: in a quest nothing is freed; back in the hub the delays start
    S.v.images_keep = true
    hold_rank(4); step(2)
    for _ = 1, 400 do step(1) end
    check(IM.ready("style_r4") and IM.ready("style_r5") and IM.ready("style_r2"), "keep: A's sets loaded")
    hold_rank(7); step(2)
    step(10 * 60 + 2)
    check(IM.ready("style_r4") and IM.ready("style_r5") and IM.ready("style_r2"), "keep: 10 s after, in a quest: held")
    hold_rank(0); game.in_quest = false; R.s.mp = 0.0
    game.in_hub = true                              -- (0.2.3) "the hub" is stage 502 now, not "no quest": the delays start only there
    step(1)                                         -- hold off: the delays start here
    step(9 * 60)
    check(IM.ready("style_r4"), "keep: back in the hub, 9 s: still held")
    step(60 + 2)
    check(not IM.ready("style_r4") and not IM.ready("style_r5") and not IM.ready("style_r2"), "keep: 10 s after the hold ended: A, S, C freed")
    S.v.images_keep = false
    game.in_hub = false
    step(math.ceil(IM.FREE_AFTER_S * 60) + 2)
    d2d.Image = nil
    game.in_quest = q0
    step(2)
end)

-- 0.2.3 (2026-12-16, docs\spec-0.2.3-images.md)
case("image sets (0.2.3): the preload in a quest's calm window, hold in a quest or a fight, no free at a quest start", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local S = R.settings
    local q0, b0 = game.in_quest, game.bgm.battle
    local opts = { "hud_show", "hud_effects", "hud_caution_halo", "bars_on", "bars_glass", "boss_on", "dt_on" }
    local o0 = {}
    for _, k in ipairs(opts) do o0[k] = S.v[k] end
    local function all_on() for _, k in ipairs(opts) do S.v[k] = true end end
    local function snap()
        local w, u = {}, {}
        for _, n in ipairs(IMG_SETS) do w[n], u[n] = IM.wanted(n), IM.urgent(n) end
        return w, u
    end
    R.rules = nil; step(1)
    all_on(); S.v.images_keep = false
    game.in_quest, game.bgm.battle = true, false
    hold_rank(0); R.s.mp = 0.0; step(2)
    local w_off, u_off = snap()
    eq(wanted_ranks(IM, "style_r"), "12", "keep off: exactly 0.2.2's wants")
    eq(wanted_ranks(IM, "style_rankup_r"), "2", "keep off: 0.2.2's landing art")
    eq(IM.hold, false, "keep off: no hold, even in a quest (0.2.2)")
    -- keep on: hold, and every set the settings draw in a fight is preloaded, none urgent because of it
    S.v.images_keep = true; step(2)
    eq(IM.hold, true, "keep on, in a quest: hold")
    local w_on, u_on = snap()
    for _, n in ipairs(IMG_SETS) do
        eq(w_on[n], true, "preload: wanted: " .. n)
        eq(u_on[n], u_off[n], "preload: urgency unchanged: " .. n)
    end
    check(IM.urgent("style_r1") and not IM.urgent("style_r2") and not IM.urgent("style_dis_r1"), "(only today's urgent ones)")
    -- each setting takes its sets out of the preload
    local function without(key, sets)
        S.v[key] = false; step(2)
        for _, n in ipairs(sets) do eq(IM.wanted(n), false, key .. " off: not preloaded: " .. n) end
        check(IM.wanted("style_r7") or key == "hud_show", key .. " off: the rest still preloads")
        S.v[key] = true
    end
    local rankup = {}
    for r = 1, 7 do rankup[r] = "style_rankup_r" .. r end
    rankup[#rankup + 1] = "style_fx"; rankup[#rankup + 1] = "style_halo_pink"
    without("hud_effects", rankup)
    without("bars_glass", { "bars_glass" })
    without("boss_on", { "boss" })
    without("hud_caution_halo", { "style_halo_pink" })
    local dts = { "dt_gauge", "dt_ready_break" }
    for n = 3, 10 do dts[#dts + 1] = dt_pos(n) end
    for b = 1, 10 do dts[#dts + 1] = dt_lt(b) end
    without("dt_on", dts)
    S.v.bars_on = false; step(2)
    eq(IM.wanted("bars"), false, "bars_on off: no bars"); eq(IM.wanted("bars_glass"), false, "nor their glass")
    S.v.bars_on = true
    S.v.hud_show = false; step(2)
    eq(wanted_ranks(IM, "style_r") .. wanted_ranks(IM, "style_dis_r") .. wanted_ranks(IM, "style_rankup_r"), "", "hud_show off: no rank art")
    eq(IM.wanted("style_fx"), false, "hud_show off: no style_fx")
    S.v.hud_show = true
    -- the HUD test is a fight, not a calm window
    S.test.mode, S.test.rank = 1, 2; step(2)
    eq(wanted_ranks(IM, "style_r"), "123", "HUD test: today's wants, no preload")
    S.test.mode = 0; step(2)
    -- a battle starts: the preload stops wanting, hold keeps what was loaded
    local made = 0
    d2d.Image = { new = function(p) made = made + 1; return { path = p } end }
    for _ = 1, 600 do step(1) end                   -- the calm window: everything loads in the background
    for _, n in ipairs(IMG_SETS) do check(IM.ready(n), "preloaded and loaded: " .. n) end
    local frees = IM.frees
    game.bgm.battle = true; hold_rank(3); step(2)
    eq(wanted_ranks(IM, "style_r"), "1234", "battle: today's wants only (B: A, B, C, D)")
    eq(IM.wanted("dt_lightning_n10"), false, "battle: the preload stops")
    eq(IM.hold, true, "battle: hold")
    step(60 * 120)
    check(IM.ready("style_r7") and IM.ready(dt_pos(10)) and IM.ready("bars_glass"), "nothing is freed in the fight, however long")
    eq(IM.frees, frees, "no free batch (no full GC)")
    -- a quest that starts while battle music is on (a field quest): hold from before it, nothing preloads, no free
    game.in_quest = false; step(2)
    eq(IM.hold, true, "the fight before the quest: hold")
    game.in_quest = true; step(2)
    eq(IM.hold, true, "the quest starts in the fight: hold")
    eq(wanted_ranks(IM, "style_r"), "1234", "no preload in a field quest")
    step(60 * 120)
    eq(IM.frees, frees, "no free at the quest start")
    -- a quest at rank > 0 (no battle music): no preload either
    game.bgm.battle = false; hold_rank(2); step(2)
    eq(wanted_ranks(IM, "style_r"), "123", "rank > 0: no preload")
    eq(IM.hold, true, "rank > 0: hold")
    -- quest over, no fight, back in the hub ((0.2.3) set explicitly: "the hub" is stage 502): hold off, the sets go after their delays
    hold_rank(0); game.in_quest = false; game.in_hub = true; R.s.mp = 0.0; step(2)
    eq(IM.hold, false, "quest over, no fight: no hold")
    step(math.ceil(IM.FREE_AFTER_S * 60) + 2)
    check(not IM.ready("style_r7") and not IM.ready("style_fx") and not IM.ready("boss") and not IM.ready(dt_pos(10)),
        "freed after their delays in the hub")
    -- the mod disabled: no hold, nothing wanted (even in a quest)
    game.in_quest = true; game.in_hub = false; step(2)
    eq(IM.hold, true, "(a new quest: hold)")
    S.v.enabled = false; step(2)
    eq(IM.hold, false, "mod off: no hold")
    for _, n in ipairs(IMG_SETS) do eq(IM.wanted(n), false, "mod off: " .. n .. " not wanted") end
    S.v.enabled = true
    d2d.Image = nil
    for _, k in ipairs(opts) do S.v[k] = o0[k] end
    S.v.images_keep = true
    game.in_quest, game.bgm.battle = q0, b0
    game.in_hub = false
    step(2)
end)

-- 0.2.3 (2026-12-16): the stage and the field (docs\spec-0.2.3-images.md, part 2)
case("game.lua (0.2.3): the stage is polled at most once a second; 502 = the hub; a failing call keeps the last values", function()
    local stage, fails, calls = 502, false, 0
    extra_singletons["app.MasterFieldManager"] = obj({ get_CurrentStageNumber = function()
        calls = calls + 1
        if fails then error("no stage") end
        return stage
    end })
    now_t = now_t + 5.0; step(1)
    eq(game.stage, 502, "stage read"); eq(game.in_hub, true, "502: the hub")
    local c1 = calls
    stage = 100; step(30)
    eq(calls, c1, "polled at most once a second"); eq(game.stage, 502, "no new read within the second")
    step(40)
    eq(game.stage, 100, "another stage after a second"); eq(game.in_hub, false, "another number: not the hub")
    eq(game.HUB_STAGES[502], true, "HUB_STAGES is a table")
    stage = 502; step(61); eq(game.in_hub, true, "back in the hub")
    fails = true; step(61)
    eq(game.stage, 502, "a failing call keeps the stage"); eq(game.in_hub, true, "and in_hub")
    fails = false; stage = 100; extra_singletons["app.MasterFieldManager"] = nil; step(61)
    eq(game.stage, 502, "no singleton (loading): kept"); eq(game.in_hub, true, "in_hub kept")
    extra_singletons["app.MasterFieldManager"] = obj({ get_CurrentStageNumber = function() return nil end })
    step(61); eq(game.in_hub, true, "a nil answer: kept")
    extra_singletons["app.MasterFieldManager"] = nil
    game.stage, game.in_hub = nil, false
end)

case("image sets (0.2.3): lean only in the hub; away from it (field, camps, arena) hold + preload while calm, quest or not", function()
    local IM = require("DevilHunterWilds.images")
    stand_in_sets(IM)
    local S = R.settings
    local q0, b0 = game.in_quest, game.bgm.battle
    local opts = { "hud_show", "hud_effects", "hud_caution_halo", "bars_on", "bars_glass", "boss_on", "dt_on" }
    local o0 = {}
    for _, k in ipairs(opts) do o0[k] = S.v[k]; S.v[k] = true end
    S.v.images_keep = true
    R.rules = nil; step(1)
    game.in_quest, game.bgm.battle = false, false
    hold_rank(0); R.s.mp = 0.0
    -- the hub, calm, keep on: no preload, no hold, 0.2.2's wants
    game.in_hub = true; step(2)
    eq(IM.hold, false, "hub: no hold"); eq(IM.wanted("style_r7"), false, "hub: no preload")
    eq(IM.wanted("boss"), false, "hub: no monster bar"); eq(wanted_ranks(IM, "style_r"), "", "hub: no rank art")
    d2d.Image = { new = function(p) return { path = p } end }
    -- the field, not in a quest, calm: preload and hold
    game.in_hub = false; step(2)
    eq(IM.hold, true, "field, calm: hold")
    for _, n in ipairs(IMG_SETS) do eq(IM.wanted(n), true, "field, calm: preloaded: " .. n) end
    check(not IM.urgent("style_r2") and not IM.urgent("boss"), "field: preload is never urgent")
    for _ = 1, 600 do step(1) end
    for _, n in ipairs(IMG_SETS) do check(IM.ready(n), "field: loaded: " .. n) end
    local frees = IM.frees
    -- a field fight starts: the preload stops, hold on, nothing freed
    game.bgm.battle = true; hold_rank(3); step(2)
    eq(wanted_ranks(IM, "style_r"), "1234", "field fight: today's wants only")
    eq(IM.hold, true, "field fight: hold")
    step(60 * 120)
    check(IM.ready("style_r7") and IM.ready("boss") and IM.ready(dt_pos(10)), "field fight: nothing freed")
    eq(IM.frees, frees, "field fight: no free batch")
    -- the fight ends, still away from the hub: hold stays on, nothing freed even after the delays
    game.bgm.battle = false; hold_rank(0); R.s.mp = 0.0; step(2)
    eq(IM.hold, true, "field, fight over: still hold")
    step(math.ceil(IM.FREE_AFTER_S * 60) + 2)
    check(IM.ready("style_r7") and IM.ready("boss"), "field, fight over: nothing freed")
    eq(IM.frees, frees, "field, fight over: no free batch")
    -- back to the hub: hold off, frees after the delays counted from here
    game.in_hub = true; step(2)
    eq(IM.hold, false, "back in the hub: no hold")
    step(9 * 60); check(IM.ready("style_r7"), "hub, 9 s: still there")
    step(math.ceil(IM.FREE_AFTER_S * 60) + 2)
    check(not IM.ready("style_r7") and not IM.ready("boss") and not IM.ready(dt_pos(10)), "hub: freed after the delays")
    -- keep off: exactly 0.2.2 everywhere
    S.v.images_keep = false
    game.in_hub = false; step(2)
    eq(IM.hold, false, "keep off, field: no hold"); eq(IM.wanted("style_r7"), false, "keep off, field: no preload")
    eq(wanted_ranks(IM, "style_r"), "", "keep off, field, calm: nothing")
    game.in_hub = true; step(2)
    eq(IM.hold, false, "keep off, hub: no hold")
    S.v.images_keep = true
    d2d.Image = nil
    for _, k in ipairs(opts) do S.v[k] = o0[k] end
    game.in_quest, game.bgm.battle = q0, b0
    game.in_hub = false
    step(2)
end)

-- ================================================================== 0.2.4: bugs found by the 2026-12-22 review
-- These drive Wilds' battle state through the real hook, never by setting game.bgm.battle: a hand-set flag hid the first one.

local wilds = { battle = false, ran = {} }
do
    local function action(name, state)
        return obj({ _StateGroupId = game.BGM_GROUP, _StateId = state, execute = function() wilds.ran[#wilds.ran + 1] = name end })
    end
    local function list(items) return obj({ get_elements = function() return items end }) end
    local function arr(items) return obj({ _ActionList = list(items) }) end
    wilds.bm = obj({ get_IsBattle = function() return wilds.battle end,
        _BattleActionListData = obj({ _BattleActionList = list({
            arr({ action("wilds_on", game.BGM_BATTLE) }), arr({ action("wilds_muted", game.BGM_SILENCE) }) }) }) })
end
function wilds.start() wilds.battle = true; hooks["executeBattleAction"]({ nil, wilds.bm, game.BGM_START }) end
function wilds.stop() wilds.battle = false; hooks["executeBattleAction"]({ nil, wilds.bm, game.BGM_END }) end
function wilds.last() return wilds.ran[#wilds.ran] end
-- a calm field, nothing running, music as asked; then the caller starts what it needs
local function calm(music_on)
    extra_singletons["app.SoundMusicManager"] = obj({ get_BattleMusic = function() return wilds.bm end })
    game.bgm.bm, game.bgm.act = nil, {}
    playing, endshow, wilds.battle = false, false, false
    R.settings.v.enabled, R.settings.v.music_on = true, music_on
    game.in_hub = false
    act(3, 1, "app.Wp03Action.cSlash1")
    wilds.stop(); step(60 * 20)
    R.core.reset(R.s); score.reset(R.sc)
end
local function climb(r) while R.core.view(R.s).rank < r do new_move_hit(80) end end
local fake_player = {
    time = function() return now_t end, load_stream = function() return true end, unload = function() return true end,
    play_at = function() return 1 end, stop_at = function() return true end,
    set_voice_volume = function() return true end, set_group_volume = function() end,
}

case("0.2.4: a quest starting mid-fight keeps the rank with the music off too (the default), and Devil Trigger", function()
    local S = R.settings
    local key = false
    reframework = { is_key_down = function(_, vk) return key and vk == 0x41 end, is_drawing_ui = function() return false end }
    S.v.dt_on, S.v.dt_key, S.v.dt_pad_combo = true, 0x41, 0
    for _, on in ipairs({ false, true }) do
        calm(on)
        wilds.start(); step(40)
        climb(3)
        R.s.mp = 100.0; step(1); key = true; step(1); key = false; step(3)
        check(R.dt.on, "Devil Trigger on")
        playing = true; step(16)
        check(R.core.view(R.s).rank >= 3, "rank kept, music " .. tostring(on))
        check(R.dt.on, "Devil Trigger kept, music " .. tostring(on) .. " (ended by " .. tostring(R.dt.last_end) .. ")")
        endshow = true; step(16)
        check(not R.dt.on, "the quest's end still ends it"); eq(R.core.view(R.s).rank, 0, "and resets the rank")
    end
    reframework, S.v.dt_key = nil, 0
    calm(false)
end)

case("0.2.4: Turbo keeps the game's own base over every quest edge and over frames without a hunter", function()
    local v = R.settings.v
    calm(false)
    v.turbo, v.turbo_factor = false, 1.2; step(2); speed = 1.0
    v.turbo = true; step(3)
    eq(speed, 1.2, "Turbo on")
    playing = true; step(20); eq(speed, 1.2, "quest start")
    endshow = true; step(20); eq(speed, 1.2, "end screen")
    playing, endshow = false, false; step(20); eq(speed, 1.2, "quest over")
    local gc = master_info.get_Character
    master_info.get_Character = function() return nil end
    step(200)
    master_info.get_Character = gc
    step(200); eq(speed, 1.2, "the same hunter back after a gap")
    v.turbo = false; step(3); eq(speed, 1.0, "off: the game's own speed")
end)

case("0.2.4: the fight's music comes back after Stop on the Music test and after the mod is switched off and on", function()
    local mu = require("DevilHunterWilds.music")
    local keep = dhw_audio
    dhw_audio = fake_player
    R.music.avail = nil
    calm(true)
    wilds.start(); new_move_hit(80); step(300)
    eq(R.music.state, "combat", "a fight with music"); eq(wilds.last(), "wilds_muted", "Wilds' own is muted")
    mu.test_start(R.music); step(60)
    mu.test_stop(R.music); step(60 * 30)
    check(R.music.state == "pre" or R.music.state == "combat", "music again after Stop (state " .. R.music.state .. ")")
    R.settings.v.enabled = false; step(180)
    eq(R.music.state, "off", "mod off: ours stops"); eq(wilds.last(), "wilds_on", "and Wilds' plays")
    R.settings.v.enabled = true; step(600)
    eq(R.music.state, "combat", "mod on again: our music is back"); eq(wilds.last(), "wilds_muted", "Wilds' muted again")
    -- a cart mid-fight: silence during it, back once the hunter is on their feet and CART_REENGAGE_S have passed
    act(9, 1, "app.PlayerCommonAction.cDieFront"); step(240)
    eq(R.music.state, "off", "carted: silent, also after 4 s on the ground")
    act(3, 9, "app.Wp03Action.cSlash1"); step(60)
    check(R.music.state == "pre" or R.music.state == "combat", "on their feet again: the music is back")
    -- the test started in the hub, a fight begins, then Stop
    calm(true)
    mu.test_start(R.music); step(30)
    wilds.start(); new_move_hit(80); step(60)
    mu.test_stop(R.music); step(60 * 30)
    check(R.music.state == "pre" or R.music.state == "combat", "a fight that began during the test gets its music")
    calm(false); step(600)
    dhw_audio, R.music.avail = keep, nil
end)

case("0.2.4: Stop and Stop now only end the Music test: a fight's own music plays on; Stop now on a test gives it back", function()
    local st = require("DevilHunterWilds.settings")
    local keep, draw, ui = dhw_audio, st.draw_window, nil
    dhw_audio, R.music.avail = fake_player, nil
    st.draw_window = function(_, u) ui = u end
    R.settings.win_open = true; step(2)
    st.draw_window, R.settings.win_open = draw, false
    local mu = ui.music
    calm(true)
    check(not mu.testing(), "no test yet")
    wilds.start(); new_move_hit(80); step(300)
    eq(R.music.state, "combat", "a fight with music")
    mu.stop(); step(10); eq(R.music.state, "combat", "Stop without a test")
    mu.stop_now(); step(10); eq(R.music.state, "combat", "Stop now without a test: it silenced the rest of the fight")
    mu.start(); step(60); check(mu.testing(), "testing: the buttons show")
    mu.stop_now(); step(120)
    check(R.music.state == "pre" or R.music.state == "combat", "after Stop now on the test the fight's music is back")
    check(not mu.testing(), "and the test is over")
    mu.start(); step(60); mu.stop(); step(10); check(mu.testing(), "the test's fade out can still be cut")
    mu.stop_now(); step(120)
    check(R.music.state == "pre" or R.music.state == "combat", "Stop, then Stop now: back too")
    calm(false); step(600)
    dhw_audio, R.music.avail = keep, nil
end)

case("0.2.4: Silver Bullet's phase starts over with a new field fight, and is kept inside a quest", function()
    local mu, KG = require("DevilHunterWilds.music"), require("DevilHunterWilds.boss_game")
    local keep, read, failed, set0 = dhw_audio, KG.read, KG.failed, mu.set_phase
    dhw_audio, R.music.avail = fake_player, nil
    local phase
    mu.set_phase = function(P, p) phase = p; return set0(P, p) end
    local mon = { ok = true, id = 1, hp = 20.0, hp_max = 100.0, angry = false, dead = false, name = "first" }
    KG.failed, KG.read = false, function(k) for a, b in pairs(mon) do k[a] = b end end
    calm(true)
    wilds.start(); new_move_hit(80); step(60)
    eq(phase, 2, "the first monster at 20 %: rush")
    wilds.stop(); mon.ok = false; step(60 * 60)
    mon.ok, mon.id, mon.hp, mon.name = true, 2, 100.0, "second"
    wilds.start(); new_move_hit(80); step(60)
    eq(phase, 0, "a fresh monster a minute later: the opening")
    mon.angry = true; step(2); eq(phase, 1, "enraged")
    playing = true; step(20); mon.angry = false
    wilds.stop(); step(60 * 20); wilds.start(); new_move_hit(80); step(60)
    eq(phase, 1, "the same quest's next engage keeps the highest phase")
    mu.set_phase, KG.read, KG.failed = set0, read, failed
    calm(false); step(600)
    dhw_audio, R.music.avail = keep, nil
end)

case("0.2.4: image preload: calm ends with Wilds' battle (music off), rank art before DT outlines, party bars alone preload the bars", function()
    local IM = require("DevilHunterWilds.images")
    local S = R.settings
    stand_in_sets(IM)
    local prio, want0 = {}, IM.want
    IM.want = function(n, on, urgent, p, ...) prio[n] = p; return want0(n, on, urgent, p, ...) end
    local b0, p0 = S.v.bars_on, S.v.party_bars_on
    S.v.images_keep, S.v.dt_on, S.v.hud_show, S.v.hud_effects = true, true, true, true
    calm(false)
    game.stage, game.in_hub = nil, false
    R.s.mp = 0.0; step(2)
    check(IM.wanted("style_dis_r7") and IM.wanted(dt_pos(10)), "calm: preloads")
    for n = 3, 10 do check(prio[dt_pos(n)] > prio["style_rankup_r7"], "outline " .. n .. " loads after the rank art") end
    wilds.start(); step(40)
    eq(R.core.view(R.s).rank, 0, "no rank yet")
    check(not IM.wanted("style_dis_r7"), "a fight with the music off: no preload")
    calm(false)
    S.v.bars_on, S.v.party_bars_on = false, true; step(2)
    check(IM.wanted("bars"), "party bars only: the bar art preloads"); check(not IM.wanted("bars_glass"), "but not the glass")
    S.v.party_bars_on = false; step(2)
    S.v.bars_on, S.v.party_bars_on = b0, p0
    IM.want = want0
    step(2)
end)

case("0.2.4: no Devil Trigger while carted; a pending settings change is saved on a script reset", function()
    local S = R.settings
    local key = false
    reframework = { is_key_down = function(_, vk) return key and vk == 0x41 end, is_drawing_ui = function() return false end }
    calm(false)
    S.v.dt_on, S.v.dt_key = true, 0x41
    R.s.mp = 100.0
    act(9, 1, "app.PlayerCommonAction.cDieFront"); step(3)
    local mp = R.s.mp
    key = true; step(1); key = false; step(2)
    check(not R.dt.on, "carted: nothing"); eq(R.s.mp, mp, "and no gauge spent")
    act(3, 9, "app.Wp03Action.cSlash1"); step(3)
    key = true; step(1); key = false; step(1)
    check(R.dt.on, "on their feet again: on")
    reframework = nil
    saved_settings = nil
    S.v.volume = 55; settings.touch(S)
    for _, f in ipairs(reset_fns) do f() end
    check(saved_settings and saved_settings.volume == 55, "saved at once")
end)

print(("glue_test: %d cases ok"):format(cases))
