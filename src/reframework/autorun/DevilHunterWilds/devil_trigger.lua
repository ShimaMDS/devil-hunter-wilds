-- Devil Hunter - Wilds: Devil Trigger level 1 (docs\spec-b5-1-level1.md). Pure logic, no game calls.
-- The gauge is the rule core's MP (s.mp, 0..100: 10 bars of 10). DT is a state kept by the glue: press (button, key or the
-- menu) turns it on at NEED and pays COST at once; while on it drains DRAIN per second; any end sets a COOLDOWN.
-- This file stays pure logic; the gameplay effects (speed, regen, armour; B5.3) live in dt_effects.lua, driven by the glue. Events go to d.sink(type, cause) when set:
-- "dt_on", "dt_off" (cause "press" | "empty" | "cart" | "quest" | "hunter" | "disabled"), "dt_empty", "dt_ready".

local M = {}

M.NEED = 30.0        -- gauge needed to trigger (3 bars)
M.COST = 15.0        -- paid at once
M.DRAIN = 5.0        -- per second while on
M.COOLDOWN = 1.0     -- seconds after any end before a new trigger
M.READY_AT = 30.0    -- dt_ready fires when the gauge rises through this while off

function M.new(sink)
    return {
        on = false, cool = 0.0, ready_seen = false, sink = sink,
        presses = 0, last_end = "", t_on = 0.0,
        -- where the gauge comes from: "dhw" = our own MP gauge. Ascendance's Boost may become another source later
        -- (spec section 11); nothing reads this yet.
        source = "dhw",
    }
end

local function emit(d, kind, cause)
    local f = d.sink
    if f then f(kind, cause) end
end

local function finish(d, cause)
    d.on = false
    d.cool = M.COOLDOWN
    d.last_end = cause
    emit(d, "dt_off", cause)
end

-- an end from outside: "cart", "quest", "hunter", "disabled". Does nothing when DT is off.
function M.stop(d, cause)
    if d.on then finish(d, cause) end
end

-- a press (button, key, menu). s = the core's state. Returns the event type that fired.
function M.press(d, s)
    d.presses = d.presses + 1
    if d.on then
        finish(d, "press")
        return "dt_off"
    end
    if d.cool > 0.0 or s.mp < M.NEED then
        emit(d, "dt_empty", nil)
        return "dt_empty"
    end
    s.mp = s.mp - M.COST
    d.on = true
    -- the gauge may already be below READY_AT after paying: ready_seen follows the gauge in tick()
    emit(d, "dt_on", nil)
    return "dt_on"
end

-- every frame, dt in seconds (the glue clamps it). paused: the drain waits (the "drain only in combat" setting while no
-- large monster is in combat); drain: gauge per second from the weapon's profile (default M.DRAIN).
function M.tick(d, s, dt, paused, drain)
    if d.cool > 0.0 then
        d.cool = d.cool - dt
        if d.cool < 0.0 then d.cool = 0.0 end
    end
    if d.on and not paused then
        local mp = s.mp - (drain or M.DRAIN) * dt
        if mp <= 0.0 then
            s.mp = 0.0
            d.ready_seen = false
            finish(d, "empty")
            return
        end
        s.mp = mp
    end
    local r = s.mp >= M.READY_AT
    if r and not d.ready_seen and not d.on then emit(d, "dt_ready", nil) end
    d.ready_seen = r
end

-- seconds left at the current gauge (while on)
function M.time_left(s) return s.mp / M.DRAIN end

-- the menu's status line
function M.status_text(d, s)
    local state
    if d.on then state = string.format("on, %.1f s left", M.time_left(s))
    elseif d.cool > 0.0 then state = "cooldown"
    elseif s.mp >= M.NEED then state = "off (ready)"
    else state = "off" end
    return string.format("Gauge %.0f / 100 (%.1f bars). Devil Trigger: %s.", s.mp, s.mp / 10.0, state)
end

return M
