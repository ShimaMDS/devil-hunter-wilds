-- Devil Hunter - Wilds: Devil Trigger's per-weapon effects (B5.5; docs\spec-b5-devil-trigger.md section 8, the reviewed table).
-- DT = the weapon's own power state switched on, or its main limit lifted, while DT lasts. Never a damage multiplier, never a
-- new move, never an infinite resource: skill moves (perfect dodge, guard, counter, offset) pay the resource back, read from
-- score.lua's `bonus_n` counters (the master hunter's only).
--
-- One entry per weapon id (0 GS, 1 SnS, 2 DB, 3 LS, 4 Hammer, 5 HH, 6 Lance, 7 GL, 8 SA, 9 CB, 10 IG, 11 Bow, 12 HBG,
-- 13 LBG), each with its own apply (every frame), event (a skill move landed) and reset (forget our state). Nothing is
-- written back to the game on the way out: the game's values are left alone, only our own bookkeeping is dropped. The glue
-- calls update() every frame; `on` = "DT is on and effects are allowed" (dt_mp_off included) and `v` = the settings
-- values (dt_wp_on = the master switch, dt_wp_<short> = one per weapon). on = false, either switch off, a weapon change
-- or no hunter stops everything in that same call.
--
-- Hooks (stamina skips, sharpness, song and extract timers, the HBG fire rate, the Lance guard reaction) are installed
-- once at startup and are gated: REFramework can't remove a hook, so each one does nothing unless s.gate says "this weapon's
-- effect is running, and `this` is the master hunter's object" (addresses set by the entry's apply each frame).
--
-- Like dt_effects.lua: every engine call runs under a pcall per weapon, a weapon that throws logs one line and stays off
-- until its switch is cycled, and the frame makes no tables and no closures.

local M = {}

-- ---------------------------------------------------------------- the numbers (play feedback moves these)
M.TUNE = {
    gs_charge_k = 2.0,          -- Great Sword: charge timer runs x2 (proven 2026-12-16: a level every ~0.38 s)
    hammer_charge_k = 2.0,      -- Hammer: the same on its own `_ChargeTimer`
    hammer_offset_arm_s = 4.0,  -- a won offset: the next charge started within this many seconds AFTER the offset's own
                                -- animation (cParry*) is at max level at once
    hammer_max_timer = 2.05,    -- _ChargeTimer at max charge (lv 3 at ~2.02 in game, 2026-12-16)
    gl_gain_k = 4.0,            -- Gunlance: every rise of the Wyvern's Fire gauge counts x4 (x8 would be several extra shots)
    gl_max = 2.0,               -- the gauge holds two shots
    lbg_focus_k = 3.0,          -- Light Bowgun: Focus Blast ammo recovers x3 (a round every ~12 s instead of 35 s)
    hbg_fire_k = 1.5,           -- Heavy Bowgun: Ignition fires x1.5 as fast (the countdown is sped up, NO energy refund)
    hbg_refill_k = 2.0,         -- ... and the Ignition gauge refills x2 as fast outside Ignition
    ls_max_level = 4,           -- Long Sword: a counter takes the Spirit level straight to RED (app.Wp03Def.AURA_LEVEL 4)
    ls_renki_fill = 1.0,        -- ... and fills the Spirit gauge to this share
    db_stamina_share = 1.0,     -- Dual Blades: a perfect dodge refills stamina to this share of the maximum
    bow_gauge_k = 2.0,          -- Bow: the Trick Arrow gauge fills x2 from landed shots (the user's pick, 2026-12-16)
    sa_spend_rate = 0.0,        -- Switch Axe: a gauge drop slower than this share of the gauge per second counts as a passive
                                -- drain and is given back. 0 = off: measured 2026-12-16 (DT off), sword mode has NO passive
                                -- drain in Wilds (idle / moving 0.000 / s); every drop is a move's instant chunk
    sa_passive_keep = 0.0,      -- share of the passive drain that still happens (0 = none, 0.5 = the spec's half-speed fallback)
    lance_step_families = {},   -- guard reactions stepped down one for the master Lance: EMPTY since the 2026-12-16 probe
                                -- (a Perfect Guard comes back from calcGuardReaction as 1, plain S: the step can't reach it).
                                -- Kept so a family (e.g. { 4, 5 }) can be tried from data.
    lance_stamina_share = 1.0,  -- Lance: a Perfect Guard refills stamina to this share of the maximum
    max_dt = 0.1,               -- a frame longer than this (a loading hitch) is cut to it
}

-- weapon id -> short name (the settings key is dt_wp_<short>)
M.SHORT = { [0] = "gs", "sns", "db", "ls", "hammer", "hh", "lance", "gl", "sa", "cb", "ig", "bow", "hbg", "lbg" }
M.SETTING = {}      -- weapon id -> its settings key (built once: no string made per frame)
for id = 0, 13 do M.SETTING[id] = "dt_wp_" .. M.SHORT[id] end
M.NAMES = { [0] = "Great Sword", "Sword and Shield", "Dual Blades", "Long Sword", "Hammer", "Hunting Horn", "Lance",
    "Gunlance", "Switch Axe", "Charge Blade", "Insect Glaive", "Bow", "Heavy Bowgun", "Light Bowgun" }

-- the skill moves watched (score.lua BONUS kinds; sc.bonus_n[kind] counts them, master only)
M.KINDS = { "evade", "guard", "counter", "offset", "clash", "guardpoint" }

local SET_NORM = "setNormalized(System.Single, System.Boolean)"
local SET_VAL = "set(System.Single, System.Boolean)"

-- ---------------------------------------------------------------- small helpers (no garbage)
local function fill(vh, share)          -- a cValueHolderF to `share` of its maximum (both arguments: one writes nothing)
    vh:call(SET_NORM, share or 1.0, false)
end

local function rate(vh)                 -- 0..1
    local r = vh:call("calcValueRate")
    return type(r) == "number" and r or 1.0
end

local function num(x) return type(x) == "number" and x or nil end

-- keep a countdown at the highest value seen since it started (an Amped / Boost state that would run out); 0 = not running
local function hold_peak(wh, field, st)
    local tm = num(wh:get_field(field))
    if tm and tm > 0 then
        if tm > st.peak then st.peak = tm
        elseif tm < st.peak then wh:set_field(field, st.peak) end
    else
        st.peak = 0.0
    end
end

local function refill_stamina(hunter, share)
    local stam = hunter:call("get_HunterStamina")
    if not stam then return end
    local mx = num(stam:call("get_MaxStamina"))
    local cur = num(stam:call("get_Stamina"))
    if not mx or not cur then return end
    if cur < mx * share then stam:call("setStamina", mx * share) end
end

-- ---------------------------------------------------------------- the weapons
-- Each entry: apply(c, st) every frame while the effect runs, event(c, st, kind) once per skill move, reset(st) when it
-- stops. c = the shared context (hunter, wh, dt, t, action, gate, tune); st = this weapon's own state table.
local E = {}

-- Great Sword (0): a charge reaches each level k times as fast. PROVEN (gs_charge_test.lua): adding dt * (k - 1) to
-- _ChargeTimer every frame while it is above 0.
E[0] = {
    apply = function(c, st)
        -- 2026-12-16 in game: lv 3 at 1.15 s (2.29 s without DT), and the sweet spot before the overcharge halves too
        -- (0.70 -> ~0.35 s). Kept on purpose (the user: the game's audio cues follow it, and a full-length sweet spot on a
        -- faster charge would hand out sweet spots for free)
        local tm = num(c.wh:get_field("_ChargeTimer"))
        if tm and tm > 0 then c.wh:set_field("_ChargeTimer", tm + c.dt * (c.tune.gs_charge_k - 1.0)) end
    end,
}

-- Sword and Shield (1): sharpness doesn't drop. PROVEN: skipping consumeKireaji / consumeKireajiFromAttack (the hooks
-- below, gated on the master's handling object and its _Kireaji). Only here: the addresses the hooks compare with.
-- The "unguardable attacks can only be Perfect Guarded" rule is a later item and is not built here.
E[1] = {
    apply = function(c, st)
        local k = c.wh:get_field("_Kireaji")
        c.gate.kire_addr = k and k:get_address() or nil
    end,
    reset = function(st) end,
}

-- Dual Blades (2): a perfect dodge (evade) refills stamina, in and out of Demon Mode. Demon Mode's drain stays. The Demon
-- gauge doesn't drain in Archdemon: held at the highest value seen since Archdemon began (so no free fill).
-- Stamina write: cHunterStamina.setStamina(max), proven for Demon Mode in the 5.5 probe. The Demon gauge hold is
-- setNormalized(x, false), proven for a fill. Confirm both together: wp_db_probe.lua.
E[2] = {
    apply = function(c, st)
        local wh = c.wh
        if wh:call("get_IsKijinEnhancement") then
            local g = wh:call("get_KijinGauge")
            if g then
                local r = rate(g)
                if r > st.peak then st.peak = r
                elseif r < st.peak then fill(g, st.peak) end
            end
        else
            st.peak = 0.0
        end
    end,
    event = function(c, st, kind)
        -- 2026-12-16 in game: a DB perfect dodge (cJustDodgeFront) arrived as "counter", not "evade": it also reaches
        -- damageMikiriSuccess, and score pays the shared "dodge" group once, under whichever kind came first
        if kind == "evade" or kind == "counter" then refill_stamina(c.hunter, c.tune.db_stamina_share) end
    end,
}

-- Long Sword (3): the Spirit level doesn't decay (the level's countdown, AuraGauge, stays full), and every landed counter
-- (Foresight Slash / Iai Spirit Slash) takes the level straight to red and fills the Spirit gauge. Helm
-- Breaker still spends a level (consumeAuraLevel is untouched). PROVEN: set_AuraLevel, setNormalized(x, false) on both
-- gauges (the user saw red and full, 2026-12-16). NEW: that holding AuraGauge full stops the decay for good
-- (wp_ls_probe.lua).
E[3] = {
    apply = function(c, st)
        local wh = c.wh
        local lvl = num(wh:call("get_AuraLevel"))
        if lvl and lvl >= 2 then
            local ag = wh:call("get_AuraGauge")
            if ag and rate(ag) < 0.999 then fill(ag) end
        end
    end,
    -- 2026-12-16 (the user): both counters (Iai Spirit Slash, Foresight Slash) raise the level one step in the base game;
    -- in DT a landed counter takes it straight to RED from any level ("from any level to red instead of white > yellow >
    -- red in DT"), and the Spirit gauge fills. Helm Breaker still spends a level as normal.
    event = function(c, st, kind)
        if kind ~= "counter" then return end
        local wh = c.wh
        local lvl = num(wh:call("get_AuraLevel"))
        if not lvl or lvl < 1 then return end
        if lvl < c.tune.ls_max_level then wh:call("set_AuraLevel", c.tune.ls_max_level) end
        local ag = wh:call("get_AuraGauge")
        if ag then fill(ag) end
        local rg = wh:call("get_RenkiGauge")
        if rg then fill(rg, c.tune.ls_renki_fill) end
    end,
}

-- Hammer (4): charges k times as fast (the same method as the Great Sword, on cHunterWp04Handling._ChargeTimer: NEW, the
-- field exists in the type database at +0x170; wp_hammer_probe.lua), and a won offset gives max charge at once. PROVEN:
-- setChargeLevel(3) every frame while _ChargeTimer > 0 and the level is below 3. No extra stun.
E[4] = {
    apply = function(c, st)
        local wh = c.wh
        local tm = num(wh:get_field("_ChargeTimer"))
        local charging = tm and tm > 0
        if charging then wh:set_field("_ChargeTimer", tm + c.dt * (c.tune.hammer_charge_k - 1.0)) end
        -- 2026-12-16 timeline: the won offset's own animation (Wp04Action.cParrySuccess, cParryCloseMove) runs ~3.8 s, so
        -- the window only starts counting once it's over (the user's charge came 0.4 s after a window timed from the clash)
        local act = c.action
        if st.arm_until > c.t and type(act) == "string" and act:find("Wp04Action.cParry", 1, true) then
            st.arm_until = c.t + c.tune.hammer_offset_arm_s
        end
        if st.arm_until > c.t then
            if charging then
                st.seen_charge = true
                -- 2026-12-16 in game: setChargeLevel(3) after an offset didn't show (lv 3 still at 0.99 s): the level is
                -- worked out from _ChargeTimer (lv 2 at ~1.1, lv 3 at ~2.0, wp_hammer_probe.lua), so jump the timer there
                local tmx = c.tune.hammer_max_timer
                if tm < tmx then wh:set_field("_ChargeTimer", tmx); tm = tmx end
                local lv = num(wh:call("get_ChargeLv"))
                if lv and lv < 3 then wh:call("setChargeLevel", 3) end
            elseif st.seen_charge then
                st.arm_until, st.seen_charge = 0.0, false       -- that charge is over
            end
        end
    end,
    event = function(c, st, kind)
        if kind == "offset" then st.arm_until, st.seen_charge = c.t + c.tune.hammer_offset_arm_s, false end
    end,
    reset = function(st) st.arm_until, st.seen_charge = 0.0, false end,
}

-- Hunting Horn (5): song timers paused (the hook on cWp05MusicSkill.updateSkillTimer, PROVEN), a landed Offset Melody (offset)
-- refreshes every active song to full. NEW: that _SkillMaxTimer is the song's full length (wp_hh_probe.lua). Raw float
-- reads and writes at 0x20 + i * 4 (a System.Single[]'s data), as the 5.5 probe read them.
local HH_DATA = 0x20
E[5] = {
    apply = function(c, st)
        local sk = c.hunter:call("get_HunterSkill")
        local ms = sk and sk:get_field("_Wp05MusicSkill")
        if not ms then c.gate.sk_addr = nil; return end
        c.gate.sk_addr = ms:get_address()
        local timers, maxes = ms:get_field("_SkillTimer"), ms:get_field("_SkillMaxTimer")
        if not timers or not maxes then return end
        local n = num(timers:call("get_Length")) or 0
        if n > 96 then n = 96 end   -- the array has 59 entries in game (2026-12-16; songs seen at 1, 11, 18): was 32
        -- 2026-12-16 in game: a song already starts at its full length (180 / 120 s) without us, and the old "a timer
        -- that jumps up is a new song" rule filled every running song on DT's first frame (no previous values yet: a free
        -- refresh per DT). So only a landed Offset Melody refills the active songs now.
        if not st.refresh then return end
        st.refresh = false
        for i = 0, n - 1 do
            local off = HH_DATA + i * 4
            local cur = timers:read_float(off)
            local mx = maxes:read_float(off)
            if cur > 0 and mx > cur then timers:write_float(off, mx) end
        end
    end,
    event = function(c, st, kind)
        if kind == "offset" then st.refresh = true end
    end,
    reset = function(st) st.refresh = false; for i in pairs(st.prev) do st.prev[i] = nil end end,
}

-- Lance (6): Power Guard costs no stamina (PROVEN, lance_test.lua: stamina held at the highest value seen since the guard
-- began; only in the Power Guard actions since the 2026-12-16 probe), and a Perfect Guard refills stamina (the user's
-- design asked for less knockback, which the reaction hook can't reach; see apply / event).
E[6] = {
    apply = function(c, st)
        local name = c.action
        -- 2026-12-16 probe (wp_lance_probe.lua): Power Guard = cSuperGuardStart / Loop / Loop_AfterReaction / End plus
        -- cGuardReaction_PowerGuard (stamina 150 -> 0 in ~3 s without DT). Plain guards (cGuard, cGuardReaction_Small,
        -- 10 stamina a hit) and the Guard Dash stay paid for.
        if type(name) == "string" and (name:find("SuperGuard", 1, true) or name:find("PowerGuard", 1, true)) then
            local stam = c.hunter:call("get_HunterStamina")
            if stam then
                local v = num(stam:call("get_Stamina"))
                if v then
                    if not st.guarding then st.guarding, st.held = true, v end
                    if v > st.held then st.held = v elseif v < st.held then stam:call("setStamina", st.held) end
                end
            end
        else
            st.guarding, st.held = false, 0.0
        end
    end,
    -- 2026-12-16: a Perfect Guard (the `guard` bonus) refills stamina. It replaces "Perfect Guards knock you back one step
    -- less": the probe showed calcGuardReaction returns 1 (plain S) for a Perfect Guard (cGuardReaction_Tech is decided
    -- later, natively), so that step never fired; lance_step_families is empty now.
    event = function(c, st, kind)
        if kind == "guard" then
            refill_stamina(c.hunter, c.tune.lance_stamina_share)
            if st.guarding then st.held = 0.0 end      -- the hold follows the refilled value
        end
    end,
    reset = function(st) st.guarding, st.held = false, 0.0 end,
}

-- Gunlance (7): Wyvern's Fire fills x4 as fast. PROVEN (a frame adding gain * (k - 1) through set(Single, Boolean), x3
-- gave 0.0050 / s). Wyrmstake reloading itself is not built: its ammo wasn't found (the spec's fallback: Wyvern's Fire only).
E[7] = {
    apply = function(c, st)
        local g = c.wh:get_field("_RyuugekiGauge")
        local v = g and num(g:get_field("_Value"))
        if not v then return end
        local last = st.last
        if last and v > last then
            local nv = v + (v - last) * (c.tune.gl_gain_k - 1.0)
            if nv > c.tune.gl_max then nv = c.tune.gl_max end
            if nv > v then g:call(SET_VAL, nv, false); v = nv end
        end
        st.last = v
    end,
    reset = function(st) st.last = nil end,
}

-- Switch Axe (8): the Amped state is held (_SwordAwakeTimer back to its peak, PROVEN). Sword mode's PASSIVE drain of the
-- Switch gauge stops, but moves still SPEND it: a drop faster than M.TUNE.sa_spend_rate (share of the gauge per second) is a
-- spend and is accepted, a slower one is the passive drain and is given back. A landed counter / offset (Counter Rising
-- Slash, Offset Rising Slash) refills the gauge. NEW: the split between passive and spent (wp_sa_probe.lua); the spec's
-- fallback is sa_passive_keep = 0.5 (passive drain at half speed).
E[8] = {
    apply = function(c, st)
        local wh = c.wh
        hold_peak(wh, "_SwordAwakeTimer", st)
        local g = wh:get_field("_SlashGauge")
        if not g then return end
        local r = rate(g)
        if wh:get_field("_Mode") == 1 and st.last and r < st.last and c.dt > 0 then
            local drop = st.last - r
            if drop / c.dt < c.tune.sa_spend_rate then       -- passive: give back all but sa_passive_keep of it
                r = r + drop * (1.0 - c.tune.sa_passive_keep)
                fill(g, r)
            end
        end
        st.last = r
    end,
    event = function(c, st, kind)
        if kind ~= "counter" and kind ~= "offset" then return end
        local g = c.wh:get_field("_SlashGauge")
        if g then fill(g); st.last = 1.0 end
    end,
    reset = function(st) st.peak, st.last = 0.0, nil end,
}

-- Charge Blade (9): a Guard Point or Perfect Guard refills the phials (PROVEN: setNormalized(1.0) on _SwordBinNum); the
-- Element (shield) Boost is held (_ShieldEnhancedTimer back to its peak, PROVEN). Sword Boost is left to Boost.
E[9] = {
    apply = function(c, st) hold_peak(c.wh, "_ShieldEnhancedTimer", st) end,
    event = function(c, st, kind)
        if kind ~= "guard" and kind ~= "guardpoint" then return end
        local b = c.wh:get_field("_SwordBinNum")
        if b then b:call("setNormalized(System.Single)", 1.0) end
    end,
    reset = function(st) st.peak = 0.0 end,
}

-- Insect Glaive (10): extract timers paused (the hook on updateExtractTimer, PROVEN) and Kinsect stamina never runs out
-- (setNormalized(1.0, false), PROVEN as a fill). NEW: reaching the insect as hunter:get_Wp10Insect() (wp_ig_probe.lua).
E[10] = {
    apply = function(c, st)
        local ins = c.hunter:call("get_Wp10Insect")
        local sv = ins and ins:get_field("Stamina")
        if sv and rate(sv) < 0.999 then fill(sv) end
    end,
}

-- Bow (11): charging costs no stamina (the hook skipping requestUseStaminaContinuous on the master's stamina object,
-- PROVEN); dodges cost their normal amount (requestUseStaminaTrigger is not touched). A Discerning Dodge (evade) refills the
-- Trick Arrow gauge (PROVEN as a fill).
-- Review 2026-12-16 (a side-agent note): the continuous cost also pays for sprinting (PlayerCommonAction.cDash), so the
-- skip only opens while the current action is one of the Bow's own charging ones (aiming / charging), never a run, a
-- Charge Step or a dodge: running stays paid for.
local function bow_charging(name)
    if type(name) ~= "string" or not name:find("Wp11Action.", 1, true) then return false end
    if name:find("Step", 1, true) or name:find("Dodge", 1, true) or name:find("Run", 1, true) then return false end
    return name:find("Aim", 1, true) ~= nil or name:find("Charge", 1, true) ~= nil
end
M.bow_charging = bow_charging   -- for the tests

E[11] = {
    -- 2026-12-16: the base game's Discerning Dodge already refills stamina, the Trick Arrow gauge AND gives max charge
    -- (the user tested it), so DT has no dodge payout. The user's pick ("the draft"): the Trick Arrow gauge fills
    -- bow_gauge_k times as fast from landed shots (every rise is added again, as the Gunlance's Wyvern's Fire and the HBG's
    -- Ignition refill), capped at full. Plus charging costs no stamina (the gate below).
    apply = function(c, st)
        local g = c.wh:call("get_ArrowGauge")
        if g then
            local r = rate(g)
            local last = st.last
            if last and r > last and r < 0.999 then
                local nr = r + (r - last) * (c.tune.bow_gauge_k - 1.0)
                if nr > 1.0 then nr = 1.0 end
                fill(g, nr)
                r = nr
            end
            st.last = r
        end
        if not bow_charging(c.action) then c.gate.stam_addr = nil; return end
        local stam = c.hunter:call("get_HunterStamina")
        c.gate.stam_addr = stam and stam:get_address() or nil
    end,
    reset = function(st) st.last = nil end,
}

-- Heavy Bowgun (12): Ignition fires x1.5 as fast (the cShootGatling.doUpdate hook below, PROVEN) at the normal cost per shot
-- (no refund), and the gauge refills x2 as fast outside Ignition (a rise of _CurrentEnergy while not in Ignition is added
-- again). No fill on DT start. NEW: the refill write (wp_hbg_probe.lua).
E[12] = {
    apply = function(c, st)
        local wh = c.wh
        local info = wh:get_field("_EnergyBulletInfo")
        if not info then return end
        local e = num(info:get_field("_CurrentEnergy"))
        if not e then return end
        if not wh:get_field("_IsEnergyMode") then
            local last = st.last
            if last and e > last then
                local mx = num(info:call("get_MaxEnergy")) or 100.0
                local ne = e + (e - last) * (c.tune.hbg_refill_k - 1.0)
                if ne > mx then ne = mx end
                if ne > e then info:set_field("_CurrentEnergy", ne); e = ne end
            end
        end
        st.last = e
    end,
    reset = function(st) st.last = nil end,
}

-- Light Bowgun (13): Focus Blast ammo recovers x3 as fast. PROVEN: adding dt * (k - 1) to _CurrentReloadTime while
-- _Ammo < _MaxAmmo. The Rapid Fire gauge and the magazine are left alone.
E[13] = {
    apply = function(c, st)
        local w = c.wh:get_field("_WeakAmmoInfo")
        if not w then return end
        local ammo, mx = num(w:get_field("_Ammo")), num(w:get_field("_MaxAmmo"))
        local tm = num(w:get_field("_CurrentReloadTime"))
        if ammo and mx and tm and ammo < mx then w:set_field("_CurrentReloadTime", tm + c.dt * (c.tune.lbg_focus_k - 1.0)) end
    end,
}

M.ENTRIES = E

-- ---------------------------------------------------------------- state
local function new_state(id)
    local st = { peak = 0.0, last = nil, held = 0.0, guarding = false, arm_until = 0.0, seen_charge = false,
        refresh = false, prev = {} }
    return st
end

function M.new()
    local s = {
        running = false, wp = nil,         -- which weapon's effect runs now
        w = {},                            -- per-weapon state
        failed = {},                       -- a weapon that threw: off until Devil Trigger ends
        fails = {},                        -- (0.2.5) its throws: after MAX_FAILS off until its switch is cycled
        prev = {}, ctx_n = 0,              -- last bonus counts (per kind)
        t = 0.0,                           -- our own clock (sum of dt)
        wh_addr = nil, wh_ok = false,      -- the handling object last type-checked
        c = { hunter = nil, wh = nil, dt = 0.0, t = 0.0, action = nil, gate = nil, tune = M.TUNE },
        gate = { wp = nil, hunter_addr = nil, wh_addr = nil, kire_addr = nil, sk_addr = nil, stam_addr = nil, dt = 0.0 },
        hook_off = {},                     -- a hook that threw: off for good
        counts = { events = 0, skips = 0, reactions = 0, fire = 0 },   -- counters (tests, the menu)
        err = "",
    }
    for id = 0, 13 do s.w[id] = new_state(id) end
    s.c.gate = s.gate
    return s
end

local function clear_gate(g)
    g.wp, g.hunter_addr, g.wh_addr, g.kire_addr, g.sk_addr, g.stam_addr = nil, nil, nil, nil, nil, nil
end

local function reset_weapon(s, id)
    local st = s.w[id]
    if not st then return end
    st.peak, st.last, st.held, st.guarding = 0.0, nil, 0.0, false
    st.arm_until, st.seen_charge, st.refresh = 0.0, false, false
    local e = E[id]
    if e and e.reset then e.reset(st) end
end

-- everything off in this call: the gate shut, our bookkeeping dropped, the game's values left as they are
function M.stop(s)
    clear_gate(s.gate)          -- (pg_addr, the unguardable extra's gate, is set by update itself every frame)
    if s.running and s.wp then reset_weapon(s, s.wp) end
    s.running, s.wp = false, nil
end

M.MAX_FAILS = 3
local function fail(s, id, err)
    s.failed[id] = true
    s.fails[id] = (s.fails[id] or 0) + 1
    s.err = (M.SHORT[id] or "?") .. ": " .. tostring(err)
    clear_gate(s.gate)
    if log and log.error then log.error("[DHW] Devil Trigger weapon effect (" .. tostring(M.NAMES[id]) .. ") disabled: " .. tostring(err)) end
end

-- count each kind's increase since the last frame; the kinds that rose go to the entry's event once per increment
local function fire_events(s, bonus, entry, st, c)
    local prev = s.prev
    for i = 1, #M.KINDS do
        local k = M.KINDS[i]
        local n = bonus[k] or 0
        local p = prev[k] or 0
        prev[k] = n
        if n > p and entry and entry.event then
            local times = n - p
            if times > 3 then times = 3 end
            for _ = 1, times do
                s.counts.events = s.counts.events + 1
                local ok, err = pcall(entry.event, c, st, k)
                if not ok then return false, err end
            end
        end
    end
    return true
end

-- keep the counters in step while nothing runs (so switching an effect on doesn't replay old moves)
local function sync_events(s, bonus)
    if not bonus then return end
    for i = 1, #M.KINDS do
        local k = M.KINDS[i]
        s.prev[k] = bonus[k] or 0
    end
end

-- the weapon handling object and weapon id of a hunter (nil, nil if not available)
function M.read_handling(hunter)
    local wh = hunter:call("get_WeaponHandling")
    if not wh then return nil, nil end
    local wp = hunter:call("get_WeaponType")
    if type(wp) ~= "number" then
        local w = hunter:call("get_Weapon")
        wp = w and w:get_field("_WpType")
    end
    return wh, wp
end

-- ---------------------------------------------------------------- the frame
-- hunter: the master character or nil. wh / wp: its weapon handling object and weapon id (nil = read them here). on: DT is
-- on and its effects are allowed this frame. dt: seconds since the last frame. bonus: score's `bonus_n` (kind -> count).
-- v: the settings values (dt_wp_on, dt_wp_<short>). action: the master's current action class name (game.action_name).
function M.update(s, hunter, wh, wp, on, dt, bonus, v, action)
    if not s.synced and bonus then sync_events(s, bonus); s.synced = true end   -- old counts are never replayed
    local want = on and hunter ~= nil and v ~= nil and v.dt_wp_on == true
    -- the unguardable extra (checkGuard hook): the master is known even outside DT (to learn Guard Up); the gate
    -- opens only while DT runs, weapon effects are on and the extra's own switch is on
    s.master_addr = hunter and hunter:get_address() or nil   -- (no closure here: the frame makes no garbage)
    s.gate.pg_addr = (want and v.dt_wp_unguardable ~= false) and s.master_addr or nil
    if not want then
        if s.running then M.stop(s) end
        sync_events(s, bonus)
        local off = v ~= nil and not v.dt_wp_on
        for id in pairs(s.failed) do
            if off then s.fails[id] = nil end
            if (s.fails[id] or 0) < M.MAX_FAILS then s.failed[id] = nil end
        end
        return
    end
    if not wh then
        local ok, h, w = pcall(M.read_handling, hunter)
        if ok then wh, wp = h, w end
    end
    local entry = wp and E[wp]
    if not wh or not entry then
        if s.running then M.stop(s) end
        sync_events(s, bonus)
        return
    end
    if not v[M.SETTING[wp]] then
        s.failed[wp], s.fails[wp] = nil, nil
        if s.running then M.stop(s) end
        sync_events(s, bonus)
        return
    end
    if s.failed[wp] then sync_events(s, bonus); return end
    if dt ~= dt or dt < 0 then dt = 0.0 elseif dt > M.TUNE.max_dt then dt = M.TUNE.max_dt end
    s.t = s.t + dt
    if s.wp ~= wp then               -- a weapon change: the old one lets go, the new one starts clean
        if s.running and s.wp then reset_weapon(s, s.wp) end
        reset_weapon(s, wp)
        clear_gate(s.gate)
        s.wp = wp
    end
    -- the handling object must be this weapon's own class (checked once per object)
    local addr = wh:get_address()
    if addr ~= s.wh_addr then
        -- (0.2.4) also another weapon of the same type (the Seikret's second one): the first one's gauge peaks aren't its
        if s.wh_addr then reset_weapon(s, wp) end
        s.wh_addr = addr
        local ok, name = pcall(function() return wh:get_type_definition():get_full_name() end)
        s.wh_ok = ok and name == ("app.cHunterWp%02dHandling"):format(wp)
    end
    if not s.wh_ok then
        if s.running then M.stop(s) end
        sync_events(s, bonus)
        return
    end
    local g = s.gate
    g.wp, g.hunter_addr, g.wh_addr, g.dt = wp, hunter:get_address(), addr, dt
    s.running = true
    local c = s.c
    c.hunter, c.wh, c.dt, c.t, c.action = hunter, wh, dt, s.t, action
    local st = s.w[wp]
    local ok, err = true, nil
    if bonus then ok, err = fire_events(s, bonus, entry, st, c) end
    if ok and entry.apply then ok, err = pcall(entry.apply, c, st) end
    if not ok then fail(s, wp, err); s.running = false end
end

-- ---------------------------------------------------------------- hooks (installed once by the glue)
local function same_addr(args, addr)
    return sdk.to_int64(args[2]) == addr
end

-- a pre-hook that skips the original while the gate says so: g.wp == wp and `this` (args[2]) is the object whose address
-- the entry stored in g[key]. Every overload of the method is hooked.
local function install_skip(s, tdname, mname, wp, key)
    local td = sdk.find_type_definition(tdname)
    if not td or not td.get_methods then return 0 end
    local n = 0
    for _, m in ipairs(td:get_methods() or {}) do
        if m:get_name() == mname then
            sdk.hook(m, function(args)
                local g = s.gate
                if g.wp ~= wp or s.hook_off[mname] then return end
                local a = g[key]
                if not a then return end
                local ok, same = pcall(same_addr, args, a)
                if not ok then s.hook_off[mname] = true; return end
                if same then
                    s.counts.skips = s.counts.skips + 1
                    return sdk.PreHookResult.SKIP_ORIGINAL
                end
            end, nil)
            n = n + 1
        end
    end
    return n
end

-- Heavy Bowgun: the countdown to the next Ignition shot is sped up by dt * (k - 1) on the master's own sub action
local function gatling_pre(s, args)
    local g = s.gate
    local o = sdk.to_managed_object(args[2])
    local chara = o and o:call("get_Chara")
    if not chara or chara:get_address() ~= g.hunter_addr then return end
    local v = o:get_field("_ShootInterval")
    local k = s.c.tune.hbg_fire_k
    if type(v) == "number" and v > 0 and g.dt > 0 and k > 1.0 then
        local nv = v - g.dt * (k - 1.0)
        o:set_field("_ShootInterval", nv > 0 and nv or 0.0)
        s.counts.fire = s.counts.fire + 1
    end
end

-- Lance: a post-hook on calcGuardReaction. The pre half marks calls on the master's stock damage (in the hook's per-thread
-- storage); the post half steps the reaction down one inside a family of M.TUNE.lance_step_families.
local function reaction_mine(s, args)
    local sd = sdk.to_managed_object(args[2])
    local h = sd and sd:get_field("<Hunter>k__BackingField")
    return h ~= nil and h:get_address() == s.gate.hunter_addr
end

local function step_down(r)
    local fams = M.TUNE.lance_step_families
    for i = 1, #fams do
        local f = fams[i]
        if r > f[1] and r <= f[2] then return r - 1 end
    end
    return r
end

-- ---------------------------------------------------------------- unguardable attacks, Perfect Guard only (2026-12-16)
-- The user's extra for every weapon that can guard: during DT an attack that normally can't be guarded can be Perfect
-- Guarded, and only Perfect Guarded. Proven with the bridge prototype on the training dummy's strong attack (Great
-- Sword): cHunterStockDamage.checkGuard(HitInfo, cHunterDamageInfo) returns nothing, its result is the record's
-- _GuardReaction (0 none, 1-3 S / M / L, 4 / 5 TECHNICAL = Perfect). The attack's HitInfo.<AttackData> /
-- <DamageAttackData> (cAttackParamBase) carry _GuardType (2 UNABLE_GUARD, 3 SKILL_GUARD = Guard Up needed; the strong
-- attack was 3) and cAttackParamEm._IsTechGuardBreak (true on it). Before the game's check, while the master hunter is
-- in a guard action with a guard weapon in DT, those are set guardable (0 / false) for this one check and restored
-- after it; a result of 4 / 5 is kept, anything else is put back to 0 (not guarded): a plain guard still fails.
-- (Re-running checkGuard after a failed check did not work: it always gave 0.)
-- Guard Up: with the skill a type-3 attack is guarded plainly; DT reads the skill directly (below) and then leaves
-- type-3 attacks to the game. (A "learned" flag from seeing the game guard one was dropped 2026-12-16: it stuck after a
-- switch from a Guard Up Lance to a Charge Blade without it, and blocked the Perfect Guard there.)
M.GUARD_WP = { [0] = true, [1] = true, [6] = true, [7] = true, [9] = true, [12] = true }   -- GS, SnS, Lance, GL, CB, HBG

local function ug_flip(ad, rec, skip3)
    if not ad then return end
    local gt = ad:get_field("_GuardType")
    if gt ~= 2 and not (gt == 3 and not skip3) then return end
    local tb = ad:get_field("_IsTechGuardBreak")
    rec[#rec + 1] = ad; rec[#rec + 1] = gt; rec[#rec + 1] = tb == nil and "nil" or tb
    ad:set_field("_GuardType", 0)
    if tb ~= nil then ad:set_field("_IsTechGuardBreak", false) end
end

local function ug_pre(s, args, st)
    local sd = sdk.to_managed_object(args[2])
    local h = sd and sd:get_field("<Hunter>k__BackingField")
    if not h or h:get_address() ~= s.master_addr then return end
    local act = h:call("get_BaseActionController")
    act = act and act:call("get_CurrentAction")
    local an = act and act:get_type_definition():get_name()
    if type(an) ~= "string" or not an:find("Guard", 1, true) then return end
    local hi, di
    -- 2026-12-16 (0.2.1): only the two real arguments (HitInfo, cHunterDamageInfo), not 3..7
    for i = 3, 4 do
        local a = args[i]
        if a and (not sdk.is_managed_object or sdk.is_managed_object(a)) then
            local o = sdk.to_managed_object(a)
            local n = o and o:get_type_definition():get_full_name()
            if n == "app.HitInfo" then hi = o elseif n == "app.cHunterDamageInfo" then di = o end
        end
    end
    if not (hi and di) then return end
    local ad = hi:get_field("<AttackData>k__BackingField")
    local gt = ad and ad:get_field("_GuardType")
    local g = s.gate
    if not (g.pg_addr and g.pg_addr == s.master_addr) then return end      -- DT off, or the extra off
    local wh = h:call("get_WeaponHandling")
    local wp = wh and tonumber(wh:get_type_definition():get_full_name():match("Wp(%d%d)Handling"))
    if not (wp and M.GUARD_WP[wp]) then return end
    -- Guard Up, read directly (2026-12-16, in game on the Lance with a Shield Jewel): cHunterSkill
    -- getSkillGuardPowerDamageRateEnableGuard() 1.0 -> 0.9 and getSkillGuardPowerDamageRate() 1.0 -> 0.7 with it; the
    -- Guard skill's getters didn't move. Below 1 = the player has Guard Up: type-3 attacks are left to the game.
    local skip3 = false
    local sk = h:call("get_HunterSkill")
    local r = sk and sk:call("getSkillGuardPowerDamageRateEnableGuard")
    if type(r) == "number" and r < 0.999 then skip3 = true end
    -- (0.2.4) recorded before the first change, so an error half way still gets everything back (ug_restore)
    local rec = {}
    st.dhw_ug = rec
    ug_flip(ad, rec, skip3)
    local dad = hi:get_field("<DamageAttackData>k__BackingField")
    if dad and (not ad or dad:get_address() ~= ad:get_address()) then ug_flip(dad, rec, skip3) end
    if #rec > 0 then
        st.dhw_ug_stam = di:get_field("_GuardReactionForStamina")
        st.dhw_ug_di = di
    else
        st.dhw_ug = nil
    end
end

-- the attack's own values back, each under its own pcall: one failure must not leave the others changed
local function ug_restore(st)
    local rec = st.dhw_ug
    st.dhw_ug = nil
    for i = 1, rec and #rec or 0, 3 do
        pcall(rec[i].set_field, rec[i], "_GuardType", rec[i + 1])
        if rec[i + 2] ~= "nil" then pcall(rec[i].set_field, rec[i], "_IsTechGuardBreak", rec[i + 2]) end
    end
end

local function ug_post(s, st)
    if not st.dhw_ug then return end
    ug_restore(st)
    local di = st.dhw_ug_di
    st.dhw_ug_di = nil
    local r = di:get_field("_GuardReaction")
    if r == 4 or r == 5 then
        s.counts.perfect_unguardable = (s.counts.perfect_unguardable or 0) + 1
    else
        di:set_field("_GuardReaction", 0)
        di:set_field("_GuardReactionForStamina", st.dhw_ug_stam)
    end
end
M.ug_pre, M.ug_post, M.ug_restore = ug_pre, ug_post, ug_restore      -- for the tests

-- Returns how many hooks were installed. A failed one is the caller's to log; the others keep working.
function M.install_hooks(s)
    if not (sdk and sdk.hook and sdk.find_type_definition) then return 0 end
    local n = 0
    n = n + install_skip(s, "app.cHunterWeaponHandlingBase", "consumeKireaji", 1, "wh_addr")
    n = n + install_skip(s, "app.cHunterWeaponHandlingBase", "consumeKireajiFromAttack", 1, "wh_addr")
    n = n + install_skip(s, "app.cWeaponKireaji", "consumeKireaji", 1, "kire_addr")
    n = n + install_skip(s, "app.cWp05MusicSkill", "updateSkillTimer", 5, "sk_addr")
    n = n + install_skip(s, "app.cHunterWp10Handling", "updateExtractTimer", 10, "wh_addr")
    n = n + install_skip(s, "app.cHunterStamina", "requestUseStaminaContinuous", 11, "stam_addr")
    local td = sdk.find_type_definition("app.Wp12SubAction.cShootGatling")
    local m = td and td:get_method("doUpdate")
    if m then
        sdk.hook(m, function(args)
            if s.gate.wp ~= 12 or s.hook_off.gatling then return end
            local ok = pcall(gatling_pre, s, args)
            if not ok then s.hook_off.gatling = true end
        end, nil)
        n = n + 1
    end
    td = sdk.find_type_definition("app.cHunterStockDamage")
    m = td and td:get_method("calcGuardReaction")
    if m then
        sdk.hook(m, function(args)
            local st = thread.get_hook_storage()
            st.dhw_wp_guard = false
            if s.gate.wp ~= 6 or s.hook_off.reaction then return end
            local ok, mine = pcall(reaction_mine, s, args)
            if ok and mine then st.dhw_wp_guard = true elseif not ok then s.hook_off.reaction = true end
        end, function(retval)
            local st = thread.get_hook_storage()
            if st and st.dhw_wp_guard then
                st.dhw_wp_guard = false
                local r = sdk.to_int64(retval) & 0xffffffff
                local nr = step_down(r)
                if nr ~= r then
                    s.counts.reactions = s.counts.reactions + 1
                    return sdk.to_ptr(nr)
                end
            end
            return retval
        end)
        n = n + 1
    end
    m = td and td:get_method("checkGuard")
    if m then
        sdk.hook(m, function(args)
            local st = thread.get_hook_storage()
            st.dhw_ug = nil
            if s.hook_off.unguard or not s.master_addr then return end
            -- 2026-12-16 (0.2.1): the gate first (DT off or the extra off: nothing to do, no object work in the hook)
            if not (s.gate.pg_addr and s.gate.pg_addr == s.master_addr) then return end
            local ok = pcall(ug_pre, s, args, st)
            if not ok then
                ug_restore(st)
                s.hook_off.unguard = true
            end
        end, function(retval)
            local st = thread.get_hook_storage()
            if st and st.dhw_ug then
                local ok = pcall(ug_post, s, st)
                if not ok then s.hook_off.unguard = true end   -- (ug_post restores before anything that can fail)
            end
            return retval
        end)
        n = n + 1
    end
    return n
end

M.step_down = step_down      -- for the tests

return M
