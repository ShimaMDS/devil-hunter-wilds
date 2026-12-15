-- Devil Hunter - Wilds: the skill / MP / concentration meters, shared by both rule cores (style.lua, dmc5rank.lua).
-- Pure logic. They work on the core's state table: s.conc, s.mp, s.skill (0..100) and s.overflows (a counter).
-- Rules from the MH World Vergil mod (world-rules.md).

local M = {}

M.METER_MAX = 100.0
local METER_MAX = 100.0

function M.reset(s)
    s.conc, s.mp, s.skill = 0.0, 0.0, 0.0
    s.overflows = 0
end

-- Caps 0..100; concentration over 100 gives MP +1 and skill +1, skill over 100 gives MP +1 and concentration +0.5,
-- MP over 100 is capped. Each +x only if that meter is below 100. World's order: concentration, skill, MP.
function M.normalise(s)
    if s.conc > METER_MAX then
        s.conc = METER_MAX
        s.overflows = s.overflows + 1
        if s.mp < METER_MAX then s.mp = s.mp + 1.0 end
        if s.skill < METER_MAX then s.skill = s.skill + 1.0 end
    end
    if s.skill > METER_MAX then
        s.skill = METER_MAX
        s.overflows = s.overflows + 1
        if s.mp < METER_MAX then s.mp = s.mp + 1.0 end
        if s.conc < METER_MAX then s.conc = s.conc + 0.5 end
    end
    if s.mp > METER_MAX then
        s.mp = METER_MAX
        s.overflows = s.overflows + 1
    end
    if s.conc < 0.0 then s.conc = 0.0 end
    if s.skill < 0.0 then s.skill = 0.0 end
    if s.mp < 0.0 then s.mp = 0.0 end
end

-- s.mp_gain (score.lua sets it per weapon: the Devil Trigger gain, docs\spec-b5-1-level1.md) multiplies MP only
function M.add(s, mp, skill, conc)
    s.mp = s.mp + mp * (s.mp_gain or 1.0)
    s.skill = s.skill + skill
    s.conc = s.conc + conc
    M.normalise(s)
end

-- flat MP (the skill bonuses' Devil Trigger gain): not scaled by s.mp_gain, no skill / concentration
function M.add_mp_flat(s, x)
    s.mp = s.mp + x
    M.normalise(s)
end

-- copy the three values into a view table (no allocation)
function M.into_view(v, s)
    v.skill, v.mp, v.conc = s.skill, s.mp, s.conc
end

return M
