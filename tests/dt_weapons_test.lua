-- dt_weapons.lua stub test (2026-12-16, B5.5): each weapon's effect writes only while DT is on + the master switch + its own
-- switch are on, for the master hunter and the right handling class; turning either switch off or DT off stops it at once;
-- skill moves (score's bonus_n) fire once per increment; the gated hooks do nothing unless the gate says so.
-- Run from .claude\dhw: lua54 tests\dt_weapons_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local DW = require("DevilHunterWilds.dt_weapons")
local S = require("DevilHunterWilds.settings")

local n, fails = 0, 0
local function check(cond, msg)
    n = n + 1
    if not cond then fails = fails + 1; print("FAIL " .. msg) end
end
local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-4 end

-- ---------------------------------------------------------------- fakes
local base_cache = {}
local function base(name)
    local b = base_cache[name]
    if not b then b = name:match("^[%w_]+"); base_cache[name] = b end
    return b
end

-- a fake managed object: f = fields, m = methods (name -> function(self, ...)), `writes` counts set_field / write calls
local function mk(typename, f, m, addr)
    local o = { f = f or {}, m = m or {}, typename = typename, writes = 0, calls = {}, addr = addr or 1 }
    function o:get_field(k) return self.f[k] end
    function o:set_field(k, v) self.f[k] = v; self.writes = self.writes + 1 end
    function o:get_address() return self.addr end
    function o:get_type_definition()
        local t = self.typename
        return { get_full_name = function() return t end }
    end
    function o:call(name, ...)
        local b = base(name)
        self.calls[b] = (self.calls[b] or 0) + 1
        local fn = self.m[b]
        if fn then return fn(self, ...) end
        if b:sub(1, 4) == "get_" then return self.f[b:sub(5)] end
        return nil
    end
    return o
end

-- cValueHolderF / cValueHolder: _Value out of max
local function holder(v, mx)
    local o = mk("app.cValueHolderF", { _Value = v }, nil)
    o.m.calcValueRate = function(self) return self.f._Value / mx end
    o.m.setNormalized = function(self, x) self.f._Value = x * mx; self.writes = self.writes + 1 end
    o.m.set = function(self, x) self.f._Value = x; self.writes = self.writes + 1 end
    return o
end

local function stamina(cur, mx, addr)
    local o = mk("app.cHunterStamina", { Stamina = cur, MaxStamina = mx }, nil, addr or 500)
    o.m.setStamina = function(self, x) self.f.Stamina = x; self.writes = self.writes + 1 end
    return o
end

local function hunter_of(st, extra)
    local h = mk("app.HunterCharacter", {}, { get_HunterStamina = function() return st end }, 42)
    for k, v in pairs(extra or {}) do h.m[k] = v end
    return h
end

local function settings_v(over)
    local v = { dt_wp_on = true }
    for id = 0, 13 do v[DW.SETTING[id]] = true end
    for k, x in pairs(over or {}) do v[k] = x end
    return v
end

-- one frame helper: update with the weapon id, on, dt 0.01 and the bonus table
local function frame(s, h, wh, wp, on, bonus, v, action, dt)
    DW.update(s, h, wh, wp, on, dt or 0.01, bonus or {}, v or settings_v(), action)
end

-- ---------------------------------------------------------------- settings: one switch per weapon, defaults on
check(S.DEFAULTS.dt_wp_on == true, "settings: the master switch defaults on")
for id = 0, 13 do
    check(S.DEFAULTS[DW.SETTING[id]] == true, "settings: switch for " .. DW.NAMES[id] .. " defaults on")
end
local src = io.open("src/reframework/autorun/DevilHunterWilds/settings.lua"):read("a")
for id = 0, 13 do
    check(src:find('"' .. DW.SETTING[id] .. '", "' .. DW.NAMES[id] .. '", "', 1, true), "settings: a labelled row with a tooltip for " .. DW.NAMES[id])
end
check(#DW.SHORT + 1 == 14, "14 weapon ids")

-- ---------------------------------------------------------------- Great Sword: the gate (on, master switch, own switch, class)
do
    local h = hunter_of(stamina(100, 100))
    local wh = mk("app.cHunterWp00Handling", { _ChargeTimer = 0.5 })
    local s = DW.new()
    frame(s, h, wh, 0, false)
    check(wh.writes == 0, "GS: DT off writes nothing")
    frame(s, h, wh, 0, true)
    check(wh.writes == 1 and near(wh.f._ChargeTimer, 0.5 + 0.01), "GS: x2 adds dt to the charge timer (0.5 -> 0.51)")
    do
        local wh2 = mk("app.cHunterWp00Handling", { _ChargeTimer = 2.4, _ChargeLevel = 3 })
        frame(DW.new(), h, wh2, 0, true)
        check(near(wh2.f._ChargeTimer, 2.41), "GS: past max level it stays x2 (the sweet spot shrinks with the charge, the user's call)")
    end
    wh.f._ChargeTimer = 0.0
    frame(s, h, wh, 0, true)
    check(wh.writes == 1, "GS: no charge, no write")
    wh.f._ChargeTimer = 0.5
    frame(s, h, wh, 0, true, nil, settings_v({ dt_wp_on = false }))
    check(wh.writes == 1 and not s.running and s.gate.wp == nil, "GS: master switch off stops it at once")
    frame(s, h, wh, 0, true, nil, settings_v({ dt_wp_gs = false }))
    check(wh.writes == 1 and not s.running, "GS: its own switch off stops it at once")
    frame(s, h, wh, 0, true)
    check(wh.writes == 2, "GS: switched back on, it runs again")
    frame(s, h, wh, 0, false)
    check(wh.writes == 2 and not s.running, "GS: DT ending stops it in that call")
    frame(s, nil, wh, 0, true)
    check(wh.writes == 2, "GS: no hunter, no write")
    local other = mk("app.cHunterWp04Handling", { _ChargeTimer = 0.5 })
    local s2 = DW.new()
    frame(s2, h, other, 0, true)
    check(other.writes == 0, "GS: a handling object of another class is left alone")
    frame(s, h, wh, 5, true, nil, settings_v({ dt_wp_hh = false }))
    check(wh.writes == 2, "weapon id without a matching handling object: no write")
    frame(s, h, wh, 99, true)
    check(wh.writes == 2 and not s.running, "unknown weapon id: nothing runs")
    -- a weapon that throws stays off until its switch is cycled
    local bad = mk("app.cHunterWp00Handling", {})
    bad.get_field = function() error("boom") end
    local s3 = DW.new()
    frame(s3, h, bad, 0, true)
    check(s3.failed[0] and s3.err:find("boom"), "a throwing weapon is switched off and the error kept")
    frame(s3, h, wh, 0, true)
    check(wh.writes == 2, "...and stays off")
    frame(s3, h, wh, 0, true, nil, settings_v({ dt_wp_gs = false }))
    frame(s3, h, wh, 0, true)
    check(wh.writes == 3, "...until its switch is cycled")
    -- 0.2.5: or until the next Devil Trigger, unless it threw MAX_FAILS times
    local s4 = DW.new()
    for i = 1, DW.MAX_FAILS do
        frame(s4, h, bad, 0, true); check(s4.failed[0], "throw " .. i)
        frame(s4, h, bad, 0, false)
        check((s4.failed[0] ~= nil) == (i == DW.MAX_FAILS), "Devil Trigger over: another chance until the last throw")
    end
    frame(s4, h, wh, 0, true, nil, settings_v({ dt_wp_gs = false })); check(not s4.failed[0] and not s4.fails[0], "its switch clears the count")
end

-- ---------------------------------------------------------------- skill events: once per increment
do
    local h = hunter_of(stamina(100, 100))
    local ag = holder(50, 135)
    local rg = holder(10, 100)
    local wh = mk("app.cHunterWp03Handling", { }, {
        get_AuraLevel = function(self) return self.f.lvl end, set_AuraLevel = function(self, l) self.f.lvl = l end,
        get_AuraGauge = function() return ag end, get_RenkiGauge = function() return rg end })
    wh.f.lvl = 2
    local s = DW.new()
    local bonus = { counter = 5 }
    frame(s, h, wh, 3, false, bonus)      -- counters seen while off are not replayed
    frame(s, h, wh, 3, true, bonus)
    check(wh.f.lvl == 2, "LS: old counters are not replayed when DT starts")
    check(near(ag.f._Value, 135), "LS: the level's countdown is held full (50 -> 135)")
    -- 2026-12-16: the base game's counters already raise the level one step; DT adds no step (it doubled them)
    bonus.counter = 6
    frame(s, h, wh, 3, true, bonus, nil, "Wp03Action.cMikiriSlash")
    check(wh.f.lvl == 4, "LS: a landed counter in DT takes white straight to red")
    check(near(rg.f._Value, 100), "LS: and fills the Spirit gauge")
    wh.f.lvl = 3
    bonus.counter = 7
    frame(s, h, wh, 3, true, bonus, nil, "Wp03Action.cIaiKijinSlashYellow")
    check(wh.f.lvl == 4, "LS: from yellow too")
    frame(s, h, wh, 3, true, bonus)
    wh.f.lvl = 2
    frame(s, h, wh, 3, true, bonus)
    check(wh.f.lvl == 2, "LS: the same count again does nothing")
    bonus.evade = 3
    frame(s, h, wh, 3, true, bonus)
    check(wh.f.lvl == 2, "LS: only counters count")
    wh.f.lvl = 1
    bonus.counter = 8
    frame(s, h, wh, 3, true, bonus)
    check(wh.f.lvl == 4, "LS: from no level, red")
    wh.f.lvl = 2
    -- DT off: nothing
    wh.f.lvl = 2; ag.f._Value = 10
    frame(s, h, wh, 3, false, bonus)
    check(wh.f.lvl == 2 and near(ag.f._Value, 10), "LS: DT off writes nothing")
    wh.f.lvl = 1; ag.f._Value = 10
    frame(s, h, wh, 3, true, bonus)
    check(near(ag.f._Value, 10), "LS: no level, no countdown held")
end

-- ---------------------------------------------------------------- Dual Blades
do
    local st = stamina(10, 100)
    local h = hunter_of(st)
    local gauge = holder(0.8, 1.0)
    local wh = mk("app.cHunterWp02Handling", { }, { get_IsKijinEnhancement = function(self) return self.f.arch end,
        get_KijinGauge = function() return gauge end })
    local s = DW.new()
    local bonus = {}
    frame(s, h, wh, 2, true, bonus)
    bonus.evade = 1
    frame(s, h, wh, 2, true, bonus)
    check(near(st.f.Stamina, 100), "DB: a perfect dodge refills stamina")
    st.f.Stamina = 10
    bonus.guard = 1; bonus.offset = 1
    frame(s, h, wh, 2, true, bonus)
    check(near(st.f.Stamina, 10), "DB: other moves don't refill it")
    bonus.counter = 1     -- in game a DB perfect dodge arrives as "counter" (2026-12-16)
    frame(s, h, wh, 2, true, bonus)
    check(near(st.f.Stamina, 100), "DB: a perfect dodge counted as a counter refills it too")
    st.f.Stamina = 10
    st.f.Stamina = 10; bonus.evade = 2
    frame(s, h, wh, 2, false, bonus)
    check(near(st.f.Stamina, 10), "DB: DT off, no refill")
    -- Archdemon: the gauge is held at its peak
    wh.f.arch = true
    frame(s, h, wh, 2, true, bonus)
    gauge.f._Value = 0.5
    frame(s, h, wh, 2, true, bonus)
    check(near(gauge.f._Value, 0.8), "DB: Archdemon's gauge stays at the level it started at")
    wh.f.arch = false
    gauge.f._Value = 0.2
    frame(s, h, wh, 2, true, bonus)
    check(near(gauge.f._Value, 0.2), "DB: outside Archdemon the gauge is untouched (no free fill)")
end

-- ---------------------------------------------------------------- Hammer
do
    local h = hunter_of(stamina(100, 100))
    local wh = mk("app.cHunterWp04Handling", { _ChargeTimer = 0.3, lv = 1 }, { setChargeLevel = function(self, l) self.f.lv = l end,
        get_ChargeLv = function(self) return self.f.lv end })
    local s = DW.new()
    local bonus = {}
    frame(s, h, wh, 4, true, bonus)
    check(near(wh.f._ChargeTimer, 0.31) and wh.f.lv == 1, "Hammer: charges x2, level untouched without an offset")
    bonus.offset = 1
    frame(s, h, wh, 4, true, bonus)
    check(wh.f.lv == 3 and wh.f._ChargeTimer >= 2.05, "Hammer: a won offset gives max charge at once (timer jumped to max)")
    wh.f.lv = 1
    frame(s, h, wh, 4, true, bonus)
    check(wh.f.lv == 3, "Hammer: written every frame while the charge lasts")
    wh.f._ChargeTimer = 0.0
    wh.f.lv = 1
    frame(s, h, wh, 4, true, bonus)
    frame(s, h, wh, 4, true, bonus)
    wh.f._ChargeTimer = 0.3
    frame(s, h, wh, 4, true, bonus)
    check(wh.f.lv == 1, "Hammer: the offset gift ends with that charge")
    bonus.offset = 2
    frame(s, h, wh, 4, false, bonus)
    wh.f._ChargeTimer = 0.3
    frame(s, h, wh, 4, false, bonus)
    check(wh.f.lv == 1 and near(wh.f._ChargeTimer, 0.3), "Hammer: DT off, nothing")

    -- the offset's own animation (~3.8 s in game) doesn't use up the window
    local s3 = DW.new()
    local b3 = { offset = 0 }
    wh.f._ChargeTimer, wh.f.lv = 0.0, 0
    frame(s3, h, wh, 4, true, b3, nil, "Wp04Action.cFullSwing", 0.1)
    b3.offset = 1
    for _ = 1, 50 do frame(s3, h, wh, 4, true, b3, nil, "Wp04Action.cParrySuccess", 0.1) end   -- 5 s of clash animation
    for _ = 1, 20 do frame(s3, h, wh, 4, true, b3, nil, "Wp04Action.cChargeStartRun", 0.1) end  -- 2 s after it
    wh.f._ChargeTimer = 0.03
    frame(s3, h, wh, 4, true, b3, nil, "Wp04Action.cChargeStartRun", 0.1)
    check(wh.f.lv == 3 and wh.f._ChargeTimer >= 2.05, "Hammer: the window counts from the end of the offset animation")
    for _ = 1, 50 do frame(s3, h, wh, 4, true, b3, nil, "Wp04Action.cIdle", 0.1) end
    local s4 = DW.new()
    local b4 = { offset = 0 }
    wh.f._ChargeTimer, wh.f.lv = 0.0, 0
    frame(s4, h, wh, 4, true, b4, nil, "Wp04Action.cFullSwing", 0.1)
    b4.offset = 1
    frame(s4, h, wh, 4, true, b4, nil, "Wp04Action.cParrySuccess", 0.1)
    for _ = 1, 45 do frame(s4, h, wh, 4, true, b4, nil, "Wp04Action.cIdle", 0.1) end            -- 4.5 s idle after it
    wh.f._ChargeTimer, wh.f.lv = 0.03, 1
    frame(s4, h, wh, 4, true, b4, nil, "Wp04Action.cChargeStartRun", 0.1)
    check(wh.f.lv == 1, "Hammer: a charge started after the window is normal")
end

-- ---------------------------------------------------------------- Hunting Horn
do
    local h = mk("app.HunterCharacter", {}, nil, 42)
    local data = { [0] = 0.0, 0.0, 0.0 }
    local timers = mk("System.Single[]", {}, { get_Length = function() return 3 end })
    local maxes = mk("System.Single[]", {}, { get_Length = function() return 3 end })
    local tv, mv = { [0] = 0.0, 0.0, 0.0 }, { [0] = 0.0, 0.0, 0.0 }
    function timers:read_float(off) return tv[(off - 0x20) // 4] end
    function timers:write_float(off, x) tv[(off - 0x20) // 4] = x; self.writes = self.writes + 1 end
    function maxes:read_float(off) return mv[(off - 0x20) // 4] end
    local ms = mk("app.cWp05MusicSkill", { _SkillTimer = timers, _SkillMaxTimer = maxes }, nil, 777)
    local sk = mk("app.cHunterSkill", { _Wp05MusicSkill = ms })
    h.m.get_HunterSkill = function() return sk end
    local wh = mk("app.cHunterWp05Handling", {})
    local s = DW.new()
    local bonus = {}
    frame(s, h, wh, 5, true, bonus)
    check(s.gate.sk_addr == 777 and s.gate.wp == 5, "HH: the gate holds the song object's address")
    -- a song already running when DT starts (or a jump up) is NOT filled: only an Offset Melody refills (in game 2026-12-16
    -- the old rule filled every song on DT's first frame)
    tv[1], mv[1] = 120.0, 180.0
    frame(s, h, wh, 5, true, bonus)
    check(near(tv[1], 120.0), "HH: DT starting doesn't fill running songs")
    tv[1] = 179.0; mv[1] = 180.0
    frame(s, h, wh, 5, true, bonus)
    check(near(tv[1], 179.0), "HH: a falling timer is left alone (the hook pauses it)")
    tv[0], mv[0] = 50.0, 100.0
    frame(s, h, wh, 5, true, bonus)   -- new song at index 0 (rises from 0)
    tv[0] = 50.0; tv[1] = 100.0; mv[1] = 180.0
    bonus.offset = 1
    frame(s, h, wh, 5, true, bonus)
    check(near(tv[0], 100.0) and near(tv[1], 180.0), "HH: an Offset Melody refreshes every active song")
    check(near(tv[2], 0.0), "HH: songs that aren't playing stay at 0")
    frame(s, h, wh, 5, false, bonus)
    check(s.gate.sk_addr == nil and s.gate.wp == nil, "HH: DT off shuts the gate")
end

-- ---------------------------------------------------------------- Lance
do
    local st = stamina(80, 100)
    local h = hunter_of(st)
    local wh = mk("app.cHunterWp06Handling", {})
    local s = DW.new()
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cSuperGuardLoop")
    st.f.Stamina = 60
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cSuperGuardLoop")
    check(near(st.f.Stamina, 80), "Lance: Power Guard doesn't lower stamina")
    st.f.Stamina = 90
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cGuardReaction_PowerGuard")
    st.f.Stamina = 85
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cSuperGuardLoop_AfterReaction")
    check(near(st.f.Stamina, 90), "Lance: recovery during Power Guard counts, the drop is undone (reaction included)")
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cGuard")
    st.f.Stamina = 50
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cGuardReaction_Small")
    check(near(st.f.Stamina, 50), "Lance: a plain guard costs the normal amount")
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cGuardDashFront")
    st.f.Stamina = 40
    frame(s, h, wh, 6, true, {}, nil, "Wp06Action.cGuardDashFront")
    check(near(st.f.Stamina, 40), "Lance: a Guard Dash costs the normal amount")
    local bonus = { guard = 0 }
    frame(s, h, wh, 6, true, bonus, nil, "Wp06Action.cGuard")
    bonus.guard = 1
    frame(s, h, wh, 6, true, bonus, nil, "Wp06Action.cGuardReaction_Tech")
    check(near(st.f.Stamina, 100), "Lance: a Perfect Guard refills stamina")
    st.f.Stamina = 30; bonus.evade = 1
    frame(s, h, wh, 6, true, bonus, nil, "Wp06Action.cMove")
    check(near(st.f.Stamina, 30), "Lance: other skill moves don't")
    frame(s, h, wh, 6, true, bonus, nil, "Wp06Action.cSuperGuardLoop")
    st.f.Stamina = 10
    frame(s, h, wh, 6, false, bonus, nil, "Wp06Action.cSuperGuardLoop")
    check(near(st.f.Stamina, 10), "Lance: DT off, no hold")
    bonus.guard = 2
    frame(s, h, wh, 6, false, bonus, nil, "Wp06Action.cGuard")
    check(near(st.f.Stamina, 10), "Lance: DT off, no refill")
    check(DW.step_down(5) == 5 and DW.step_down(10) == 10 and DW.step_down(12) == 12, "Lance: no reaction is stepped (families empty)")
end

-- ---------------------------------------------------------------- Gunlance
do
    local h = hunter_of(stamina(100, 100))
    local g = holder(0.5, 2.0)
    local wh = mk("app.cHunterWp07Handling", { _RyuugekiGauge = g })
    local s = DW.new()
    frame(s, h, wh, 7, true)
    g.f._Value = 0.51                       -- the game adds 0.01
    frame(s, h, wh, 7, true)
    check(near(g.f._Value, 0.54), "GL: a rise of 0.01 counts x4")
    frame(s, h, wh, 7, true)
    check(near(g.f._Value, 0.54), "GL: our own write is not multiplied again")
    g.f._Value = 0.2
    frame(s, h, wh, 7, true)
    check(near(g.f._Value, 0.2), "GL: a drop (a shot) is left alone")
    g.f._Value = 1.0
    frame(s, h, wh, 7, true)
    check(near(g.f._Value, 2.0), "GL: capped at two shots")
    g.f._Value = 0.3
    frame(s, h, wh, 7, false)
    g.f._Value = 0.4
    frame(s, h, wh, 7, false)
    check(near(g.f._Value, 0.4), "GL: DT off, nothing")
end

-- ---------------------------------------------------------------- Switch Axe
do
    local h = hunter_of(stamina(100, 100))
    local g = holder(1.0, 1.0)
    local wh = mk("app.cHunterWp08Handling", { _SlashGauge = g, _Mode = 1, _SwordAwakeTimer = 45.0 })
    local s = DW.new()
    local bonus = {}
    frame(s, h, wh, 8, true, bonus)
    g.f._Value = 1.0 - 0.0001               -- passive: 0.0001 in 0.01 s = 1 % / s
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 1.0), "SA: the passive drain of sword mode is given back")
    g.f._Value = 0.7                        -- a move spends 0.3 in one frame
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 0.7), "SA: a spent amount is accepted")
    g.f._Value = 0.7 - 0.0001
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 0.7), "SA: passive again from the new level")
    wh.f._Mode = 0
    g.f._Value = 0.6999
    frame(s, h, wh, 8, true, bonus)
    wh.f._Mode = 1
    check(near(g.f._Value, 0.6999), "SA: axe mode is left alone")
    bonus.counter = 1
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 1.0), "SA: a landed counter refills the Switch gauge")
    bonus.offset = 1; g.f._Value = 0.1
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 1.0), "SA: an offset refills it too")
    bonus.evade = 1; g.f._Value = 0.1
    frame(s, h, wh, 8, true, bonus)
    check(near(g.f._Value, 0.1), "SA: an evade does not")
    wh.f._SwordAwakeTimer = 40.0
    frame(s, h, wh, 8, true, bonus)
    check(near(wh.f._SwordAwakeTimer, 45.0), "SA: the Amped state is held at its peak")
    wh.f._SwordAwakeTimer = 0.0
    frame(s, h, wh, 8, true, bonus)
    check(near(wh.f._SwordAwakeTimer, 0.0), "SA: not Amped, not written")
    wh.f._SwordAwakeTimer = 30.0
    frame(s, h, wh, 8, true, bonus)
    check(near(wh.f._SwordAwakeTimer, 30.0), "SA: a new Amped state holds its own peak")
    -- the half-speed fallback
    DW.TUNE.sa_passive_keep = 0.5
    local s2 = DW.new()
    g.f._Value = 1.0
    frame(s2, h, wh, 8, true, {})
    g.f._Value = 0.9999
    frame(s2, h, wh, 8, true, {})
    check(near(g.f._Value, 0.99995), "SA: fallback keeps half of the passive drain")
    DW.TUNE.sa_passive_keep = 0.0
end

-- ---------------------------------------------------------------- Charge Blade
do
    local h = hunter_of(stamina(100, 100))
    local bins = holder(3, 10)
    local wh = mk("app.cHunterWp09Handling", { _SwordBinNum = bins, _ShieldEnhancedTimer = 125.0 })
    local s = DW.new()
    local bonus = {}
    frame(s, h, wh, 9, true, bonus)
    bonus.guardpoint = 1
    frame(s, h, wh, 9, true, bonus)
    check(near(bins.f._Value, 10), "CB: a Guard Point refills the phials")
    bins.f._Value = 2
    bonus.guard = 1
    frame(s, h, wh, 9, true, bonus)
    check(near(bins.f._Value, 10), "CB: a Perfect Guard refills them too")
    bins.f._Value = 2
    bonus.evade = 1; bonus.counter = 1
    frame(s, h, wh, 9, true, bonus)
    check(near(bins.f._Value, 2), "CB: other moves don't")
    bonus.guard = 2
    frame(s, h, wh, 9, false, bonus)
    check(near(bins.f._Value, 2), "CB: DT off, no refill")
    wh.f._ShieldEnhancedTimer = 125.0
    frame(s, h, wh, 9, true, bonus)
    wh.f._ShieldEnhancedTimer = 100.0
    frame(s, h, wh, 9, true, bonus)
    check(near(wh.f._ShieldEnhancedTimer, 125.0), "CB: the Element boost is held at its peak")
end

-- ---------------------------------------------------------------- Insect Glaive, Bow
do
    local kin = holder(10, 100)
    local ins = mk("app.Wp10Insect", { Stamina = kin }, nil, 9)
    local h = hunter_of(stamina(100, 100), { get_Wp10Insect = function() return ins end })
    local wh = mk("app.cHunterWp10Handling", {}, nil, 321)
    local s = DW.new()
    frame(s, h, wh, 10, true)
    check(near(kin.f._Value, 100) and s.gate.wh_addr == 321, "IG: Kinsect stamina is refilled; the gate holds the handling address")
    kin.f._Value = 5
    frame(s, h, wh, 10, false)
    check(near(kin.f._Value, 5) and s.gate.wp == nil, "IG: DT off, nothing, gate shut")

    local arrow = holder(0.2, 1.0)
    local st = stamina(100, 100)
    local hb = hunter_of(st)
    local wb = mk("app.cHunterWp11Handling", {}, { get_ArrowGauge = function() return arrow end })
    local s2 = DW.new()
    local bonus = {}
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cAimIdle")
    check(s2.gate.stam_addr == 500, "Bow: the gate holds the master's stamina object while charging")
    frame(s2, hb, wb, 11, true, bonus, nil, "PlayerCommonAction.cDash")
    check(s2.gate.stam_addr == nil, "Bow: sprinting isn't free (gate shut)")
    check(DW.bow_charging("Wp11Action.cAimWalk") and DW.bow_charging("Wp11Action.cSpecialCharge")
        and not DW.bow_charging("Wp11Action.cChargeStepFront") and not DW.bow_charging("Wp11Action.cChargeRun")
        and not DW.bow_charging("Wp11Action.cChargeDodgeBack") and not DW.bow_charging("Wp11Action.cMove")
        and not DW.bow_charging(nil), "Bow: only aiming / charging actions count")
    check(near(arrow.f._Value, 0.2), "Bow: nothing written without a dodge")
    -- the base game's Discerning Dodge already refills stamina, the gauge and gives max charge: no dodge payout in DT.
    -- Instead the Trick Arrow gauge fills x2 from landed shots (the user's pick, 2026-12-16)
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cAimIdle")          -- records 0.2
    check(near(arrow.f._Value, 0.2), "Bow: no rise, no write")
    arrow.f._Value = 0.3
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cShotMaxLv")
    check(near(arrow.f._Value, 0.4), "Bow: a +0.1 gain from a hit counts twice (0.3 -> 0.4)")
    arrow.f._Value = 0.35
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cAimIdle")
    check(near(arrow.f._Value, 0.35), "Bow: spending the gauge is left alone")
    arrow.f._Value = 0.95
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cAimIdle")
    check(near(arrow.f._Value, 1.0), "Bow: a big gain doubled is capped at full (0.35 -> 0.95 -> 1.0)")
    bonus.counter = 5
    arrow.f._Value = 0.5
    frame(s2, hb, wb, 11, true, bonus, nil, "Wp11Action.cJustDodge")
    arrow.f._Value = 0.5
    frame(s2, hb, wb, 11, false, bonus, nil, "Wp11Action.cAimIdle")
    arrow.f._Value = 0.7
    frame(s2, hb, wb, 11, false, bonus, nil, "Wp11Action.cAimIdle")
    check(near(arrow.f._Value, 0.7), "Bow: DT off, gains are not doubled")
end

-- ---------------------------------------------------------------- Heavy Bowgun / Light Bowgun
do
    local h = hunter_of(stamina(100, 100), {})
    local info = mk("app.Wp12Def.cEnergyBulletInfo", { _CurrentEnergy = 20.0 }, { get_MaxEnergy = function() return 100.0 end })
    local wh = mk("app.cHunterWp12Handling", { _EnergyBulletInfo = info, _IsEnergyMode = false })
    local s = DW.new()
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 20.0), "HBG: no fill on DT start")
    info.f._CurrentEnergy = 21.0
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 22.0), "HBG: a rise outside Ignition is added again (x2)")
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 22.0), "HBG: and only once")
    wh.f._IsEnergyMode = true
    info.f._CurrentEnergy = 50.0
    frame(s, h, wh, 12, true)
    info.f._CurrentEnergy = 47.5
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 47.5), "HBG: in Ignition each shot costs its full 2.5 (no refund)")
    info.f._CurrentEnergy = 50.0
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 50.0), "HBG: no refill bonus inside Ignition")
    wh.f._IsEnergyMode = false
    info.f._CurrentEnergy = 10.0
    frame(s, h, wh, 12, true)
    info.f._CurrentEnergy = 80.0
    frame(s, h, wh, 12, true)
    check(near(info.f._CurrentEnergy, 100.0), "HBG: capped at the maximum")
    info.f._CurrentEnergy = 10.0
    frame(s, h, wh, 12, false)
    info.f._CurrentEnergy = 20.0
    frame(s, h, wh, 12, false)
    check(near(info.f._CurrentEnergy, 20.0), "HBG: DT off, nothing")

    local w = mk("app.Wp13Def.cWeakAmmoInfo", { _Ammo = 1, _MaxAmmo = 3, _CurrentReloadTime = 5.0 })
    local lb = mk("app.cHunterWp13Handling", { _WeakAmmoInfo = w })
    local s2 = DW.new()
    frame(s2, h, lb, 13, true)
    check(near(w.f._CurrentReloadTime, 5.02), "LBG: Focus Blast recovery x3 (dt * 2 added)")
    w.f._Ammo = 3
    frame(s2, h, lb, 13, true)
    check(near(w.f._CurrentReloadTime, 5.02), "LBG: a full Focus Blast stock isn't touched")
    w.f._Ammo = 0
    frame(s2, h, lb, 13, false)
    check(near(w.f._CurrentReloadTime, 5.02), "LBG: DT off, nothing")
end

-- ---------------------------------------------------------------- the gated hooks
local hooks, types, storage = {}, {}, {}
sdk = {
    PreHookResult = { SKIP_ORIGINAL = "SKIP" },
    find_type_definition = function(name) return types[name] end,
    hook = function(m, pre, post) hooks[#hooks + 1] = { name = m.name, owner = m.owner, pre = pre, post = post } end,
    to_int64 = function(x) if type(x) == "table" then return x.addr end return x end,
    to_managed_object = function(x) return x end,
    to_ptr = function(x) return x end,
}
thread = { get_hook_storage = function() return storage end }
local function add_type(name, methods)
    local td = { methods = {} }
    for _, mn in ipairs(methods) do
        local m = { name = mn, owner = name }
        function m:get_name() return self.name end
        td.methods[#td.methods + 1] = m
    end
    function td:get_methods() return self.methods end
    function td:get_method(mn) for _, m in ipairs(self.methods) do if m.name == mn then return m end end end
    types[name] = td
end
add_type("app.cHunterWeaponHandlingBase", { "consumeKireaji", "consumeKireajiFromAttack" })
add_type("app.cWeaponKireaji", { "consumeKireaji" })
add_type("app.cWp05MusicSkill", { "updateSkillTimer" })
add_type("app.cHunterWp10Handling", { "updateExtractTimer" })
add_type("app.cHunterStamina", { "requestUseStaminaContinuous", "requestUseStaminaContinuous", "requestUseStaminaTrigger" })
add_type("app.Wp12SubAction.cShootGatling", { "doUpdate" })
add_type("app.cHunterStockDamage", { "calcGuardReaction", "checkGuard" })
local function find_hook(owner, name, i)
    local k = 0
    for _, hk in ipairs(hooks) do
        if hk.owner == owner and hk.name == name then k = k + 1; if k == (i or 1) then return hk end end
    end
end

do
    local s = DW.new()
    local installed = DW.install_hooks(s)
    check(installed == 10, "hooks: ten installed (every overload + checkGuard), got " .. tostring(installed))
    local h = hunter_of(stamina(100, 100))

    -- Sword and Shield: sharpness
    local kire = mk("app.cWeaponKireaji", {}, nil, 61)
    local wh = mk("app.cHunterWp01Handling", { _Kireaji = kire }, nil, 60)
    local hk = find_hook("app.cHunterWeaponHandlingBase", "consumeKireaji")
    check(hk.pre({ nil, wh }) == nil, "SnS hook: gate shut, the original runs")
    frame(s, h, wh, 1, true)
    check(hk.pre({ nil, wh }) == "SKIP", "SnS hook: master's handling object while running, skipped")
    check(hk.pre({ nil, mk("x", {}, nil, 99) }) == nil, "SnS hook: another object (an AI hunter's) runs normally")
    check(find_hook("app.cWeaponKireaji", "consumeKireaji").pre({ nil, kire }) == "SKIP", "SnS hook: the Kireaji object itself")
    check(find_hook("app.cHunterWeaponHandlingBase", "consumeKireajiFromAttack").pre({ nil, wh }) == "SKIP", "SnS hook: consumeKireajiFromAttack")
    frame(s, h, wh, 1, true, nil, settings_v({ dt_wp_sns = false }))
    check(hk.pre({ nil, wh }) == nil, "SnS hook: its switch off, the original runs again")
    frame(s, h, wh, 1, true)
    check(hk.pre({ nil, wh }) == "SKIP", "SnS hook: back on")
    frame(s, h, wh, 1, false)
    check(hk.pre({ nil, wh }) == nil, "SnS hook: DT off, the original runs")
    frame(s, h, wh, 1, true, nil, settings_v({ dt_wp_on = false }))
    check(hk.pre({ nil, wh }) == nil, "SnS hook: master switch off")
    -- the gate is per weapon: a Great Sword run doesn't make the SnS hook skip
    frame(s, h, mk("app.cHunterWp00Handling", { _ChargeTimer = 0 }, nil, 60), 0, true)
    check(hk.pre({ nil, wh }) == nil, "SnS hook: another weapon's run doesn't open it")

    -- Hunting Horn / Insect Glaive
    local ms = mk("app.cWp05MusicSkill", { _SkillTimer = mk("t", {}, { get_Length = function() return 0 end }),
        _SkillMaxTimer = mk("t", {}, nil) }, nil, 70)
    local hh = hunter_of(stamina(1, 1), { get_HunterSkill = function() return mk("s", { _Wp05MusicSkill = ms }) end })
    frame(s, hh, mk("app.cHunterWp05Handling", {}, nil, 71), 5, true)
    check(find_hook("app.cWp05MusicSkill", "updateSkillTimer").pre({ nil, ms }) == "SKIP", "HH hook: the master's song timers are paused")
    check(find_hook("app.cWp05MusicSkill", "updateSkillTimer").pre({ nil, mk("x", {}, nil, 5) }) == nil, "HH hook: others' are not")
    local igw = mk("app.cHunterWp10Handling", {}, nil, 80)
    local kin = mk("app.Wp10Insect", { Stamina = holder(100, 100) })
    frame(s, hunter_of(stamina(1, 1), { get_Wp10Insect = function() return kin end }), igw, 10, true)
    local ig_hook = find_hook("app.cHunterWp10Handling", "updateExtractTimer")
    check(ig_hook.pre({ nil, igw }) == "SKIP" and ig_hook.pre({ nil, wh }) == nil, "IG hook: the master's extract timers only")

    -- Bow: both Continuous overloads, not the Trigger one
    local st = stamina(100, 100)
    frame(s, hunter_of(st), mk("app.cHunterWp11Handling", {}, { get_ArrowGauge = function() return holder(1, 1) end }), 11, true, nil, nil, "Wp11Action.cAimIdle")
    check(find_hook("app.cHunterStamina", "requestUseStaminaContinuous", 1).pre({ nil, st }) == "SKIP"
        and find_hook("app.cHunterStamina", "requestUseStaminaContinuous", 2).pre({ nil, st }) == "SKIP", "Bow hook: charging costs nothing (both overloads)")
    check(find_hook("app.cHunterStamina", "requestUseStaminaTrigger") == nil, "Bow hook: dodges (Trigger) are not hooked")
    check(find_hook("app.cHunterStamina", "requestUseStaminaContinuous", 1).pre({ nil, stamina(5, 5, 501) }) == nil,
        "Bow hook: another hunter's stamina is untouched")
    frame(s, hunter_of(st), mk("app.cHunterWp11Handling", {}, nil), 11, true, nil, settings_v({ dt_wp_bow = false }))
    check(find_hook("app.cHunterStamina", "requestUseStaminaContinuous", 1).pre({ nil, st }) == nil, "Bow hook: its switch off")

    -- Heavy Bowgun: the fire countdown, master's sub action only, no energy refund
    local energy = mk("app.Wp12Def.cEnergyBulletInfo", { _CurrentEnergy = 50.0 }, { get_MaxEnergy = function() return 100.0 end })
    local hb = hunter_of(stamina(1, 1))
    local hw = mk("app.cHunterWp12Handling", { _EnergyBulletInfo = energy, _IsEnergyMode = true })
    local mine = mk("app.Wp12SubAction.cShootGatling", { _ShootInterval = 0.1735 }, { get_Chara = function() return hb end })
    local theirs = mk("app.Wp12SubAction.cShootGatling", { _ShootInterval = 0.1735 }, { get_Chara = function() return mk("h", {}, nil, 43) end })
    local gh = find_hook("app.Wp12SubAction.cShootGatling", "doUpdate")
    gh.pre({ nil, mine })
    check(near(mine.f._ShootInterval, 0.1735), "HBG hook: gate shut, countdown untouched")
    frame(s, hb, hw, 12, true)
    gh.pre({ nil, mine })
    check(near(mine.f._ShootInterval, 0.1735 - 0.005), "HBG hook: the countdown runs x1.5 (minus dt * 0.5)")
    gh.pre({ nil, theirs })
    check(near(theirs.f._ShootInterval, 0.1735), "HBG hook: an AI hunter's gun is untouched")
    mine.f._ShootInterval = 0.002
    gh.pre({ nil, mine })
    check(mine.f._ShootInterval == 0.0, "HBG hook: never below 0")
    mine.f._ShootInterval = 0.0
    gh.pre({ nil, mine })
    check(mine.f._ShootInterval == 0.0, "HBG hook: a 0 countdown (shot due) stays 0")
    check(near(energy.f._CurrentEnergy, 50.0), "HBG: the energy is never refunded")
    mine.f._ShootInterval = 0.1735
    frame(s, hb, hw, 12, true, nil, settings_v({ dt_wp_hbg = false }))
    gh.pre({ nil, mine })
    check(near(mine.f._ShootInterval, 0.1735), "HBG hook: its switch off, untouched")
    frame(s, hb, hw, 12, true)
    frame(s, hb, hw, 12, false)
    gh.pre({ nil, mine })
    check(near(mine.f._ShootInterval, 0.1735), "HBG hook: DT off, untouched")
    local throwing = mk("x", {}, { get_Chara = function() error("gone") end })
    frame(s, hb, hw, 12, true)
    gh.pre({ nil, throwing })
    gh.pre({ nil, mine })
    check(near(mine.f._ShootInterval, 0.1735), "HBG hook: one that throws is off for good (and doesn't throw into the game)")

    -- Lance: the guard reaction post-hook
    local s2 = DW.new()
    local installed2 = #hooks
    DW.install_hooks(s2)
    local hl = hunter_of(stamina(100, 100))
    local sdmg = mk("app.cHunterStockDamage", { ["<Hunter>k__BackingField"] = hl })
    local function find2(owner, name) local k; for i = #hooks, installed2 + 1, -1 do if hooks[i].owner == owner and hooks[i].name == name then k = hooks[i] end end return k end
    local rh = find2("app.cHunterStockDamage", "calcGuardReaction")
    local function react(r, obj)
        rh.pre({ nil, obj })
        return rh.post(r)
    end
    check(react(5, sdmg) == 5, "Lance hook: gate shut, unchanged")
    frame(s2, hl, mk("app.cHunterWp06Handling", {}, nil, 5), 6, true, {}, nil, "Wp06Action.cRun")
    check(react(5, sdmg) == 5 and react(10, sdmg) == 10 and react(1, sdmg) == 1, "Lance hook: nothing is stepped (families empty)")
    check(react(5, mk("app.cHunterStockDamage", { ["<Hunter>k__BackingField"] = mk("h", {}, nil, 43) })) == 5, "Lance hook: another hunter's guard is untouched")
    frame(s2, hl, mk("app.cHunterWp06Handling", {}, nil, 5), 6, true, {}, nil, "Wp06Action.cRun", 0.01)
    frame(s2, hl, mk("app.cHunterWp06Handling", {}, nil, 5), 6, true, {}, nil, nil)
    frame(s2, hl, mk("app.cHunterWp06Handling", {}, nil, 5), 6, true, nil, settings_v({ dt_wp_lance = false }))
    check(react(5, sdmg) == 5, "Lance hook: its switch off, unchanged")
    check(s2.counts.reactions == 0, "Lance hook: nothing counted")
end

-- ---------------------------------------------------------------- reading the weapon from the hunter
do
    local wh = mk("app.cHunterWp00Handling", { _ChargeTimer = 0.5 })
    local h = hunter_of(stamina(1, 1), { get_WeaponHandling = function() return wh end, get_WeaponType = function() return 0 end })
    local s = DW.new()
    DW.update(s, h, nil, nil, true, 0.01, {}, settings_v(), nil)
    check(near(wh.f._ChargeTimer, 0.51), "update reads the handling object and weapon id itself when not given")
    local w = mk("app.Weapon", { _WpType = 0 })
    local h2 = hunter_of(stamina(1, 1), { get_WeaponHandling = function() return wh end, get_WeaponType = function() return nil end,
        get_Weapon = function() return w end })
    wh.f._ChargeTimer = 0.5
    local s2 = DW.new()
    DW.update(s2, h2, nil, nil, true, 0.01, {}, settings_v(), nil)
    check(near(wh.f._ChargeTimer, 0.51), "...falling back to the weapon's _WpType")
end

-- ---------------------------------------------------------------- weapon change and shutdown
do
    local h = hunter_of(stamina(100, 100))
    local gs = mk("app.cHunterWp00Handling", { _ChargeTimer = 0.5 })
    local lbg_w = mk("app.Wp13Def.cWeakAmmoInfo", { _Ammo = 0, _MaxAmmo = 3, _CurrentReloadTime = 1.0 })
    local lbg = mk("app.cHunterWp13Handling", { _WeakAmmoInfo = lbg_w })
    local s = DW.new()
    frame(s, h, gs, 0, true)
    frame(s, h, lbg, 13, true)
    check(s.wp == 13 and gs.writes == 1 and near(lbg_w.f._CurrentReloadTime, 1.02), "switching weapon: the old one stops, the new one starts")
    DW.stop(s)
    check(not s.running and s.gate.wp == nil, "stop(): everything off")
end

-- ---------------------------------------------------------------- no garbage per frame
do
    local h = hunter_of(stamina(100, 100))
    local gs = mk("app.cHunterWp00Handling", { _ChargeTimer = 0.5 })
    local s = DW.new()
    local bonus = { evade = 0 }
    local v = settings_v()
    for _ = 1, 50 do frame(s, h, gs, 0, true, bonus, v) end
    collectgarbage(); collectgarbage()
    local before = collectgarbage("count")
    for _ = 1, 2000 do DW.update(s, h, gs, 0, true, 0.01, bonus, v, nil) end
    local grown = collectgarbage("count") - before
    check(grown < 40, ("no allocation per frame (grew %.1f KB over 2000 frames)"):format(grown))
end

-- ---------------------------------------------------------------- 0.2.4: a second weapon of the same type starts clean
do
    local h = hunter_of(stamina(100, 100))
    local s = DW.new()
    local first = mk("app.cHunterWp07Handling", {}, nil, 71)
    frame(s, h, first, 7, true)
    s.w[7].peak, s.w[7].last = 1.5, 0.9            -- what the first Gunlance left behind
    frame(s, h, first, 7, true)
    local kept = s.w[7].peak
    s.w[7].peak, s.w[7].last = 1.5, 0.9
    frame(s, h, mk("app.cHunterWp07Handling", {}, nil, 72), 7, true)
    check(kept == 1.5 and s.w[7].peak ~= 1.5, "same type, other weapon: the first one's peak is forgotten")
end

-- ---------------------------------------------------------------- unguardable attacks: Perfect Guard only in DT
do
    local function obj(fullname, f, m, addr)
        local o = { f = f or {}, m = m or {}, addr = addr or 1, sets = {} }
        function o:get_field(k) return self.f[k] end
        function o:set_field(k, v) self.f[k] = v; self.sets[#self.sets + 1] = k end
        function o:get_address() return self.addr end
        function o:get_type_definition()
            return { get_full_name = function() return fullname end, get_name = function() return fullname:match("[^%.]+$") end }
        end
        function o:call(name, ...) local fn = self.m[name]; if fn then return fn(self, ...) end end
        return o
    end
    local act_name = "cGuard"
    local act = setmetatable({}, { __index = function() return nil end })
    local hunter = obj("app.HunterCharacter", {}, {
        get_BaseActionController = function() return obj("ctl", {}, { get_CurrentAction = function() return obj("app.Wp00Action." .. act_name) end }) end,
        get_WeaponHandling = function() return obj("app.cHunterWp00Handling") end,
    }, 77)
    local sd = obj("app.cHunterStockDamage", { ["<Hunter>k__BackingField"] = hunter })
    local function hit(gt)
        local ad = obj("app.cAttackParamEm", { _GuardType = gt, _IsTechGuardBreak = true }, nil, 900)
        local hi = obj("app.HitInfo", { ["<AttackData>k__BackingField"] = ad, ["<DamageAttackData>k__BackingField"] = ad })
        local di = obj("app.cHunterDamageInfo", { _GuardReaction = 0, _GuardReactionForStamina = 1 })
        return ad, hi, di
    end
    local s = DW.new()
    s.master_addr = 77
    local function run(gt, result_inside, dt_on)
        s.gate.pg_addr = dt_on and 77 or nil
        local ad, hi, di = hit(gt)
        local st = {}
        DW.ug_pre(s, { nil, sd, hi, di }, st)   -- checkGuard(HitInfo, cHunterDamageInfo): args 3 and 4 (0.2.1)
        local seen_gt, seen_tb = ad.f._GuardType, ad.f._IsTechGuardBreak     -- what the game's check would read
        di.f._GuardReaction = result_inside(seen_gt)
        DW.ug_post(s, st)
        return ad, di, seen_gt, seen_tb
    end
    -- the game: an unguardable attack (2 / 3) fails; a guardable one gives 3 (plain) or 4 (perfect timing)
    local perfect = function(gt) return (gt == 2 or gt == 3) and 0 or 4 end
    local plain = function(gt) return (gt == 2 or gt == 3) and 0 or 3 end
    local ad, di, sgt, stb = run(3, perfect, true)
    check(sgt == 0 and stb == false, "unguardable: made guardable for the game's check")
    check(ad.f._GuardType == 3 and ad.f._IsTechGuardBreak == true, "unguardable: restored after it")
    check(di.f._GuardReaction == 4, "unguardable: a Perfect Guard is kept")
    ad, di = run(3, plain, true)
    check(di.f._GuardReaction == 0 and di.f._GuardReactionForStamina == 1, "unguardable: a plain guard is put back to not guarded")
    ad, di = run(2, perfect, true)
    check(di.f._GuardReaction == 4, "UNABLE_GUARD (2) too")
    ad, di, sgt = run(0, plain, true)
    check(sgt == 0 and di.f._GuardReaction == 3, "a normal attack is left alone")
    ad, di, sgt = run(3, perfect, false)
    check(sgt == 3 and di.f._GuardReaction == 0, "DT off: nothing changes")
    do  -- (0.2.4) an error half way: the attack still gets its own values back
        s.gate.pg_addr = 77
        local a1, hi, d1 = hit(3)
        d1.get_field = function() error("layout changed") end
        local st = {}
        check(not pcall(DW.ug_pre, s, { nil, sd, hi, d1 }, st) and a1.f._GuardType == 0, "an error after the change")
        DW.ug_restore(st)
        check(a1.f._GuardType == 3 and a1.f._IsTechGuardBreak == true and st.dhw_ug == nil, "restored after it")
    end
    act_name = "cIdle"
    ad, di, sgt = run(3, perfect, true)
    check(sgt == 3, "not guarding: nothing changes")
    act_name = "cGuard"
    -- (no learned Guard Up flag since 2026-12-16: a hit the game guards outside DT changes nothing later)
    run(3, function() return 2 end, false)
    ad, di, sgt = run(3, plain, true)
    check(sgt == 0 and di.f._GuardReaction == 0, "no Guard Up: a game-guarded hit outside DT doesn't stop the Perfect-only rule")
    -- Guard Up read directly from the skill (getSkillGuardPowerDamageRateEnableGuard < 1)
    local s3 = DW.new()
    s3.master_addr = 77
    local rate = 0.9
    hunter.m.get_HunterSkill = function() return obj("app.cHunterSkill", {}, { getSkillGuardPowerDamageRateEnableGuard = function() return rate end }) end
    local save_s = s
    s = s3
    ad, di, sgt = run(3, function(gt) return gt == 3 and 2 or 4 end, true)
    check(sgt == 3 and di.f._GuardReaction == 2, "Guard Up read from the skill: type 3 left to the game from the first hit")
    ad, di, sgt = run(2, perfect, true)
    check(sgt == 0 and di.f._GuardReaction == 4, "Guard Up: UNABLE_GUARD still Perfect-only")
    rate = 1.0
    -- the same state: without Guard Up (rate 1.0) type 3 is Perfect-only again (a weapon switch)
    ad, di, sgt = run(3, plain, true)
    check(sgt == 0 and di.f._GuardReaction == 0, "no Guard Up (rate 1.0): type 3 Perfect-only")
    s = save_s
    hunter.m.get_HunterSkill = nil
    -- the gate from update(): DT on + weapon effects on + the extra's switch
    local s2 = DW.new()
    local h2 = hunter_of(stamina(100, 100))
    frame(s2, h2, mk("app.cHunterWp00Handling", { _ChargeTimer = 0 }), 0, true)
    check(s2.gate.pg_addr == s2.master_addr and s2.master_addr ~= nil, "gate open in DT")
    frame(s2, h2, mk("app.cHunterWp00Handling", { _ChargeTimer = 0 }), 0, true, nil, settings_v({ dt_wp_unguardable = false }))
    check(s2.gate.pg_addr == nil, "its own switch off: gate shut")
    frame(s2, h2, mk("app.cHunterWp00Handling", { _ChargeTimer = 0 }), 0, false)
    check(s2.gate.pg_addr == nil and s2.master_addr ~= nil, "DT off: gate shut, the master still known (to learn Guard Up)")

    -- 0.2.1: the checkGuard hook checks its gate first: with DT off it touches no object at all
    local s4 = DW.new()
    local first = #hooks + 1
    DW.install_hooks(s4)
    local cg
    for i = first, #hooks do if hooks[i].name == "checkGuard" then cg = hooks[i] end end
    check(cg ~= nil, "checkGuard hook installed")
    s4.master_addr = 77
    local touched = 0
    local spy = obj("app.cHunterStockDamage", {})
    spy.get_field = function() touched = touched + 1; return hunter end
    cg.pre({ nil, spy, nil, nil })
    check(touched == 0, "checkGuard hook: gate shut (DT off), no object work")
    s4.gate.pg_addr = 77
    cg.pre({ nil, spy, nil, nil })
    check(touched > 0, "checkGuard hook: gate open, ug_pre runs")
end

print(("dt_weapons_test: %d checks, %d failed"):format(n, fails))
if fails > 0 then os.exit(1) end
