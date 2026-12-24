-- Devil Hunter - Wilds: Turbo = the hunter's own action speed x a factor (default 1.20, hunter only).
-- The game sets app.HunterCharacter.ActionMotionSpeed at each action start (1.0 in 23 of 23 actions tested) and almost
-- never through the setter, so we poll: when the value differs from what we wrote last, it is the game's new base and
-- we write base x factor. Disabling writes the last base back. See docs\game-facts.md.

local M = {}

function M.new()
    return { addr = nil, base = nil, written = nil, factor = nil, active = false, failed = false, writes = 0, err = "" }
end

local function restore(t, hunter)
    if t.active and t.base and hunter then
        local cur = hunter:call("get_ActionMotionSpeed")
        if cur == t.written then hunter:call("set_ActionMotionSpeed", t.base) end  -- unless the game already moved on
    end
    t.base, t.written, t.active = nil, nil, false
end

local function write(t, hunter, base, factor)
    hunter:call("set_ActionMotionSpeed", base * factor)
    t.base, t.factor = base, factor
    t.written = hunter:call("get_ActionMotionSpeed")  -- read back: float rounding would make an exact compare fail
    t.active = true
    t.writes = t.writes + 1
end

local function step(t, hunter, enabled, factor)
    -- no hunter this frame (loading, a quest edge): keep the base. Forgetting it made the same hunter's next frame take
    -- our own 1.2 for the game's base: 1.2, 1.44, 1.73 ... at every quest edge (0.2.1 to 0.2.3)
    if not hunter then return end
    local addr = hunter:get_address()
    if addr ~= t.addr then  -- another hunter object (respawn, new area): forget the old base, nothing to restore
        t.addr, t.base, t.written, t.active = addr, nil, nil, false
    end
    if not enabled then
        if t.active then restore(t, hunter) end
        return
    end
    local v = hunter:call("get_ActionMotionSpeed")
    if v == nil then return end
    if v ~= t.written then
        write(t, hunter, v, factor)           -- a new base from the game
    elseif t.factor ~= factor then
        write(t, hunter, t.base, factor)      -- the setting changed while the same action runs
    end
end

-- Once per frame. hunter: the master character or nil; enabled: setting; factor: setting (clamped to 1.0 .. cap here).
-- cap: optional, default 1.3 (Turbo alone). Devil Trigger passes its combined factor with a cap of 1.33 (dt_effects.speed).
function M.update(t, hunter, enabled, factor, cap)
    if t.failed and not enabled then t.failed = false end  -- switching it off and on again retries
    if t.failed or (not enabled and not t.active) then return end  -- off and nothing to restore: no engine call
    cap = cap or 1.3
    if factor ~= factor or factor < 1.0 then factor = 1.0 elseif factor > cap then factor = cap end
    local ok, err = pcall(step, t, hunter, enabled, factor)  -- no closure: this runs every frame
    if not ok then
        t.failed, t.err = true, tostring(err)
        if log and log.error then log.error("[DHW] Turbo disabled: " .. t.err) end
    end
end

return M
