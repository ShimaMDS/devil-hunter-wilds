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

local meters = require("DevilHunterWilds.meters")

local M = {}

-- provisional thresholds on the summed runtime MV (runtime MV includes the game's multipliers); tune.json: heavy_mv.<key>
-- HH 40 (2026-12-09, from docs\weapons\hunting-horn.md section 5: Overhead Smash 42 and Backward Strike 46 are heavy in
-- practice, the side performance 45 is "arguably light, fine"; was 60, where only the Encore-class hits counted). Lance 50 (2026-12-09, lance.md section 5,
-- after a Lance quest at 82 pts / s of fighting: 89 at 50, level with SnS; Stinger 55, charged finishers 52-77 heavy)
M.DEFAULT_HEAVY_MV = { GS = 60, SnS = 60, DB = 50, LS = 45, Hammer = 60, HH = 40, Lance = 50, GL = 60, SA = 60, CB = 60, IG = 38 }
M.RANGED = { Bow = true, HBG = true, LBG = true }
M.DEFAULT_RANGED_HEAVY = { Bow = 30, HBG = 40, LBG = 40 }
M.HEAVY_ACTIONS = {  -- moves that are heavy from their first hit, whatever their MV
    ["Wp03Action.cKabutowariSlash"] = true, ["Wp03Action.cKabutowariLand"] = true,  -- Spirit Helm Breaker
    ["Wp03Action.cRenkiReleaseSlash"] = true,                                      -- Spirit Release Slash
}
M.HEAVY_PREFIXES = {
    "Wp03Action.cIaiKijinSlash",  -- Iai Spirit Slash (counter), all colours
    -- Hunting Horn performances (the user, 2026-12-09: "the note playing attack should get a buff so you get rewarded
    -- for style for landing those instead of just basic hits"): performance start / melody swings and shockwaves /
    -- end, quick performance, Encore ("NewAddMStartAttack": its hits are Encore rows 18 / 20). Not "Wp05Action.cM"
    -- alone: that would catch cMove.
    "Wp05Action.cMStart", "Wp05Action.cMMove", "Wp05Action.cMEnd", "Wp05Action.cFastPlaying",
    "Wp05Action.cNewAddMStart",
    -- Gunlance signature moves (2026-12-09, after a Gunlance quest; gunlance.md section 5 lists them as heavies, but
    -- they open with small shell hits, 8-40 MV, and only reached the threshold after several ticks): Wyvern's Fire
    -- (cRyuugeki*), Wyrmstake cannon shot / ticks / explosion (cAimDrill*), Burst Fire / Full Blast (cBulletFire*).
    "Wp07Action.cRyuugeki", "Wp07Action.cAimDrill", "Wp07Action.cBulletFire",
}
-- Companion hits (the user, 2026-12-09: "make kinsects do a small amount"). The kinsect's hits are shell hits with MV 0
-- (insect-glaive.md asked to exclude them, as they would multiply the hit count); the damaging ones (damage > 0; its
-- marking / extract hits do 0) now give an extra at `scale` of pts_extra (11 points), at most one per `gap` seconds,
-- under "<weapon>:companion", and they don't hold off the drain (move.no_grace): in focus mode the kinsect attacks on
-- its own and mustn't keep a rank up while the player does nothing.
M.COMPANION = { IG = { scale = 0.5, gap = 0.5 } }
-- moves that stay light whatever their MV (never upgraded; extras and the big-hit check still apply)
M.LIGHT_PREFIXES = {
    -- Switch Axe sword Rising Slash right / left (2026-12-09, after a Switch Axe quest at 118 pts / s of fighting, the
    -- fastest weapon): the basic sword combo filler (switch-axe.md section 5: "override L"), 68-75 runtime MV amped, so
    -- every one scored heavy.
    "Wp08Action.cSwordUSlash",
    -- Charge Blade sword Round Slash (2026-12-13, after a Charge Blade hunt at 116 pts / s of fighting): the basic sword
    -- combo ender (charge-blade.md: MV 30, "L"), 61-98 runtime MV with the shield / sword boosted, so all 34 scored heavy.
    "Wp09Action.cSwordRoundSlash",
}
M.SHELL_JOIN_S = 2.0
M.SHELL_WINDOW_S = 1.0
M.BURST_S = 0.25
M.EXTRA_CAP = 8  -- extra hits that score per action instance
-- Ranged (the user, 2026-12-09, after a Bow hunt: "make multi-hits count very slightly like the LS, so there's at
-- least some response to the meter"): each further arrow / pellet hit of the same shot burst is an extra at this
-- fraction of the melee extra (core pts_extra x 0.5 = 11 points), at most RANGED_EXTRA_CAP per shot.
-- Bowguns key a shot by ammo type (the hit's attack owner name, game.lua rec.shell_name) + attack id (2026-12-09, after an
-- HBG quest): Spread, Normal, Focus snipe and the Wyvern special shot (136 MV) all use attack id 0, so they were one
-- "move": switching ammo wasn't variety and the special could score as a repeat of a normal shot.
M.AMMO_KEYS = { HBG = true, LBG = true }
-- The Bow by arrow type (the user, 2026-12-09: "update bow to have different ammo be different moves like LBG and HBG
-- and tuned with the weapon knowledge we have now"). weapons\bow.md: the move is the shot type, not the charge level
-- (the Bow's attack id), and heavy / light by shot type, not MV (runtime MVs: charged shots 10-24, Power Volley 20-29).
-- Key "Bow:<shell name>"; heavy = the shell name starts with one of `heavy`, never by MV, no upgrade. Shell names seen
-- in play: Normal (charged shots), Gosha (Quick / Power Shot / Flying Swallow), GoshaRapid (Power Volley), Twin (a
-- 51-MV special), MultiLockon / ...Derivation / ...ScarBlast (Focus Strike Hail Storm, its follow-up, wound pops),
-- Kyokusha / KyokushaChild (Arc Shot), Tsugiya (fuse arrows).
-- Charge level (the user, 2026-12-09: "different charge types should rank differently, though level 3 should give higher
-- rank than level 1"): for the `level_shells` the attack id is the charge level (seen in play: Normal id 0 = 1 arrow,
-- 1 = 2 arrows, 2 = 3 arrows from cShotMaxLv), and `level_scale[id]` multiplies everything the shot scores. Levels are
-- not separate moves (bow.md: R2 charge steps must still meet the repeat rule).
M.SHOT_TYPES = {
    Bow = {
        heavy = { "Wp11Shell_GoshaRapid", "Wp11Shell_Twin", "Wp11Shell_MultiLockon", "Wp11Shell_Kyokusha" },
        level_shells = { "Wp11Shell_Normal", "Wp11Shell_Gosha" },  -- charged shots; Quick / Power Shot; Power Volley
        level_scale = { [0] = 0.75, [1] = 1.0, [2] = 1.25 },
    },
}
M.RANGED_EXTRA_SCALE = 0.5
M.RANGED_EXTRA_CAP = 6
-- Per-weapon multi-hit tuning (the user, 2026-12-09, after a Dual Blades hunt: "it needs the same multi-hit tuning where
-- it provides actual feedback instead of doing nothing ... the rest of the weapons with multi-hit moves"). The replay
-- showed DB climbing at LS's pace, but from A up nearly every Demon combo is a repeat, and a repeat's extras paid
-- pts_extra x repeat_mult = 5.5 points (half a percent of the gauge: no visible tick), and Blade Dance I (12 hits) went
-- quiet after 8. Per weapon: cap = extras per instance (per shot burst for ranged), rep = what a REPEAT's extras keep
-- (1.0 = full pts_extra: the repeat cut stays on the move's first hit, so variety still pays 4x there). Weapons not
-- listed (LS and GS: tuned and approved by play) keep EXTRA_CAP and the core's repeat cut. The Bow, HBG and LBG are
-- listed too, so RANGED_EXTRA_CAP applies to no weapon now (it is only the fallback for a ranged weapon not in MULTI).
M.MULTI = {
    DB = { cap = 12, rep = 1.0 },      -- Blade Dance I 12 hits, Turning Tidedrill ~10, Screw Slicer
    SnS = { cap = 8, rep = 1.0 },      -- Charged Chop / Perfect Rush multi-hits, Plunging Thrust, Vital Stab wound hits
    Hammer = { cap = 8, rep = 1.0 },   -- Spinning Bludgeon ticks (up to 7), Big Bang chain
    HH = { cap = 8, rep = 1.0 },       -- performance beats, Resounding Melody waves, additional-hit rows
    Lance = { cap = 8, rep = 1.0 },    -- Dash Attack rush ticks, Retribution Thrust
    GL = { cap = 12, rep = 1.0 },      -- Wyrmstake 12-13 ticks in its first 2 s; late shell ticks (score.hit)
    SA = { cap = 12, rep = 1.0 },      -- Element Discharge / Zero Sum Discharge ticks
    CB = { cap = 12, rep = 1.0 },      -- held-axe saw ticks, SAED phial explosions
    IG = { cap = 8, rep = 1.0 },       -- helicopter slashes, Strong Jumping Slash multi, mount finisher
    HBG = { cap = 12, rep = 1.0 },     -- ranged: Wyvernheart / spread / pierce ticks
    LBG = { cap = 8, rep = 1.0 },      -- ranged: rapid-fire volleys, spread, pierce
    Bow = { cap = 12, rep = 1.0 },     -- ranged (2026-12-09 retune by arrow type): Hail Storm follow-ups ran past 6
}
-- Per-weapon points multiplier on everything a weapon scores (first hit, upgrade, extras, big-hit bonus; DMC5 core).
-- SnS x1.12: the user, 2026-12-09, after the multi-hit change: "S&S could get a 10-15% buff, that's about it". Lowering
-- its heavy threshold couldn't do it cleanly (40 gave +5 %, +10 % needed 35, which makes most SnS moves heavy).
-- Compare weapons by gauge points per second of fighting (first to last monster hit), counting upgrades and big-hit
-- bonuses (2026-12-09 replays: LS 95-99, DB 93, Hammer 97, SnS 80 -> 89 with its x1.12, GS 67 approved; the later
-- figures in docs\weapon-tuning.md are the current ones: GS 83, DB 102, SnS 96, HH 114). A Hammer
-- x1.10 was set and taken back the same evening: it came from a count without upgrades / big bonuses (Hammer is level
-- with LS). HH x1.5 (the user, 2026-12-09: "way too low even if I wasn't being hit"): 38 / s at threshold 60, 53 at 40,
-- 80 at 40 x1.5 (87 / s once its performances became named heavies; 114 / s in weapon-tuning.md's later check),
-- (HH lands ~0.55 hits / s: melodies and buffs take fight time).
-- Bow x1.3 (2026-12-09): by arrow type its charged / Power Shots no longer turn heavy by MV, and Lv1 shots pay x0.75
-- (SHOT_TYPES level_scale); x1.3 brings the approved fight back to its pace (100 -> 78 -> 100 / s).
-- LBG x1.13, HBG x1.06 (the user, 2026-12-13, "close it"): a repeated move that turned heavy by MV now gets the repeat
-- cut on its upgrade (dmc5rank.upgrade). That cost LBG 11.6 % and HBG 5.8 % of their points over every logged hunt
-- (they lean on repeated shots); these scales bring the totals back within 0.2 %, paid for variety instead of spam.
-- Other weapons lost 0-5 % (IG 5.1, HH 4.4): left as they are, inside their pace bands.
-- 2026-12-13, softer repeats (M.REPEAT_MULT below): Bow 1.3 -> 1.155, LBG 1.13 -> 1.007, HBG 1.06 -> 0.97, Lance
-- 1 -> 0.97 keep every logged hunt's total within 0.1 % of before (replay_style.lua, all sessions, --no-bonus): the pace
-- stays; a repeat costs less and variety pays a bit less. LBG / HBG's "close it" boosts were the repeat cut's price.
M.POINTS_SCALE = { SnS = 1.12, HH = 1.5, Bow = 1.155, LBG = 1.007, HBG = 0.97, Lance = 0.97 }
-- Repeat cut per weapon (the user, 2026-12-13: keep repeats softer than DMC5's 0, "depending on the amount of moves a
-- weapon has (Bow and the two guns don't really have a choice)"). A repeat inside the move timer keeps this share of its
-- points (and of its upgrade / big-hit bonus; MULTI rep still decides the extras). Not listed = tune.repeat_mult 0.25.
-- Fewest real choices -> softest: Bow / HBG / LBG fire the same shot by design; Lance's moveset is mostly the pokes.
M.REPEAT_MULT = { Bow = 0.5, HBG = 0.5, LBG = 0.5, Lance = 0.35 }
-- Skill bonuses (DMC5: perfect evade +300, close evade +150, taunt +540 / 620; live run 2026-12-13). Points straight
-- into the gauge, no move timer, no meters. Given when the game enters an action that exists only after a success:
--   evade: DB's perfect evade (cJustDodge*, not the follow-up cJustDodgeAttack), Bow's Discerning Dodge (cJustDodge);
--   guard: a perfect guard on any guarding weapon (cGuardReaction_Tech / _TechMiddle; seen on GS 2026-12-13);
--   counter: game.lua cb.counter (app.cHunterSkill.damageMikiriSuccess, the master's): LS Foresight Slash and Iai
--   Spirit Slash counters that land (seen 2026-12-13; a whiffed Foresight Slash did not fire it).
--   clash: a won Power Clash: the game enters *.cBlockFinish only after winning one (Lance 2026-12-13: cGuardReaction_Block
--   is the clash, cBlockFinish the winning finisher, MV 84 + 168; no success callback fires; the names are shared by
--   every guarding weapon's action set).
--   offset: game.lua cb.offset (app.cHunterWeaponHandlingBase.onParrySuccess, the master's weapon): an offset that
--   won the clash (GS Offset Rising Slash seen 2026-12-13; other weapons' offsets expected through the same call).
-- BONUS_GAP_S: one bonus per group per this many seconds (a dodge can chain into a second just-dodge action; evade and
-- counter share a group, so a perfect evade that also reaches damageMikiriSuccess pays once).
--   guardpoint (+150, DMC5's close-evade value; the user, 2026-12-14: "have it pay"): Lance Charge Counter that takes
--   the hit on the charge (cFinishCounterToGuardPoint_*), the lenient counter next to the perfect release's +300.
--   Shares the guard window, so a perfect guard into it within the gap pays once.
M.BONUS_PTS = { evade = 300, guard = 300, counter = 300, offset = 300, clash = 300, guardpoint = 150 }
M.BONUS_GROUP = { evade = "dodge", counter = "dodge", guard = "guard", offset = "offset", clash = "clash",
    guardpoint = "guard" }
M.BONUS_GAP_S = 1.0
-- Devil Trigger gauge (docs\spec-b5-1-level1.md, the gauge is s.mp, 100 = 10 bars): each bonus that pays adds flat MP
-- (not scaled by DT_GAIN): one bar, guard point half a bar. A weapon's MP from hits and moves is scaled by DT_GAIN
-- (meters.add reads s.mp_gain): 2.0 by default, LS 1.2 because its spirit moves already pay MP (mp_pace.lua: every
-- weapon lands at 60-108 s from empty to full).
M.BONUS_MP = { evade = 10, guard = 10, counter = 10, offset = 10, clash = 10, guardpoint = 5 }
M.DT_GAIN = { LS = 1.2 }
M.DT_GAIN_DEFAULT = 2.0
M.BONUS_ACTIONS = {
    ["Wp02Action.cJustDodge"] = "evade", ["Wp02Action.cJustDodgeFront"] = "evade", ["Wp02Action.cJustDodgeBack"] = "evade",
    ["Wp02Action.cJustDodgeLeft"] = "evade", ["Wp02Action.cJustDodgeRight"] = "evade",
    ["Wp11Action.cJustDodge"] = "evade",
}
M.BONUS_SUFFIX = { ["%.cGuardReaction_Tech$"] = "guard", ["%.cGuardReaction_TechMiddle$"] = "guard",
    ["%.cBlockFinish$"] = "clash", ["%.cSwordCounterSlashSuccess$"] = "counter",
    ["%.cFinishCounterToGuardPoint_"] = "guardpoint" }
-- Counters that take the hit (Switch Axe sword-mode Counter Rising Slash, 2026-12-14, a Nexus comment: "does the
-- Switch-axe Counter not get a bonus?"): the hunter is hit (reduced damage) and the game enters the success action, so
-- damageMikiriSuccess never fires and the absorbed hit cost two ranks. The success action pays "counter" (BONUS_SUFFIX
-- above) and the main loop forgives a damaging hit taken in the stance when the success follows (COUNTER_GRACE_S).
-- Names from the exe's strings (cSwordCounterSlash / cSwordCounterSlashSuccess; Wp08 by the SA's cSword* naming),
-- matched by suffix so the namespace can't miss. Not yet seen in game.
M.COUNTER_STANCE = { "%.cSwordCounterSlash$", "%.cSwordCounterSlashSuccess$" }
M.COUNTER_SUCCESS = "%.cSwordCounterSlashSuccess$"
M.COUNTER_GRACE_S = 0.6
-- Blocked hits are free (the user, 2026-12-14: "make blocked hits free if chip damage drops rank"; DMC5's block costs
-- no style). A block's chip damage is a contact + HP drop, which counted as a damaging hit. probe.log, every contact
-- taken while guarding: the next action was a guard reaction (cGuardReaction_Tech 34, _Small 7, _Large 7, _Block 2) or
-- the guard went on, except 7 times when the guard failed and a damage reaction followed (cDamageSmashBack,
-- cDamageSlipFront, cDamageSmall...). So: a damaging hit in a guard action (or within BLOCK_HOLD_S of a guard reaction
-- starting) is held BLOCK_HOLD_S; a cDamage* action in that time pays it, otherwise it is forgiven. Shared names on
-- every guarding weapon (GS, SnS, Lance, GL, CB, HBG); Lance Power Guard is cSuperGuard*.
-- Lance (in game 2026-12-14): the Charge Counter stance cFinishStingerChargeSP_01 is a guard point. A hit on it
-- becomes cFinishCounterToGuardPoint_<size>_<Stab|StabUp|Guard> 8 ms after the contact (12 of 12): blocked, free, no
-- bonus. The perfectly timed release (cFinishCounterStinger, no contact) already pays "counter" via
-- damageMikiriSuccess (3 of 3). Power Guard: a blocked hit is cGuardReaction_PowerGuard.
M.GUARD_ACTIONS = { "%.cGuard$", "%.cGuardWalk$", "%.cGuardReaction_", "%.cSuperGuard",
    "%.cFinishStingerChargeSP", "%.cFinishCounterToGuardPoint_" }
M.GUARD_REACTION = "%.cGuardReaction_"
M.DAMAGE_REACTION = "%.cDamage"
-- 0.2.5: roars and tremors are cDamage* classes too, but no hit: one right after a blocked hit cost two ranks
M.NOT_A_HIT = { "%.cDamageEar", "%.cDamageQuake" }
function M.is_damage_reaction(name)
    if type(name) ~= "string" or not name:find(M.DAMAGE_REACTION) then return false end
    for i = 1, #M.NOT_A_HIT do if name:find(M.NOT_A_HIT[i]) then return false end end
    return true
end
M.BLOCK_HOLD_S = 0.3
function M.is_guarding(name)
    if type(name) ~= "string" then return false end
    for _, p in ipairs(M.GUARD_ACTIONS) do if name:find(p) then return true end end
    return false
end
function M.is_counter_stance(name)
    if type(name) ~= "string" then return false end
    for _, p in ipairs(M.COUNTER_STANCE) do if name:find(p) then return true end end
    return false
end
-- Big hits (the user, 2026-12-09, after a Great Sword hunt that never passed B: "that needs to be tuned"). A melee move
-- instance whose biggest SINGLE hit reaches BIG_X x the weapon's heavy threshold earns a bonus of BIG_PER x the core's
-- heavy points for every threshold multiple above the first, up to BIG_MAX multiples (through core.big_hit). GS charged
-- slashes (139..187 MV vs 60) and the True Charged Slash (254) had been capped at one heavy hit. Single hit, not the
-- instance's MV sum: with the sum, Long Sword's many-hit moves (Spirit Release Slash) qualified too and its approved
-- pace doubled in the replays; by single hit only its finishers do (red Spirit finisher, Seikret finish: 19 of ~1500).
M.BIG_X = 2.0
M.BIG_PER = 1.0
M.BIG_MAX = 3.0
-- Charge levels (the user, 2026-12-13: "charge blade charging based on level should add to the style ranking"; picked
-- both: the charged slash's charge and the phial gauge). A melee instance's points (first hit, upgrade, extras, big
-- bonus) are multiplied by its charge level, like the Bow's level_scale: x0.75 released early, x1.25 full charge.
-- CHARGE_OWN: the hits land under the charged action itself (probe.log 2026-12-13: Charged Double Slash full =
-- cSwordDoubleSlash, attacks 6 / 7; early = cSwordDoubleSlashFail, attack 5). CHARGE_AFTER: the level is the action
-- just before the attack (the boost charge: cSwordEnergyCharge -> cSwordEnergySlashCharge -> cSwordSlash2 + a phial
-- burst shell when full; cSwordEnergyCharge -> cSwordSlash2 straight when released early).
M.CHARGE_OWN = { ["Wp09Action.cSwordDoubleSlash"] = 1.25, ["Wp09Action.cSwordDoubleSlashFail"] = 0.75 }
M.CHARGE_AFTER = { ["Wp09Action.cSwordEnergySlashCharge"] = 1.25, ["Wp09Action.cSwordEnergyCharge"] = 0.75 }
-- The weapon's own gauge level at the instance's first hit (game.lua rec.gauge). CB: the phial gauge
-- (app.Wp09Def.SWORD_ENERGY_STATE: 0 NONE, 1 RELOAD_S yellow, 2 RELOAD_L red, 3 OVER_HEAT overcharged), sword attacks
-- only: red / overcharged x1.15.
M.GAUGE = { CB = { prefix = "Wp09Action.cSword", scale = { [2] = 1.15, [3] = 1.15 } } }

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
        keys = {}, shell_keys = {}, ammo_keys = {}, shot_heavy = {}, shot_level = {}, shell_t = {}, shell_n = {}, comp_t = -100.0,
        inst_id = nil, inst_name = "", inst_t = -100.0, inst_named = false, inst_light = false, inst_scored = false, inst_up = false,
        inst_sum = 0.0, inst_key = "", inst_extra = 0, inst_big = 0.0, inst_charge = 1.0, inst_mult = 1.0,
        burst_attack = nil, burst_ammo = "", burst_t = -100.0, burst_sum = 0.0, burst_up = false, burst_extra = 0,
        last_key = "", last_heavy = false, last_sum = 0.0, scored = 0,
        bonus_kind = {}, bonus_t = {}, bonus_n = {}, bonus_last = "",
    }
    for k, v in pairs(opts.heavy_mv or {}) do sc.heavy_mv[k] = v end
    for k, v in pairs(opts.ranged_heavy or {}) do sc.ranged_heavy[k] = v end
    return sc
end

function M.set_thresholds(sc, heavy_mv, ranged_heavy)
    sc.heavy_mv, sc.ranged_heavy = copy(M.DEFAULT_HEAVY_MV), copy(M.DEFAULT_RANGED_HEAVY)
    -- 2026-12-16 (0.2.1): tune.json's thresholds are clamped to >= 1 (a 0 or negative value made every hit "heavy"); NaN ignored
    for k, v in pairs(heavy_mv or {}) do if type(v) == "number" and v == v then sc.heavy_mv[k] = math.max(1.0, v) end end
    for k, v in pairs(ranged_heavy or {}) do if type(v) == "number" and v == v then sc.ranged_heavy[k] = math.max(1.0, v) end end
end

-- the MP gain of the weapon on the core's state (nil weapon key = leave it)
local function set_gain(sc, wkey)
    if not wkey then return end
    local g = M.DT_GAIN[wkey] or M.DT_GAIN_DEFAULT
    local s = sc.s
    if s.mp_gain ~= g then s.mp_gain = g end
end

function M.reset(sc)
    sc.inst_id, sc.inst_scored, sc.inst_up, sc.inst_sum = nil, false, false, 0.0
    sc.inst_t = -100.0
    sc.burst_attack = nil
    for k in pairs(sc.shell_t) do sc.shell_t[k] = nil end
    for k in pairs(sc.shell_n) do sc.shell_n[k] = nil end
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

local function is_named_light(name)
    for i = 1, #M.LIGHT_PREFIXES do
        if name:find(M.LIGHT_PREFIXES[i], 1, true) == 1 then return true end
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
    sc.inst_charge = M.CHARGE_OWN[name] or M.CHARGE_AFTER[sc.inst_name] or 1.0  -- inst_name = the previous action here
    sc.inst_id, sc.inst_name, sc.inst_t = id, name, t
    sc.inst_named = is_named_heavy(name)
    sc.inst_light = not sc.inst_named and is_named_light(name)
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
    sc.move.points_scale = (ps or 1.0) * owed * M.BIG_PER
    sc.core.big_hit(sc.s, sc.move)
    sc.move.points_scale = ps
end

-- A new base action began. LS spirit moves give MP +1 / skill +1 on entering (World's use_gain).
-- the bonus kind of an action name (M.BONUS_ACTIONS / M.BONUS_SUFFIX), false if none; cached per name
local function bonus_kind(sc, name)
    local k = sc.bonus_kind[name]
    if k == nil then
        k = M.BONUS_ACTIONS[name] or false
        if not k then
            for pat, kind in pairs(M.BONUS_SUFFIX) do
                if name:find(pat) then k = kind; break end
            end
        end
        sc.bonus_kind[name] = k
    end
    return k
end

-- a skill bonus of kind (M.BONUS_PTS) at time t, once per group per M.BONUS_GAP_S; true if it paid
function M.bonus_event(sc, kind, t)
    local g = M.BONUS_GROUP[kind] or kind
    if t - (sc.bonus_t[g] or -100.0) < M.BONUS_GAP_S then return false end
    sc.bonus_t[g] = t
    sc.bonus_n[kind] = (sc.bonus_n[kind] or 0) + 1
    sc.bonus_last = kind
    if sc.core.bonus then sc.core.bonus(sc.s, M.BONUS_PTS[kind] or 0) end
    local mp = M.BONUS_MP[kind]
    if mp then meters.add_mp_flat(sc.s, mp) end
    return true
end

function M.action_changed(sc, id, name, t)
    if id == sc.inst_id then return end
    local wn = name:match("^Wp(%d%d)Action")   -- the weapon of the action set: its MP gain applies from the first move
    if wn then set_gain(sc, sc.weapon_key(tonumber(wn))) end
    local bk = bonus_kind(sc, name)
    if bk then M.bonus_event(sc, bk, t) end
    start_instance(sc, id, name, t)
    if name:find("^Wp03Action%.") and (name:find("Kijin", 1, true) or name:find("Renki", 1, true)) then
        sc.core.add_meters(sc.s, 1.0, 1.0, 0.0)
    end
end

-- one multi-hit extra; m = M.MULTI[weapon] or nil. move.extra_repeat_mult tells the core what a repeat's extra keeps
-- (nil = its own repeat rule).
local function extra(sc, m, scale)
    local mv = sc.move
    local ps = mv.points_scale
    if scale then mv.points_scale = (ps or 1.0) * scale end
    mv.extra_repeat_mult = m and m.rep or nil
    sc.core.extra_hit(sc.s, mv)
    mv.points_scale, mv.extra_repeat_mult = ps, nil
end

-- "<weapon>:<ammo>:<attack>", cached per ammo name and attack (no string work after the first time)
local function ammo_key(sc, wkey, ammo, attack)
    local w = sc.ammo_keys[wkey]
    if not w then w = {}; sc.ammo_keys[wkey] = w end
    local a = w[ammo]
    if not a then a = {}; w[ammo] = a end
    local k = a[attack]
    if not k then k = wkey .. ":" .. ammo .. ":" .. tostring(attack); a[attack] = k end
    return k
end

-- is this arrow type a heavy shot (M.SHOT_TYPES[wkey].heavy prefixes)? cached per name
local function shot_heavy(sc, st, ammo)
    local v = sc.shot_heavy[ammo]
    if v == nil then
        v = false
        for i = 1, #st.heavy do
            if ammo:find(st.heavy[i], 1, true) == 1 then v = true; break end
        end
        sc.shot_heavy[ammo] = v
    end
    return v
end

-- does this arrow type carry its charge level in the attack id (M.SHOT_TYPES[wkey].level_shells)? cached per name
local function shot_levelled(sc, st, ammo)
    local v = sc.shot_level[ammo]
    if v == nil then
        v = false
        local ls = st.level_shells or {}
        for i = 1, #ls do
            if ammo:find(ls[i], 1, true) == 1 then v = true; break end
        end
        sc.shot_level[ammo] = v
    end
    return v
end

local function ranged_hit(sc, rec, wkey, t)
    local thr = sc.ranged_heavy[wkey] or 40
    local attack = rec.attack
    -- a shot's key: Bow = its arrow type (M.SHOT_TYPES); bowguns = ammo type + attack id (M.AMMO_KEYS); else attack id
    local st = M.SHOT_TYPES[wkey]
    local ammo = (st or M.AMMO_KEYS[wkey]) and rec.shell_name or ""
    local key
    if st then
        key = key_for(sc, wkey, ammo)
        if st.level_scale and shot_levelled(sc, st, ammo) then  -- charge level: scales the shot and its extras
            local ls = st.level_scale[attack]
            if ls then sc.move.points_scale = (sc.move.points_scale or 1.0) * ls end
        end
    elseif ammo ~= "" then key = ammo_key(sc, wkey, ammo, attack)
    else key = key_for(sc, wkey, tostring(attack)) end
    if sc.burst_attack == attack and sc.burst_ammo == ammo and t - sc.burst_t <= M.BURST_S then
        sc.burst_sum = sc.burst_sum + rec.mv
        sc.move.key = key
        if not st and not sc.burst_up and sc.burst_sum >= thr then
            sc.burst_up = true
            upgrade(sc, sc.burst_sum)
        end
        local m = M.MULTI[wkey]
        if sc.core.extra_hit and sc.burst_extra < (m and m.cap or M.RANGED_EXTRA_CAP) then
            sc.burst_extra = sc.burst_extra + 1
            extra(sc, m, M.RANGED_EXTRA_SCALE)
        end
        return
    end
    sc.burst_attack, sc.burst_ammo, sc.burst_t, sc.burst_sum, sc.burst_extra = attack, ammo, t, rec.mv, 0
    if st then sc.burst_up = shot_heavy(sc, st, ammo) else sc.burst_up = rec.mv >= thr end
    fire(sc, key, sc.burst_up, rec.mv)
end

-- rec: game.lua's hit record; t: game time in seconds
function M.hit(sc, rec, t)
    if not (rec.mv > 0) then  -- helper hits (MV 0) never score, except a companion's damaging hits (M.COMPANION)
        if rec.shell and (rec.damage or 0) > 0 and sc.core.extra_hit then
            local wkey = sc.weapon_key(rec.weapon)
            local c = M.COMPANION[wkey]
            if c and t - sc.comp_t >= c.gap then
                sc.comp_t = t
                local mv = sc.move
                mv.key, mv.points_scale, mv.no_grace = key_for(sc, wkey, "companion"), M.POINTS_SCALE[wkey], true
                mv.repeat_mult = M.REPEAT_MULT[wkey]
                extra(sc, M.MULTI[wkey], c.scale)
                mv.no_grace = nil
            end
        end
        return
    end
    local wkey = sc.weapon_key(rec.weapon)
    set_gain(sc, wkey)
    sc.move.points_scale = M.POINTS_SCALE[wkey]  -- the weapon's buff (nil = 1) for every call this hit makes
    sc.move.repeat_mult = M.REPEAT_MULT[wkey]     -- the weapon's repeat cut (nil = tune.repeat_mult)
    if M.RANGED[wkey] then return ranged_hit(sc, rec, wkey, t) end
    if rec.shell then
        if t - sc.inst_t > M.SHELL_JOIN_S then  -- a late projectile: its own key, once per window
            local last = sc.shell_t[rec.attack]
            if last and t - last < M.SHELL_WINDOW_S then
                -- MULTI weapons: a further tick inside the window is an extra on the shell's key, up to the weapon's
                -- cap per window (2026-12-09: the Gunlance's Wyrmstake / Full Blast ticks run ~4 s, every ~0.15 s,
                -- and all but one per second scored nothing). LS (not in MULTI) keeps the silent window.
                local m = M.MULTI[wkey]
                local n = sc.shell_n[rec.attack] or 0
                if m and sc.core.extra_hit and n < m.cap then
                    sc.shell_n[rec.attack] = n + 1
                    sc.move.key = shell_key(sc, wkey, rec.attack)
                    extra(sc, m, nil)
                end
                return
            end
            sc.shell_t[rec.attack], sc.shell_n[rec.attack] = t, 0
            fire(sc, shell_key(sc, wkey, rec.attack), rec.mv >= (sc.heavy_mv[wkey] or 60), rec.mv)
            return
        end
        if sc.inst_id == nil then return end
    elseif rec.action ~= sc.inst_id then  -- the hit came before the frame poll saw the action change
        start_instance(sc, rec.action, rec.action_name, t)
    end
    local thr = sc.heavy_mv[wkey] or 60
    sc.inst_sum = sc.inst_sum + rec.mv
    if not sc.inst_scored then  -- the instance's multiplier: charge level x gauge level at its first hit
        local mult = sc.inst_charge
        local g = M.GAUGE[wkey]
        if g and rec.gauge and g.scale[rec.gauge] and sc.inst_name:find(g.prefix, 1, true) == 1 then
            mult = mult * g.scale[rec.gauge]
        end
        sc.inst_mult = mult
    end
    if sc.inst_mult ~= 1.0 then sc.move.points_scale = (sc.move.points_scale or 1.0) * sc.inst_mult end
    if not sc.inst_scored then
        sc.inst_scored = true
        sc.inst_up = sc.inst_named or (not sc.inst_light and sc.inst_sum >= thr)
        sc.inst_key = key_for(sc, wkey, sc.inst_name)
        fire(sc, sc.inst_key, sc.inst_up, sc.inst_sum)
        if sc.inst_light then sc.inst_up = true end  -- named light: never upgraded (the move stays light)
        big_check(sc, thr, rec.mv)
    else
        sc.last_sum = sc.inst_sum
        sc.move.key = sc.inst_key
        if not sc.inst_up and sc.inst_sum >= thr then
            sc.inst_up = true
            upgrade(sc, sc.inst_sum)
        end
        local m = M.MULTI[wkey]
        if sc.core.extra_hit and sc.inst_extra < (m and m.cap or M.EXTRA_CAP) then
            sc.inst_extra = sc.inst_extra + 1
            extra(sc, m, nil)
        end
        big_check(sc, thr, rec.mv)
    end
end

return M
