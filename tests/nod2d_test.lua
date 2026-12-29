-- 0.2.5: the whole mod in glue_test's fake game, but without REFramework's d2d plugin (a Nexus comment, 2026-12-28: "still the
-- old UI", no message anywhere). It must say so in the log and at the top of both menus, keep Wilds' own bars, and keep scoring.
-- Run from .claude\\dhw:  lua54 tests\\nod2d_test.lua
local f = assert(io.open("tests/glue_test.lua", "rb"))
local src = f:read("a"):gsub("\r\n", "\n"); f:close()
local cut = assert(src:find('case("main: loads, hooks both hit events', 1, true), "glue_test's first main case")
local head = src:sub(1, cut - 1)
local main = 'dofile("src/reframework/autorun/DevilHunterWilds.lua")'
local a, b = head:find(main, 1, true)
assert(a, "glue_test loads the main script")
head = head:sub(1, a - 1) .. "d2d = nil\n" .. head:sub(a, b) .. head:sub(b + 1)
local probe = [==[
local n = 0
for _, l in ipairs(logs) do if l:find("d2d plugin (reframework-d2d) isn't loaded", 1, true) then n = n + 1 end end
eq(n, 1, "logged once at load")
R.settings.v.bars_on = true
step(600)
for _ = 1, 6 do new_move_hit(80) end
check(R.core.view(R.s).rank >= 1, "the rank is still scored")
check(not FBG.hidden and FBG.hides == 0, "Wilds' bars never hidden")
eq(#logs, 1, "nothing else logged: " .. table.concat(logs, " | "))
local t = {}
imgui = setmetatable({
    text = function(s) t[#t + 1] = tostring(s) end,
    tree_node = function() return true end, begin_window = function() return true end, button = function() return false end,
    checkbox = function(_, x) return false, x end, combo = function(_, x) return false, x end,
    slider_float = function(_, x) return false, x end, slider_int = function(_, x) return false, x end,
}, { __index = function() return function() return false end end })
for _, fn in ipairs(ui_fns) do fn() end
check(t[1] and t[1]:find("WARNING: the HUD can't be shown", 1, true) and t[1]:find("reframework-d2d.dll", 1, true), "the first line of the menu: " .. tostring(t[1]))
]==]
assert(load(head .. probe, "=nod2d"))()
print("nod2d_test: ok")
