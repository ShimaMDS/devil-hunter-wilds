-- Devil Hunter - Wilds: Devil Trigger profiles (docs\spec-b5-devil-trigger.md sections 10 and 11). Data only, no code.
-- A profile is what a weapon's Devil Trigger is made of. Today every weapon uses "dmc5". The live values for speed, regen and
-- the armour switch come from the settings (the player's sliders apply to every weapon); the profile supplies the drain and the
-- armour kind, and is where 5.5 adds per-weapon values (extra moves, a look, Ascendance's Boost as a gauge source).
--   name   menu text
--   speed  action speed factor (the setting's default; the setting is what runs)
--   regen  HP per second (same)
--   armour "flinch" (no small-damage reactions) or nil (no armour)
--   drain  gauge per second while on (devil_trigger.DRAIN is the fallback)
--   extra  per-weapon addition (5.5), nil for none
--   look   a visual set (5.5), nil for none
--   boost  Ascendance's Boost: how Boost feeds or replaces the gauge (section 11), nil for none

local M = {}

M.PROFILES = {
    dmc5 = { name = "DMC5 DT", speed = 1.10, regen = 2.0, armour = "flinch", drain = 5.0, extra = nil, look = nil, boost = nil },
}

-- the 14 weapon keys of game.weapon_key / score.lua
M.WEAPON = {
    GS = "dmc5", SnS = "dmc5", DB = "dmc5", LS = "dmc5", Hammer = "dmc5", HH = "dmc5", Lance = "dmc5",
    GL = "dmc5", SA = "dmc5", CB = "dmc5", IG = "dmc5", Bow = "dmc5", HBG = "dmc5", LBG = "dmc5",
}

M.DEFAULT = "dmc5"

-- the profile for a weapon key (nil or an unknown key such as "?" falls back to dmc5)
function M.for_weapon(key)
    local id = M.WEAPON[key] or M.DEFAULT
    return M.PROFILES[id] or M.PROFILES[M.DEFAULT]
end

return M
