-- dt_aura.lua stub test (2026-12-15): which effects start, and the one-shot start burst (M.START) plays only on DT's
-- off -> on edge, not again when the effects restart mid-DT (a map load, a new effect list), and again next DT.
-- Run from .claude\dhw: lua54 tests\dt_aura_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local started = {}            -- effect paths started, in order
local function obj(fields)    -- a fake managed object
    local o = fields or {}
    o.valid = true
    function o:call(name, ...)
        local f = self[name] or self[name:match("^[%w_]+")]
        if f then return f(self, ...) end
        if name == "get_Valid" then return self.valid end
        return nil
    end
    function o:add_ref() return self end
    function o:get_address() return self.addr or 1 end
    return o
end

local transform = obj({ set_Parent = function() end, set_LocalPosition = function() end,
                        set_LocalRotation = function() end })
local hunter_go = obj({ get_Transform = function() return transform end })
local hunter = obj({ addr = 42, get_GameObject = function() return hunter_go end,
                     isEquipBuildEnd = function() return true end })

sdk = {
    create_resource = function(_, path)
        return obj({ create_holder = function() return obj({ path = path }) end })
    end,
    find_type_definition = function() return {} end,
    typeof = function() return {} end,
    call_native_func = function()
        local player = obj({ set_AutoStart = function() end,
                             ["set_Action(via.effect.PlayerAction)"] = function() end })
        player.set_Resource = function(_, holder) started[#started + 1] = holder.path end
        return obj({ get_Transform = function() return transform end, set_DrawSelf = function() end,
                     set_UpdateSelf = function() end, createComponent = function() return player end })
    end,
}
Vector3f = { new = function() return {} end }
Quaternion = { new = function() return {} end }

local DA = require("DevilHunterWilds.dt_aura")
local n, fails = 0, 0
local function check(cond, msg)
    n = n + 1
    if not cond then fails = fails + 1; print("FAIL " .. msg) end
end
local function count(path)
    local c = 0
    for _, p in ipairs(started) do if p == path then c = c + 1 end end
    return c
end

-- since 2026-12-15 ~23:1x the shipped look has no flames (M.PATH nil): an aura layer and a start burst, per colour
local blue = DA.files("blue")
check(DA.PATH == nil and DA.LAYERS == nil and #blue.layers >= 1 and #blue.start >= 1,
    "shipped look: no flames, an aura layer, a start burst")
local burst, aura = blue.start[1], blue.layers[1]
check(burst:find("_blue%.efx$") and aura:find("_blue%.efx$"), "blue files end in _blue.efx")
local _, fallback = DA.files("nonsense")
check(fallback == "blue", "an unknown colour falls back to blue")

-- every colour: the menu lists it in the same order, and its files exist in src\natives (so they install and ship)
local S = require("DevilHunterWilds.settings")
local menu = S.ENUMS and S.ENUMS.dt_colour or {}
check(#menu == #DA.COLOURS, "settings dt_colour lists every colour")
for i, c in ipairs(DA.COLOURS) do
    check(menu[i] == c, "settings colour " .. i .. " = " .. c)
    local f = DA.files(c)
    for _, p in ipairs(f.layers) do
        local fh = io.open("src/natives/STM/" .. p .. ".5571972", "rb")
        check(fh ~= nil, "shipped file exists: " .. p); if fh then fh:close() end
    end
    for _, p in ipairs(f.start) do
        local fh = io.open("src/natives/STM/" .. p .. ".5571972", "rb")
        check(fh ~= nil, "shipped file exists: " .. p); if fh then fh:close() end
    end
    for _, p in ipairs(f.finish) do
        local fh = io.open("src/natives/STM/" .. p .. ".5571972", "rb")
        check(fh ~= nil, "shipped file exists: " .. p); if fh then fh:close() end
    end
end
check(S.DEFAULTS and S.DEFAULTS.dt_colour == "blue", "the default colour is blue (Vergil)")

local a = DA.new()
DA.update(a, hunter, true, false, 0.0, "blue")             -- DT off: nothing
check(#started == 0, "nothing starts while DT is off")
DA.update(a, hunter, true, true, 0.1, "blue")              -- DT on: layer + burst
check(count(aura) == 1, "the aura layer starts with DT")
check(count(burst) == 1, "the start burst plays when DT turns on")
check(a.active == #blue.layers + #blue.start, "every effect has a slot")
for i = 1, 5 do DA.update(a, hunter, true, true, 0.2 + i, "blue") end
check(count(burst) == 1, "the burst does not repeat while DT stays on")

local red = DA.files("red")
DA.update(a, hunter, true, true, 10.0, "red")              -- colour changed in the menu mid-DT: restart in red
check(count(red.layers[1]) == 1, "a colour change mid-DT restarts the aura in the new colour")
check(count(red.start[1]) == 0 and count(burst) == 1, "a mid-DT restart does not replay the burst")
DA.update(a, hunter, true, true, 10.5, "blue")             -- back to blue for the rest

local finish = blue.finish[1]
check(finish and count(finish) == 0, "no end burst while DT is on")
DA.update(a, hunter, true, false, 11.0)                    -- DT ends
check(not a.playing, "DT off stops everything")
check(count(finish) == 1 and a.end_active == 1, "the end burst plays once when DT ends")
DA.update(a, hunter, true, false, 11.5)
check(count(finish) == 1 and a.end_active == 1, "the end burst is not repeated and keeps playing")
DA.update(a, hunter, true, false, 11.0 + DA.END_SECONDS + 0.1)
check(a.end_active == 0, "the end burst is cleared after END_SECONDS")
DA.update(a, hunter, true, true, 12.0)                     -- next DT
check(count(burst) == 2, "the next DT plays the burst again")

DA.update(a, hunter, false, true, 13.0)                    -- look turned off in the menu while DT is on
check(not a.playing, "look off stops the effects")
check(count(finish) == 1, "turning the look off is not a DT end: no end burst")
DA.update(a, hunter, true, true, 14.0)                     -- look back on, DT still on: no burst (not a new DT)
check(count(burst) == 2, "turning the look back on mid-DT does not replay the burst")
DA.update(a, hunter, true, false, 15.0)                    -- DT ends ...
check(count(finish) == 2, "the next DT end plays the end burst again")
DA.update(a, hunter, true, true, 15.5)                     -- ... and starts again before the end burst finished
check(a.end_active == 0 and a.playing, "a new DT clears a leftover end burst")
DA.update(a, hunter, false, false, 16.0)                   -- DT ends with the look off: nothing
check(count(finish) == 2, "no end burst with the look off")

-- 0.2.4: the end burst follows the gear-change rule too: nothing stays attached to a hunter whose parts are being swapped
do
    local hook
    sdk.hook = function(_, pre) hook = pre end
    sdk.find_type_definition = function() return { get_method = function() return {} end } end
    sdk.to_managed_object = function(o) return o end
    local building = false
    hunter.isEquipBuildEnd = function() return not building end
    local b = DA.new()
    check(DA.install_equip_hook(b), "hook installed")
    local function dt(t) DA.update(b, hunter, true, true, t, "blue"); DA.update(b, hunter, true, false, t + 0.1, "blue") end
    dt(100.0); check(b.end_active == 1, "the end burst plays")
    hook({ nil, obj({ addr = 7 }) }); check(b.end_active == 1, "another hunter's gear change: nothing")
    hook({ nil, hunter }); check(b.end_active == 0, "our gear change: the burst lets go at once")
    dt(110.0); building = true
    DA.update(b, hunter, true, false, 110.2, "blue"); check(b.end_active == 0, "a rebuild seen without the hook: it lets go")
    building = false
    DA.update(b, hunter, true, true, 120.0, "blue"); building = true
    local before = count(finish)
    DA.update(b, hunter, true, false, 120.1, "blue")
    check(b.end_active == 0 and count(finish) == before, "Devil Trigger ending during a rebuild: no burst")
end

-- 0.2.5: a look that failed gets another chance at the next Devil Trigger, three times
do
    local a = DA.new()
    local broken = setmetatable({}, { __index = function() error("no hunter object") end })
    for i = 1, DA.MAX_FAILS do
        DA.update(a, broken, true, true, 200.0 + i, "blue"); check(a.failed, "throw " .. i .. ": off")
        DA.update(a, broken, true, true, 200.3 + i, "blue"); check(a.fails == i, "not tried again in the same Devil Trigger")
        DA.update(a, broken, true, false, 200.5 + i, "blue")
        check(a.failed == (i == DA.MAX_FAILS), "Devil Trigger over: another chance until the last throw")
    end
    DA.update(a, broken, false, false, 210.0, "blue"); check(not a.failed and a.fails == 0, "the setting clears it")
end

if fails > 0 then error(string.format("dt_aura_test: %d of %d cases failed", fails, n)) end
print(string.format("dt_aura_test: %d cases ok", n))
