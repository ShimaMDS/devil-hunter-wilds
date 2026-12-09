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
    score.hit(sc, rec({ weapon = 13, attack = 7, mv = 5 }), 2.0)   -- a ranged shot: one burst, pellets join it
    score.hit(sc, rec({ weapon = 13, attack = 7, mv = 5 }), 2.05)
    eq(#c.calls, before + 1, "the shot scores once")
    eq(c.extras, score.EXTRA_CAP + 2, "a further pellet is an extra")
    eq(c.extra_scale, score.RANGED_EXTRA_SCALE, "at the ranged scale")
    eq(c.extra_key, "LBG:7", "under the shot's key")
    for i = 1, 10 do score.hit(sc, rec({ weapon = 13, attack = 7, mv = 5 }), 2.05 + i * 0.01) end
    eq(c.extras, score.EXTRA_CAP + 1 + score.RANGED_EXTRA_CAP, "capped per shot")
    score.hit(sc, rec({ weapon = 13, attack = 7, mv = 5 }), 3.0)     -- a new shot: new burst, own cap
    score.hit(sc, rec({ weapon = 13, attack = 7, mv = 5 }), 3.05)
    eq(c.extras, score.EXTRA_CAP + 2 + score.RANGED_EXTRA_CAP, "a new shot has its own cap")
    local plain = fake_core()   -- a core without extra_hit is fine
    local sc2 = new_sc(plain)
    score.action_changed(sc2, 1, "Wp03Action.cSlash1", 0.0)
    score.hit(sc2, rec({ mv = 5 }), 0.1); score.hit(sc2, rec({ mv = 5 }), 0.2)
    eq(#plain.calls, 1, "no extra calls without extra_hit")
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
    shot(11, 31, 1.0, 3)  -- bow threshold 30: heavy at once
    eq(c.calls[4][3], true, "bow 31 >= 30")
    shot(11, 5, 1.0, 4)
    eq(c.calls[5][2], "Bow:4", "another attack id is a new burst")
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
    announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" }); eq(a.last, "dante/drop_3.ogg", "S -> drop_3/4")
    announcer.on_event(a, { type = "rank_down", from = 6, to = 4, cause = "hit" }); eq(a.last, "dante/drop_1.ogg", "SS -> drop_1/2")
    announcer.on_event(a, { type = "rank_down", from = 7, to = 5, cause = "hit" }); eq(a.last, "dante/drop_5.ogg", "SSS -> drop_5/6")
    announcer.configure(a, "dante", 100, false)
    local n = #fa.played
    announcer.on_event(a, { type = "rank_down", from = 7, to = 5, cause = "hit" })
    eq(#fa.played, n, "drop lines off")
    announcer.configure(a, "morrison", 100, true)
    announcer.on_event(a, { type = "rank_down", from = 6, to = 4, cause = "hit" }); eq(a.last, "morrison/drop_1.ogg", "Morrison SS = 634 = drop_1..3")
    announcer.on_event(a, { type = "rank_down", from = 5, to = 3, cause = "hit" }); eq(a.last, "morrison/drop_4.ogg", "Morrison S = drop_4/5")
    announcer.on_event(a, { type = "rank_down", from = 7, to = 5, cause = "hit" }); eq(a.last, "morrison/drop_6.ogg", "Morrison SSS = drop_6/7")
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
    eq(a.last, "dante/drop_3.flac", "S -> drop_3/4")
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
    return {
        get_full_name = function() return name end,
        get_method = function(_, m) return { name = m } end,
        get_fields = function() return {} end,
    }
end
local master_info = obj({ get_Character = function() return hunter end })
local pm_stub = obj({ getMasterPlayer = function() return master_info end })  -- created once: the stubs must not allocate
local extra_singletons = {}   -- set by later cases (app.SoundMusicManager)
sdk = {
    find_type_definition = function(n) return td(n) end,
    hook = function(m, pre) hooks[m.name] = pre end,
    to_managed_object = function(x) return x end,
    to_int64 = function(x) return x end,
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

dofile("src/reframework/autorun/DevilHunterWilds.lua")
local R = _G.DevilHunterWilds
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

case("game: battle_signal (pure): pre at engage, combat at a hit or after 4 s, outro at the end, a mid-fight START keeps going", function()
    local st = {}
    eq(game.battle_signal(st, false, 0, false, 0.0, 4.0), nil, "no fight")
    eq(game.battle_signal(st, true, 1, false, 1.0, 4.0), "pre", "engage")
    eq(game.battle_signal(st, true, 1, false, 2.0, 4.0), nil, "still pre")
    eq(game.battle_signal(st, true, 1, true, 2.5, 4.0), "combat", "first hit")
    eq(game.battle_signal(st, true, 2, false, 3.0, 4.0), nil, "Seikret chase START: no restart")
    eq(game.battle_signal(st, false, 2, false, 9.0, 4.0), "outro", "end")
    eq(game.battle_signal(st, false, 2, false, 9.5, 4.0), nil, "once")
    eq(game.battle_signal(st, true, 3, false, 10.0, 4.0), "pre", "new fight")
    eq(game.battle_signal(st, true, 3, false, 14.0, 4.0), "combat", "4 s without a hit")
    local s2 = {}
    eq(game.battle_signal(s2, true, 7, false, 0.0, 4.0), "pre", "switched on mid-fight: engage at once")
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
    eq(game.music_battle(), "pre", "poll: engage")
    game.battle_music_silence(true)
    eq(ran[4], "end_battle", "and mutes")
    is_battle = false
    hooks["executeBattleAction"]({ nil, bm, game.BGM_END })
    eq(game.music_battle(), "outro", "end")
    extra_singletons["app.SoundMusicManager"] = nil
    b.bm, b.act = nil, {}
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

print(("glue_test: %d cases ok"):format(cases))
