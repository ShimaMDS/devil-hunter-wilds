-- Tests of the settings UI (settings.lua): the REFramework menu entry and our own window (F2) against a strict imgui
-- stub. Checks: tree / window balance, the style colour / var / font / font-size stacks balanced, the main sections and
-- rows exist, every saved setting has a row except the known internal ones, text sizes follow the screen height, and
-- the fallback cursor draws one filled + stroked arrow.
-- Run from .claude\dhw:  lua54 tests\menu_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end; cases = cases + 1 end

local depth, win, labels = 0, 0, {}
local fpush, cpush, vpush, zpush, sizes = 0, 0, 0, 0, {}
local pts, fills, strokes = 0, 0, 0
local function lab(l) labels[#labels + 1] = l end
local DL = {
    path_clear = function() end,
    path_line_to = function() pts = pts + 1 end,
    path_fill_concave = function() fills = fills + 1 end,
    path_stroke = function() strokes = strokes + 1 end,
}
local screen = { x = 2560, y = 1440 }
imgui = setmetatable({
    tree_node = function(l) lab(l); depth = depth + 1; return true end,
    tree_pop = function() depth = depth - 1; assert(depth >= 0, "tree_pop below zero") end,
    begin_window = function(l) win = win + 1; lab(l); return true end,
    end_window = function() win = win - 1 end,
    checkbox = function(l, v) lab(l); return false, v end,
    combo = function(l, i) lab(l); return false, i end,
    slider_float = function(l, v) lab(l); return false, v end,
    slider_int = function(l, v) lab(l); return false, v end,
    button = function(l) lab(l); return false end,
    text = function(t) lab("text:" .. tostring(t)) end,
    load_font = function() return "font" end,
    push_font = function() fpush = fpush + 1 end,
    pop_font = function() fpush = fpush - 1 end,
    push_font_size = function(n) zpush = zpush + 1; sizes[#sizes + 1] = n end,
    pop_font_size = function() zpush = zpush - 1 end,
    push_style_color = function() cpush = cpush + 1 end,
    pop_style_color = function(n) cpush = cpush - (n or 1) end,
    push_style_var = function() vpush = vpush + 1 end,
    pop_style_var = function(n) vpush = vpush - (n or 1) end,
    get_default_font_size = function() return 16 end,
    get_display_size = function() return screen end,
    get_foreground_draw_list = function() return DL end,
    get_mouse = function() return { x = 100, y = 200 } end,
}, { __index = function() return function() return false end end })
Vector2f = { new = function(x, y) return { x = x, y = y } end }

local settings = require("DevilHunterWilds.settings")
check(settings.load_fonts(), "the heading font loads")

local S = settings.new({ load = function() return nil end, dump = function() end })
S.v.dt_debug_always = true        -- shows the debug notice rows too
local f = function() return "x" end
local ui = { live = { rank = 3 }, reload_tuning = f, reset = f, test_drop = f, bars_status = f, boss_status = f, party_status = f,
    boss_wilds_warning = function() return true end,
    dt = { status = f, press = f, fill = f, empty = f, pad_text = f, key_text = f, capture_pad = f, capture_key = f,
        clear_pad = f, clear_key = f, capture_text = f },
    music = { list = function() return { { id = "nero", label = "Nero" } } end, known = 20, status = f, warn = f,
        own = function() return { count = 1, skipped = 1, state = "ok" } end, own_refresh = f,
        testing = function() return true end, start = f, stop = f, stop_now = f },
    menu = { key_text = function() return "F2" end, capture = f, clear = f, capture_text = f } }

-- the REFramework menu entry
settings.draw_menu(S, ui)
check(depth == 0, "menu: tree balanced")
local n_menu = #labels

-- our window: first a public install (no dev script): the dev-only debug switch is hidden
S.win_open = true
local had_dev = rawget(_G, "DHW_DEV")
_G.DHW_DEV = nil
local n0 = #labels
settings.draw_window(S, ui)
local pub_seen = {}
for i = n0 + 1, #labels do pub_seen[labels[i]] = true end
check(not pub_seen["Debug: Devil Trigger always on"], "public install: no debug switch row (dev only since 2026-12-16)")
-- then with the dev script (DHW_DEV defined): the switch shows
_G.DHW_DEV = had_dev or {}
n_menu = #labels
S.win_open = true
settings.draw_window(S, ui)
check(depth == 0 and win == 0, "window: tree and window balanced")
check(fpush == 0 and cpush == 0 and vpush == 0, ("style stacks balanced (font %d, colour %d, var %d)"):format(fpush, cpush, vpush))
check(zpush == 0, "font size pushes balanced")
check(#labels > n_menu + 50, "the window draws the whole body")

local seen = {}
for i = n_menu + 1, #labels do seen[labels[i]] = true end
for _, l in ipairs({ "Style##dhw_style", "HUD##dhw_hud", "Sound##dhw_sound", "Turbo##dhw_turbo", "Devil Trigger##dhw_dt",
        "Tools and diagnostics##dhw_tools", "Debug: Devil Trigger always on", "Window##dhw_winnode", "Set##dhw_winkey" }) do
    check(seen[l], "window row: " .. l)
end

-- 0.2.5: why no music will play, right under Theme; the HUD warning at the top of both menus
do
    local function texts(fn)
        local a = #labels
        fn(S, ui)
        local t = {}
        for i = a + 1, #labels do t[#t + 1] = labels[i] end
        return "\n" .. table.concat(t, "\n") .. "\n"
    end
    S.win_open = true
    S.v.enabled, S.v.music_on = true, false
    local t = texts(settings.draw_window)
    check(t:find('\nTheme\ntext:No DMC5 music will play: tick "Play DMC5 battle music" above.', 1, true), "music off: said under Theme")
    check(not t:find("WARNING", 1, true), "no HUD warning when all is well")
    S.v.music_on = true
    check(not texts(settings.draw_window):find("No DMC5 music will play", 1, true), "music on, no problem: nothing")
    ui.music.problem = function() return "no sound device could be opened." end
    check(texts(settings.draw_window):find("will play: no sound device", 1, true), "music on, a problem: the reason")
    S.v.enabled = false
    check(texts(settings.draw_window):find("the mod is turned off", 1, true), "mod off: said")
    S.v.enabled, ui.music.problem = true, nil
    ui.music.theme_missing = function() return true end
    check(texts(settings.draw_window):find("isn't installed, so a random one", 1, true), "a theme that isn't installed: said")
    ui.music.theme_missing = nil
    ui.notice = function() return "no d2d." end
    check(texts(settings.draw_window):find("WARNING: no d2d.", 1, true), "HUD warning in the window")
    check(texts(settings.draw_menu):find("WARNING: no d2d.", 1, true), "HUD warning in REFramework's menu")
    ui.notice = nil
end

-- every saved setting has a row, except the ones drawn by custom rows (keys captured in game) or hidden on purpose
local src = io.open("src/reframework/autorun/DevilHunterWilds/settings.lua"):read("a")
local missing = {}
for k in pairs(settings.DEFAULTS) do
    if not src:find('"' .. k .. '"', 1, true) and not src:find("S.v." .. k, 1, true) then missing[#missing + 1] = k end
end
table.sort(missing)
-- (dt_key / dt_pad_combo are captured in game; since 2026-12-16 the "no button set" line reads them as S.v.<key>)
check(table.concat(missing, ",") == "menu_key,music_names,turbo_monster_mp_off",
    "settings without a row: " .. table.concat(missing, ", "))

-- text sizes: REFramework's 16 px scaled by the screen height (1440p -> 21), headings and title larger
local has21, bigger = false, false
for _, n in ipairs(sizes) do if n == 21 then has21 = true elseif n > 21 then bigger = true end end
check(has21 and bigger, "1440p: body 21 px, headings / title larger")
screen = { x = 1920, y = 1080 }; sizes = {}
settings.draw_window(S, ui)
local has16 = false
for _, n in ipairs(sizes) do if n == 16 then has16 = true end end
check(has16 and zpush == 0, "1080p: body 16 px")
S.v.win_text_scale = 1.5; sizes = {}
settings.draw_window(S, ui)
local has24 = false
for _, n in ipairs(sizes) do if n == 24 then has24 = true end end
check(has24, "Text size x1.5 at 1080p: body 24 px")

-- the fallback cursor: one arrow, filled and outlined
settings.draw_cursor()
check(pts == 14 and fills == 1 and strokes == 1, ("cursor: 7-point arrow filled and stroked (%d points)"):format(pts))

print(("menu_test: %d cases ok"):format(cases))
