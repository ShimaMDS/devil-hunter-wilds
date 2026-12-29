-- Devil Hunter - Wilds: Devil Trigger's effects on the hunter (B5.3, docs\spec-b5-devil-trigger.md sections 4, 5, 9).
-- Speed (a factor handed to turbo.lua), HP regeneration, flinch-only armour, a short armour at activation. Game objects are
-- passed in (no globals). Every engine call is pcall-guarded per lever: a lever that throws logs one line and stays off until
-- the Devil Trigger setting is switched off and on again; the other levers keep working (turbo.lua's `failed` pattern).
-- Called once per frame: no closures and no tables are made here, so the frame costs no garbage.
--
-- The glue calls update() every frame with `on` = "Devil Trigger is on and its effects are allowed" (the dt_mp_off check
-- included). Any end (press, empty, cart, quest, hunter change, setting off, shutdown) arrives as on = false and removes
-- every effect in that same call.

local M = {}

-- "flag": every frame set STATUS_FLAG 18 (NO_SMALL_DAMAGE_REACTION) on the hunter's status, cleared once at the end.
-- "super": startSuperArmorTimer(0.12) every 0.1 s, nothing at the end (the timer runs out).
-- Probe 2026-12-15 (training dummy, its weakest attack = a slip knockdown, cDamageSlipFront, 8.8 damage): with "flag"
-- the hunter still fell, with DT on and off (flag 18 only covers small flinches); with the super armour timer the same
-- hit did the same damage and no reaction at all. So "super" is the route.
M.ARMOUR_ROUTE = "super"

M.FLAG_NO_SMALL = 18        -- app.HunterDef.STATUS_FLAG.NO_SMALL_DAMAGE_REACTION
M.HEAL_EVERY = 0.5          -- seconds between heals; each one heals regen * HEAL_EVERY
M.SUPER_EVERY = 0.1         -- route B refresh
M.SUPER_LEN = 0.12          -- route B timer length: a little over the refresh, so there is no gap
M.HYPER_LEN = 0.5           -- activation armour
-- Roars (the user, 2026-12-15: "DT should negate monster roars"). Super armour doesn't touch them: the game's roar
-- check `app.cHunterStockDamage.getEarDamageType(cAttackParamEm, bool)` reads hyper armour, Earplugs and skill timers
-- only (spec section 9). While DT's armour runs, a post-hook makes it return DAMAGE_TYPE.NONE (-1, what Earplugs give)
-- for the master hunter's stock damage. Wind: super armour already cancels S / L / SS (dragon wind gets through); kept.
M.NEGATE_ROARS = true
M.SPEED_CAP = 1.33          -- Turbo x DT, combined (the MHGU decision)
M.TURBO_MAX = 1.3           -- turbo.lua's own clamp

function M.new()
    return {
        active = false,            -- effects are running
        regen_next = 0.0, super_next = 0.0,
        flag_set = false, flag_addr = nil,   -- we set flag 18 on this hunter object (cleared once at the end)
        activations = 0, heals = 0, super_calls = 0, roars = 0,   -- counters (tests, the menu)
        roar_guard = false, hunter_addr = nil,   -- read by the roar hook: negate roars now, for this hunter object
        f_regen = false, f_armour = false, f_act = false,   -- a lever that threw: off for the rest of this Devil Trigger
        fails = { regen = 0, armour = 0, act = 0 },         -- (0.2.5) after MAX_FAILS throws: until the setting is cycled
        err = "",
    }
end

M.MAX_FAILS = 3
local function fail(e, lever, err)
    e["f_" .. lever] = true     -- only after a throw: this concatenation is not a per-frame cost
    e.fails[lever] = e.fails[lever] + 1
    e.err = lever .. ": " .. tostring(err)
    if log and log.error then log.error("[DHW] Devil Trigger " .. lever .. " lever disabled: " .. tostring(err)) end
end

-- ---------------------------------------------------------------- speed
-- The factor turbo.update gets while Devil Trigger runs. Returns enabled, factor, cap:
--   Devil Trigger off (or the speed isn't wanted): Turbo exactly as it was (cap nil -> turbo.lua's 1.3)
--   on: base = Turbo's factor (1.0 when Turbo is off or not allowed) x dt_speed, never below base, at most SPEED_CAP
function M.speed(e, turbo_on, turbo_factor, dt_speed)
    if not e.active then return turbo_on, turbo_factor, nil end
    local base = 1.0
    if turbo_on and turbo_factor == turbo_factor then
        base = turbo_factor
        if base < 1.0 then base = 1.0 elseif base > M.TURBO_MAX then base = M.TURBO_MAX end
    end
    local f = base
    if dt_speed and dt_speed == dt_speed and dt_speed > 1.0 then f = base * dt_speed end
    if f > M.SPEED_CAP then f = M.SPEED_CAP end
    if f < base then f = base end
    return true, f, M.SPEED_CAP
end

-- ---------------------------------------------------------------- levers (each runs under its own pcall)
local function lever_regen(e, hunter, t, regen)
    local hh = hunter:call("get_HunterHealth")
    local hm = hh and hh:call("get_HealthMgr")
    if not hm then return end
    local hp, mx = hm:call("get_Health"), hm:call("get_MaxHealth")
    if type(hp) ~= "number" or type(mx) ~= "number" then return end
    if hp <= 0 or hp >= mx then return end            -- dead or full: nothing to heal (requestHeal clips at max anyway)
    hh:call("requestHeal(System.Single, System.Boolean)", regen * M.HEAL_EVERY, false)
    e.heals = e.heals + 1
end

local function status_flags(hunter)
    local st = hunter:call("get_HunterStatus")
    return st and st:call("get_HunterStatusFlag")
end

local function lever_flag_on(e, hunter)
    local fl = status_flags(hunter)
    if not fl then return end
    fl:call("on", M.FLAG_NO_SMALL)
    if not e.flag_set then e.flag_set, e.flag_addr = true, hunter:get_address() end
end

local function lever_flag_off(e, hunter)
    if e.flag_set and hunter:get_address() == e.flag_addr then   -- never touch another hunter object's flags
        local fl = status_flags(hunter)
        if fl then fl:call("off", M.FLAG_NO_SMALL) end
    end
end

local function lever_super(e, hunter)
    hunter:call("startSuperArmorTimer(System.Single)", M.SUPER_LEN)
    e.super_calls = e.super_calls + 1
end

local function lever_activation(e, hunter)
    hunter:call("startHyperArmorTimer(System.Single)", M.HYPER_LEN)
    e.activations = e.activations + 1
end

-- clear flag 18 once (only if we set it), whatever the reason
local function clear_flag(e, hunter)
    if e.flag_set then
        if hunter and not e.f_armour then
            local ok, err = pcall(lever_flag_off, e, hunter)
            if not ok then fail(e, "armour", err) end
        end
        e.flag_set, e.flag_addr = false, nil
    end
end

-- ---------------------------------------------------------------- the frame
-- hunter: the master character or nil. feature: the Devil Trigger setting (false clears the failed levers). on: effects
-- wanted this frame. t: seconds (game.now). regen: HP per second. armour: the armour switch (setting x profile).
-- route: M.ARMOUR_ROUTE (a parameter so tests can pick).
function M.update(e, hunter, feature, on, t, regen, armour, route)
    if not feature then
        e.f_regen, e.f_armour, e.f_act = false, false, false
        local n = e.fails
        n.regen, n.armour, n.act = 0, 0, 0
    end
    e.roar_guard = false
    if not on then
        if e.active or e.flag_set then
            clear_flag(e, hunter)
            e.active = false
        end
        return
    end
    if not hunter then   -- no hunter this frame (loading): keep the state, touch nothing
        return
    end
    if not e.active then       -- the first frame of this Devil Trigger
        e.active = true
        local n = e.fails          -- (0.2.5) one error no longer costs the effect for the whole session
        if n.regen < M.MAX_FAILS then e.f_regen = false end
        if n.armour < M.MAX_FAILS then e.f_armour = false end
        if n.act < M.MAX_FAILS then e.f_act = false end
        e.regen_next = t + M.HEAL_EVERY
        e.super_next = t
        if armour and not e.f_act then
            local ok, err = pcall(lever_activation, e, hunter)
            if not ok then fail(e, "act", err) end
        end
    end
    -- HP regeneration: a heal every HEAL_EVERY seconds (no catch-up after a hitch)
    if regen > 0 and not e.f_regen and t >= e.regen_next then
        e.regen_next = e.regen_next + M.HEAL_EVERY
        if e.regen_next < t then e.regen_next = t + M.HEAL_EVERY end
        local ok, err = pcall(lever_regen, e, hunter, t, regen)
        if not ok then fail(e, "regen", err) end
    end
    -- armour (small reactions; roars through the hook below)
    if armour and not e.f_armour then
        if M.NEGATE_ROARS then
            e.hunter_addr = hunter:get_address()
            e.roar_guard = true
        end
        if route == "super" then
            if t >= e.super_next then
                e.super_next = e.super_next + M.SUPER_EVERY
                if e.super_next < t then e.super_next = t + M.SUPER_EVERY end
                local ok, err = pcall(lever_super, e, hunter)
                if not ok then fail(e, "armour", err) end
            end
        else
            local ok, err = pcall(lever_flag_on, e, hunter)
            if not ok then fail(e, "armour", err) end
        end
    elseif e.flag_set then
        clear_flag(e, hunter)      -- the armour switch was turned off while on
    end
end

-- ---------------------------------------------------------------- the roar hook (installed once by the glue)
-- Pre: is this stock damage the master hunter's, and is DT's armour on (e.roar_guard, set by update each frame)? The
-- answer goes in REFramework's per-thread hook storage, so calls on different threads can't mix. Post: NONE instead of the
-- roar's reaction. Returns true when installed.
function M.install_roar_hook(e)
    if not (sdk and sdk.hook and sdk.find_type_definition) then return false end
    local td = sdk.find_type_definition("app.cHunterStockDamage")
    local m = td and td:get_method("getEarDamageType")
    if not m then return false end
    local NONE = sdk.to_ptr(-1)            -- app.HunterDef.DAMAGE_TYPE.NONE
    local function mine(args)
        local sd = sdk.to_managed_object(args[2])
        local h = sd and sd:get_field("<Hunter>k__BackingField")
        return h ~= nil and h:get_address() == e.hunter_addr
    end
    sdk.hook(m, function(args)
        local st = thread.get_hook_storage()
        st.dhw_roar = false
        if not e.roar_guard or not e.hunter_addr then return end
        local ok, hit = pcall(mine, args)
        if ok and hit then st.dhw_roar = true end
    end, function(retval)
        local st = thread.get_hook_storage()
        if st and st.dhw_roar then
            st.dhw_roar = false
            e.roars = e.roars + 1
            return NONE
        end
        return retval
    end)
    return true
end

return M
