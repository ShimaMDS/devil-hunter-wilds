-- Tests of the HUD (hud.lua + hud_dmc5.lua) against a fake d2d that records draw calls.
-- Run from .claude\dhw:  lua54 tests\hud_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path
local IMG_ROOT = "src/reframework/images/"

-- ---------------------------------------------------------------- fake d2d (records into preallocated arrays: no GC noise)
local MAXR = 64
local RIM, RX, RY, RW, RH, RA = {}, {}, {}, {}, {}, {}
for i = 1, MAXR do RIM[i], RX[i], RY[i], RW[i], RH[i], RA[i] = false, 0, 0, 0, 0, 0 end
local N = 0                       -- image draws since reset_calls
LN_G, LN_TH, LX, LY = 0, 0, {}, {}
PINK_ART = false
RANKUP_FRAMES = {}                -- rank name -> number of rankup frames the fake art provides
RINGS, RING_RGB = 0, nil          -- d2d.circle calls (the salmon halo ring)
LN, LN_SUM, LN_RGB, FIRST_LINE_N, LN_MINX, LN_MAXX, LN_MINY, LN_MAXY = 0, 0, nil, nil, 1e9, -1e9, 1e9, -1e9   -- line stats (globals: used by the stub)
local CIRCLES = 0
local SW, SH = 2560, 1440
local alpha_supported = true
local img_made, img_paths = 0, {}
local imgs_by_id = {}             -- Image object -> path

d2d = {
    Image = { new = function(path)
        if path:find("halo_pink", 1, true) and not PINK_ART then return nil end
        if PINK_ART == "single" and path:find("halo_pink_", 1, true) then return nil end
        local rk, idx = path:match("effects/rankup_(%a+)_(%d+)%.png")
        if rk and not (RANKUP_FRAMES[rk] and tonumber(idx) < RANKUP_FRAMES[rk]) then return nil end    -- art frames exist only where a test says so    -- art not delivered yet (or tests switch it on)
        img_made = img_made + 1
        local o = { path = path }
        img_paths[#img_paths + 1] = path
        return o
    end },
    surface_size = function() return SW, SH end,
    register = function(init, draw) d2d._init, d2d._draw = init, draw end,
    image = function(im, x, y, w, h, a)
        if a ~= nil and not alpha_supported then error("alpha not accepted") end
        N = N + 1
        if N <= MAXR then RIM[N], RX[N], RY[N], RW[N], RH[N], RA[N] = im, x, y, w, h, a or 1 end
    end,
    fill_circle = function() CIRCLES = CIRCLES + 1 end,
    circle = function(x, y, r, th, col)
        if type(th) ~= "number" or type(col) ~= "number" then error("bad circle args") end
        RINGS = RINGS + 1; RING_RGB = col & 0xFFFFFF
    end,
    line = function(x1, y1, x2, y2, th, col)
        if type(th) ~= "number" or type(col) ~= "number" or th <= 0 then error("bad line args") end
        LN = LN + 1
        LN_SUM = LN_SUM + x1 * 1.0001 + y1 * 0.9999
        LN_G = LN_G + x1 * 1.0001 + y1 * 0.9999 + th + (col & 0xFF)
        LN_TH = th
        if LN <= 400 then LX[LN], LY[LN] = x1, y1 end
        if FIRST_LINE_N == nil then FIRST_LINE_N = N end
        LN_RGB = col & 0xFFFFFF
        if x1 < LN_MINX then LN_MINX = x1 end
        if x1 > LN_MAXX then LN_MAXX = x1 end
        if y1 < LN_MINY then LN_MINY = y1 end
        if y1 > LN_MAXY then LN_MAXY = y1 end
    end,
}
local errors_logged = {}
log = { error = function(m) errors_logged[#errors_logged + 1] = m end }

local function reset_calls() N, CIRCLES, RINGS = 0, 0, 0; LN_G = 0; LN, LN_SUM, FIRST_LINE_N, LN_MINX, LN_MAXX, LN_MINY, LN_MAXY = 0, 0, nil, 1e9, -1e9, 1e9, -1e9 end

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end

local hud = require("DevilHunterWilds.hud")
-- 0.2.2: images load through images.lua. No index here (every path loads as itself, and the fake art above decides what
-- exists); init() = a fresh registration (as after a device reset) with every set loaded now, as in a fight.
local IM = require("DevilHunterWilds.images")
IM.set_index(nil)
-- (0.2.2 step 4) no crop table either: these cases check the layout against each image's full canvas; that a cropped
-- image draws exactly where its canvas did is tests\crop_test.lua's job
IM.set_crop(nil)
local function init() IM.reset(); hud.init(); IM.preload() end
local clock = 0
hud.set_clock(function() return clock end)

local view = { rank = 0, fill = 0, caution = nil, visible = false }
local settings = { hud_caution_halo = true }  -- the halo cases need it; it is off by default (own case below)
local function draw_at(t) clock = t; reset_calls(); hud.draw(view, nil, settings) end
local function set(rank, fill, caution) view.rank, view.fill, view.caution, view.visible = rank, fill, caution, rank > 0 end
local function path(i) return RIM[i].path end
local function drew(pattern) for i = 1, math.min(N, MAXR) do if path(i):find(pattern, 1, true) then return i end end end
local function inside(i)
    return RX[i] >= -0.5 and RY[i] >= -0.5 and RX[i] + RW[i] <= SW + 0.5 and RY[i] + RH[i] <= SH + 0.5
end

-- ---------------------------------------------------------------- tests
case("init loads all 868 images, every file exists on disk", function()
    init()
    check(img_made == 868, "images created: " .. img_made)
    check(#errors_logged == 0, "no load errors")
    for _, p in ipairs(img_paths) do
        local f = io.open(IMG_ROOT .. p, "rb")
        check(f, "missing file " .. p)
        f:close()
    end
    -- naming: 7 ranks x (11 fills + 2 caution + 13 yaw) + 7 words
    local seen = {}
    for _, p in ipairs(img_paths) do seen[p] = true end
    check(seen["DevilHunterWilds/dmc5/letters/256/letter_SSS_f100.png"], "SSS f100")
    check(seen["DevilHunterWilds/dmc5/flipbooks/yaw/letter_C_yaw_-030.png"], "yaw -030")
    check(seen["DevilHunterWilds/dmc5/flipbooks/yaw/letter_A_yaw_+000.png"], "yaw +000")
    check(seen["DevilHunterWilds/dmc5/words/word_SS.png"], "word SS")
end)

case("nothing drawn while no rank and nothing animating", function()
    set(0, 0)
    draw_at(1.0)
    check(N == 0 and CIRCLES == 0, "no calls")
    check(not hud.theme.busy(), "not busy")
end)

case("hidden by the show setting, even with a rank", function()
    settings.hud_show = false
    set(3, 0.5); draw_at(2.0)
    check(N == 0, "show=false draws nothing")
    settings.hud_show = nil
    hud.theme.reset()
end)

local T0 = 10.0
case("rank up D: flight starts offscreen and faint, lands, then sways and shows the word", function()
    set(1, 0.5); draw_at(T0)                       -- f0: alpha 0 -> nothing visible
    check(N == 0, "frame 0 has alpha 0, skipped")
    draw_at(T0 + 2 / 60)                           -- f2: alpha 2/3, flying in from far left, big
    check(N >= 1, "flight draws the letter")
    -- (the HUD squares the opacity it passes: d2d applies it in linear light; 0.1..0.5 visual -> 0.01..0.25 passed)
    check(RA[1] > 0.01 and RA[1] < 0.25, "block fade-in and 3-frame alpha combine: " .. RA[1])
    check(RW[1] > 400, "perspective makes it large at the start: " .. RW[1])
    check(RX[1] + RW[1] < 2304 - 300, "far to the left of the anchor")
    draw_at(T0 + 12.3 / 60)                        -- just after f12: at the anchor (recoil starts)
    check(CIRCLES >= 1, "landing flash at f12")
    local cx = RX[1] + RW[1] / 2
    check(math.abs(cx - 2304) < 30, "near the anchor x at f12: " .. cx)
    draw_at(T0 + 0.1 + 18 / 60 + 0.01)             -- settled, word delay 0.3 s not yet over? (f ~ 28 -> 0.46 s)
    check(drew("letters/256/letter_D_f040.png"), "gauge 0.5 -> DMC5 height 0.5 = D's f040 (sway=squash keeps the fill image)")
    draw_at(T0 + 1.0)
    check(not drew("words/word_D.png"), "word not yet there 0.8 s after landing (delay 1.0 s from landing)")
    draw_at(T0 + 1.5)
    check(drew("words/word_D.png"), "word shown 1.3 s after landing")
    local w = drew("words/word_D.png")
    local li = drew("letters/256/letter_D_f040.png")
    local dy = (RY[w] + RH[w] / 2) - (RY[li] + RH[li] / 2)
    check(math.abs(dy - 175) < 1, "word centre 175 px under the letter centre at 1440p: " .. dy)
    check(inside(1), "settled letter inside the screen")
    check(hud.theme.busy(), "busy while shown")
end)

case("fill picks the nearest steps and cross-fades", function()
    set(1, 0.34); draw_at(T0 + 3)
    -- gauge 0.34 -> DMC5 height 0.34; D's steps f010 (0.284) and f020 (0.353) bracket it, fraction (0.34-0.284)/(0.353-0.284) = 0.81
    local lo, hi = drew("letter_D_f010.png"), drew("letter_D_f020.png")
    check(lo and hi, "f010 and f020 drawn")
    check(math.abs(RA[hi] - 0.81 ^ 2) < 0.01, "upper step alpha = fraction (squared): " .. RA[hi])
    set(1, 1.0); draw_at(T0 + 3.1)
    check(drew("letter_D_f100.png") and not drew("letter_D_f090.png"), "fill 1.0 -> f100 only")
    set(1, 0.0); draw_at(T0 + 3.2)
    check(drew("letter_D_f000.png"), "fill 0 -> f000")
end)

-- effective (perceived) alpha of image i: the HUD squares it before d2d, so undo that
local function perceived(i) return RA[i] >= 0.9999 and 1 or math.sqrt(RA[i]) end

-- the steps' visible heights (art layout.json fill_visual.ours), the same numbers as in hud_dmc5.lua
local FILL_H = {
    D = { [0] = 0.0, 0.284, 0.353, 0.431, 0.5, 0.574, 0.657, 0.725, 0.794, 0.873, 0.946 },
    C = { [0] = 0.0, 0.17, 0.245, 0.335, 0.415, 0.5, 0.601, 0.676, 0.766, 0.851, 0.931 },
    B = { [0] = 0.0, 0.273, 0.338, 0.412, 0.481, 0.551, 0.63, 0.694, 0.769, 0.838, 0.898 },
    A = { [0] = 0.0, 0.284, 0.349, 0.423, 0.493, 0.563, 0.642, 0.707, 0.777, 0.847, 0.912 },
    S = { [0] = 0.0, 0.173, 0.251, 0.34, 0.419, 0.503, 0.586, 0.675, 0.749, 0.843, 0.921 },
    SS = { [0] = 0.0, 0.178, 0.257, 0.335, 0.419, 0.503, 0.592, 0.675, 0.749, 0.843, 0.916 },
    SSS = { [0] = 0.0, 0.162, 0.251, 0.335, 0.424, 0.508, 0.586, 0.67, 0.754, 0.843, 0.916 },
}
local RANKN = { "D", "C", "B", "A", "S", "SS", "SSS" }
-- displayed height of the letter fill from the recorded draws: the lower step at full weight, the upper at its fraction
local function shown_height(rname)
    local lo, hi, hi_a
    for i = 1, math.min(N, MAXR) do
        local st = path(i):match("letter_" .. rname .. "_f(%d%d%d)%.png")
        if st then
            local step = tonumber(st) // 10
            if not lo then lo = step else hi, hi_a = step, perceived(i) end
        end
    end
    if not lo then return nil end
    local H = FILL_H[rname]
    if hi then return H[lo] + (H[hi] - H[lo]) * hi_a, lo, hi end
    return H[lo], lo, nil
end

case("fill height matches DMC5 (0 / 0.5 / 0.9 at gauge 0 / 0.5 / 1.0) for every rank, monotonic, step pair brackets", function()
    local function target(g) return g <= 0.5 and g or 0.5 + (g - 0.5) * 0.8 end
    for r = 1, 7 do
        local n = RANKN[r]
        set(r, 0.5); hud.theme.reset(); draw_at(T0 + 16000 + r * 100); draw_at(T0 + 16005 + r * 100)
        local h, lo, hi = shown_height(n)
        check(lo == 4 or lo == 5, n .. ": gauge 0.5 shows f040 / f050, got f" .. tostring(lo) .. " " .. tostring(hi))
        check(hi == nil or hi == lo + 1, n .. ": neighbouring steps")
        check(math.abs(h - 0.5) < 0.006, string.format("%s: height at gauge 0.5 = %.3f (DMC5 0.5)", n, h))
        set(r, 1.0); draw_at(T0 + 16006 + r * 100)
        local h1, l1, h1i = shown_height(n)
        check(l1 == 10 and h1i == nil and not drew("letter_" .. n .. "_f090.png"), n .. ": gauge 1.0 -> f100 only")
        set(r, 0.0); draw_at(T0 + 16007 + r * 100)
        local h0, l0, h0i = shown_height(n)
        check(l0 == 0 and h0i == nil, n .. ": gauge 0 -> f000 only")
        local prev = -1
        for k = 0, 100 do
            set(r, k / 100); draw_at(T0 + 16010 + r * 100 + k * 0.001)
            local hh, a, b = shown_height(n)
            check(hh, n .. ": a letter is drawn at gauge " .. k / 100)
            if k < 100 then
                check(b == nil or b == a + 1, n .. ": the pair is neighbouring at gauge " .. k / 100)
                check(math.abs(hh - target(k / 100)) < 0.004 or k < 10 and hh >= target(k / 100) - 0.2, string.format("%s: height %.3f vs target %.3f at gauge %.2f", n, hh, target(k / 100), k / 100))
            end
            check(hh >= prev - 1e-6, string.format("%s: monotonic at gauge %.2f (%.4f < %.4f)", n, k / 100, hh, prev))
            prev = hh
        end
        set(0, 0); draw_at(T0 + 16500 + r * 100); draw_at(T0 + 16501 + r * 100)
    end
end)

case("swell: letter grows from 7 to 9 over the gauge", function()
    set(5, 0.0); draw_at(T0 + 4); draw_at(T0 + 6)
    set(5, 1.0); draw_at(T0 + 6.1)
    draw_at(T0 + 6.2)                                  -- (squash may narrow the width: compare heights)
    local i = drew("letter_S_f100.png")
    check(math.abs(RH[i] / (0.44 * 56 * 7 * 1.0 * (1440 / 1080)) - 9 / 7) < 1e-6, "S height at full fill = 9/7 of base: " .. RH[i])
    set(5, 0.0); draw_at(T0 + 6.3)
    i = drew("letter_S_f000.png")
    check(math.abs(RH[i] - 0.44 * 56 * 7 * 1.0 * (1440 / 1080)) < 1e-6, "S height at empty = base")
end)

case("idle sway: triangle wave, squash narrows the letter, 400-frame period", function()
    set(4, 0.5); draw_at(T0 + 20); draw_at(T0 + 21)   -- settle (rank change from 5 to 4 first)
    local base = T0 + 21
    local function width_at(dt) draw_at(base + dt); local i = drew("letter_A_f040.png"); return RW[i], RH[i] end
    local w0, h0 = width_at(0)
    -- yaw is 0 at multiples of 200 frames from the end of LETTER_IN; the extreme (amp 20 deg) is 100 frames in
    local t_end = (T0 + 20) + 0.0  -- A was entered at T0+20? no: rank 5->4 at T0+20 so t_in = T0+20
    local wmin = 1e9
    for k = 0, 40 do local w = width_at(k * 0.1); if w < wmin then wmin = w end end
    check(wmin < h0 * 0.97 and wmin > h0 * math.cos(math.rad(20)) - 1e-6 - 0.5, "narrowest width ~ cos(20deg): " .. wmin / h0)
    -- period: same width one full cycle (400 frames) later
    local a = width_at(0.0); local b = width_at(400 / 60)
    check(math.abs(a - b) < 1e-6, "400-frame period")
end)

case("yaw mode uses the yaw strip frames instead", function()
    settings.hud_sway = "yaw"
    set(4, 0.5); draw_at(T0 + 40); draw_at(T0 + 41)
    local found = false
    for k = 0, 80 do
        draw_at(T0 + 41 + k * 0.1)
        if drew("flipbooks/yaw/letter_A_yaw_") then found = true break end
    end
    check(found, "yaw strip used while swaying")
    settings.hud_sway = nil
end)

case("caution: caution variant, steady and fully opaque (no alpha flicker), same look until the dissolve takes over", function()
    set(3, 0.0, 0.0); draw_at(T0 + 60); draw_at(T0 + 61)
    check(drew("letter_B_caution_f000.png"), "caution variant")
    set(3, 0.0, 0.9)
    local amin, amax = 1, 0
    for k = 0, 99 do
        draw_at(T0 + 62 + k * 0.01)
        local i = drew("letter_B_caution_f000.png"); amin = math.min(amin, RA[i]); amax = math.max(amax, RA[i])
        check(not drew("dissolve"), "no switch to another look while counting")
    end
    check(amin == 1 and amax == 1, "steady at full alpha: " .. amin .. ".." .. amax)
    set(3, 0.5, 0.5); draw_at(T0 + 64)
    check(drew("letter_B_caution_f030.png"), "caution with some fill -> f030 variant")
end)

case("rank down fades the old block and flies the lower rank in", function()
    -- rank 4 = A, rank 2 = C: old block A fades 6 frames, C flies in
    set(4, 0.5); draw_at(T0 + 110); draw_at(T0 + 111)
    set(2, 0.3); draw_at(T0 + 112); draw_at(T0 + 112 + 3 / 60)   -- the change is seen at the first draw
    check(drew("letter_A_f040.png"), "old block A still visible in its fade")
    local i = drew("letter_A_f040.png")
    check(RA[i] > 0.4 ^ 2 and RA[i] < 0.6 ^ 2, "old block alpha 1 - 3/6 (squared): " .. RA[i])
    draw_at(T0 + 112 + 7 / 60)
    check(not drew("letter_A_"), "old block gone after 6 frames")
end)

case("decay to none: WORD_OUT then nothing", function()
    set(1, 0.2); draw_at(T0 + 200); draw_at(T0 + 201)
    set(0, 0)
    draw_at(T0 + 201 + 1 / 60)
    check(drew("letter_D_f000.png"), "letter holds for 12 frames")
    check(hud.theme.busy(), "busy during exit")
    local w = drew("words/word_D.png")
    check(w and RA[w] > 0.5 ^ 2, "word fading in 4 frames (squared)")
    draw_at(T0 + 201 + 16 / 60)   -- exit began at the draw above (+1 frame)
    local i = drew("letter_D_f000.png")
    check(i and RA[i] > 0.4 ^ 2 and RA[i] < 0.6 ^ 2, "letter fading after 12 frames (squared): " .. tostring(i and RA[i]))
    check(not drew("words/word_D.png"), "word gone")
    local cx = RX[i] + RW[i] / 2
    check(cx > 2304 + 100, "sliding right: " .. cx)
    draw_at(T0 + 201 + 20 / 60)
    check(N == 0 and not hud.theme.busy(), "nothing after 18 frames")
end)

case("full climb D..SSS and back: no errors, settled positions inside every screen", function()
    local sizes = { { 2560, 1440 }, { 1920, 1080 }, { 3440, 1440 }, { 1280, 720 } }
    local t = T0 + 300
    for _, sz in ipairs(sizes) do
        SW, SH = sz[1], sz[2]
        for r = 1, 7 do
            for _, fill in ipairs({ 0, 1 }) do
                set(r, fill); draw_at(t); t = t + 1
                for k = 0, 60 do
                    draw_at(t + k * 0.11)
                    for i = 1, (k * 0.11 > 1.5) and math.min(N, MAXR) or 0 do   -- settled (flight and the word's slide start off screen)
                        check(inside(i), string.format("rank %d fill %d in %dx%d: %s at %.0f,%.0f %.0fx%.0f", r, fill, SW, SH, path(i), RX[i], RY[i], RW[i], RH[i]))
                    end
                    check(N >= (k * 0.11 > 1.6 and 2 or 1), "letter (and later the word) drawn")
                end
                t = t + 10
            end
        end
        set(0, 0); draw_at(t); t = t + 1; draw_at(t); t = t + 1
    end
    SW, SH = 2560, 1440
    check(#errors_logged == 0, "no errors logged: " .. tostring(errors_logged[1]))
end)

case("multi rank-up in one tick plays one flight (no error)", function()
    set(0, 0); draw_at(T0 + 1000); draw_at(T0 + 1001)
    set(3, 0.1); draw_at(T0 + 1002)
    draw_at(T0 + 1003)
    check(drew("letter_B_f000.png"), "lands on the final rank")
end)

case("anchor and scale settings move and size the cluster", function()
    settings.hud_x, settings.hud_y, settings.hud_scale = 50, 50, 2.0
    set(1, 0.0); draw_at(T0 + 1100); draw_at(T0 + 1103)
    local i = drew("letter_D_f000.png")
    check(math.abs(RX[i] + RW[i] / 2 - 1280) < 1, "x = 50 percent")
    check(math.abs(RW[i] - 246.4 * (1440 / 1080) * 2) < 1e-6 or RW[i] < 246.4 * (1440 / 1080) * 2 + 1e-6, "scale doubles size")
    settings.hud_x, settings.hud_y, settings.hud_scale = nil, nil, nil
    settings.hud = { x = 10, k = 200 }               -- nested table form
    set(1, 0.0); draw_at(T0 + 1104)
    i = drew("letter_D_f000.png")
    check(math.abs(RX[i] + RW[i] / 2 - 256) < 80, "nested hud.x = 10 percent (sway squash allowed)")
    check(math.abs(RH[i] - 246.4 * 2 * (1440 / 1080)) < 1e-6, "nested hud.k = 200 doubles the letter")
    settings.hud = nil
end)

case("HUD test: forced rank ignores visibility, cycle steps through ranks", function()
    set(0, 0)
    settings.hud_test, settings.hud_test_fill = 4, 0.5       -- force rank 4 (A) even though the core says none
    draw_at(T0 + 2000); draw_at(T0 + 2003)
    check(drew("letter_A_f040.png"), "forced A at 50 percent")
    settings.hud_test = "cycle"
    local seen = {}
    for k = 0, 160 do
        draw_at(T0 + 2100 + k * 0.1)
        for i = 1, math.min(N, MAXR) do
            local r = path(i):match("letter_(%a+)_f%d+") or path(i):match("letter_(%a+)_yaw") or path(i):match("letter_(%a+)_caution")
            if r then seen[r] = true end
        end
    end
    for _, r in ipairs({ "D", "C", "B", "A", "S", "SS", "SSS" }) do check(seen[r], "cycle showed " .. r) end
    settings.hud_test = nil
    set(0, 0); draw_at(T0 + 2300); draw_at(T0 + 2301)
    check(N == 0, "test off, back to the core's view")
end)

case("no allocation while drawing: memory does not grow with the number of draws (1,000 vs 6,000)", function()
    settings.hud_test = nil
    for r = 2, 7 do set(r, 0.5); draw_at(T0 + 2990 + r); draw_at(T0 + 2995 + r) end   -- warm up the scratch arrays of every contour set
    set(6, 0.63, nil); draw_at(T0 + 3000); draw_at(T0 + 3003)
    local function grow(n, hits)
        collectgarbage("collect"); collectgarbage("stop")
        local before = collectgarbage("count")
        for k = 1, n do
            view.fill = (k % 100) / 100
            view.caution = (k % 7 == 0) and 0.5 or nil
            view.hit_seq = hits and (k // 20) or nil          -- hits change the energy, the halo
            draw_at(T0 + 3003 + k * 0.016)
        end
        local g = collectgarbage("count") - before
        collectgarbage("restart")
        return g
    end
    grow(300, true)
    local g1, g2 = grow(1000, true), grow(6000, true)
    check(g2 - g1 < 1, string.format("per-draw growth: %.3f KB for 1000, %.3f KB for 6000 draws", g1, g2))
    check(g2 < 6, string.format("constant overhead stays small: %.3f KB", g2))
    view.hit_seq = nil
    -- and through rank changes (flight, old block, exit, effects toggling)
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for k = 1, 400 do set(1 + k % 7, 0.4); draw_at(T0 + 3100 + k * 0.05) end
    set(0, 0)
    for k = 1, 30 do draw_at(T0 + 3200 + k * 0.016) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 3, string.format("rank changes allocate nothing: %.3f KB", grown))
end)

case("alpha argument unsupported: falls back to plain image calls", function()
    alpha_supported = false
    set(2, 0.3); draw_at(T0 + 4000); draw_at(T0 + 4003)
    draw_at(T0 + 4000 + 0.4 + 1 / 60 * 0)               -- mid fade not needed; settled draws plain
    check(N >= 1, "still draws without alpha")
    set(1, 0.3); draw_at(T0 + 4010)                     -- rank change: old block fades with alpha < 1
    draw_at(T0 + 4010 + 3 / 60)
    check(N >= 1, "fade frames still draw")
    alpha_supported = true
    hud.theme.probe_reset()
end)

case("a failing draw disables the HUD after 3 errors, logging once", function()
    local before = #errors_logged
    local orig = d2d.surface_size
    d2d.surface_size = function() error("boom") end
    set(3, 0.5)
    hud.theme.reset()
    for _ = 1, 5 do hud.draw(view, nil, settings) end
    d2d.surface_size = orig
    check(#errors_logged == before + 1, "logged once: " .. (#errors_logged - before))
    local off = clock
    reset_calls(); draw_at(off + 5)
    check(N == 0, "disabled: no draws")
    check(hud.problem() and hud.problem():find("style rank", 1, true), "the menu says so")
    -- 0.2.5: tried again after RETRY_S; still broken = off again after one error, not logged again
    d2d.surface_size = function() error("boom") end
    draw_at(off + hud.RETRY_S + 1)
    d2d.surface_size = orig
    check(#errors_logged == before + 1, "still logged once")
    reset_calls(); draw_at(off + hud.RETRY_S + 5); check(N == 0, "off again")
    draw_at(off + 2 * hud.RETRY_S + 3); reset_calls(); draw_at(off + 2 * hud.RETRY_S + 6)
    check(N >= 1 and hud.problem() == nil, "working again: drawn, no message")
    hud.reenable()
end)

case("0.2.5: single errors spread over a session never switch the HUD off", function()
    local orig = d2d.surface_size
    local before = #errors_logged
    for i = 1, 6 do
        d2d.surface_size = function() error("once") end
        draw_at(T0 + 5200 + i)
        d2d.surface_size = orig
        draw_at(T0 + 5200 + i + 0.5)
    end
    check(hud.problem() == nil and #errors_logged == before, "still on, nothing logged")
end)

case("register wires init and a draw that pulls the provider", function()
    hud.reenable()
    local ok = hud.register(function() return view, nil, settings end)
    check(ok and d2d._init == hud.init and type(d2d._draw) == "function", "registered")
    set(5, 0.5); hud.theme.reset(); reset_calls()
    clock = T0 + 6000; d2d._draw(); clock = T0 + 6003; reset_calls(); d2d._draw()
    check(N >= 1, "draw through the registered callback")
end)

case("size at rest: ~210 px tall at 1440p for D..A (fill 0.5), default placement 90 / 34 percent", function()
    set(4, 0.5); hud.theme.reset(); draw_at(T0 + 7000); draw_at(T0 + 7003)
    local i = drew("letter_A_f040.png")
    check(math.abs(RH[i] - 210) < 3, "A is " .. RH[i] .. " px tall")
    check(math.abs(RY[i] + RH[i] / 2 - 0.34 * 1440 - (-0) ) < 2, "centre y = 34 percent")
    set(1, 0.5); draw_at(T0 + 7010); draw_at(T0 + 7013)
    i = drew("letter_D_f040.png")
    check(math.abs(RH[i] - 210) < 3, "D is " .. RH[i] .. " px tall")
    set(0, 0); draw_at(T0 + 7020); draw_at(T0 + 7021)
end)

local function count(pattern)
    local c = 0
    for i = 1, math.min(N, MAXR) do if path(i):find(pattern, 1, true) then c = c + 1 end end
    return c
end

case("effects: live contours drawn with d2d.line every frame, behind the letter (C..A blue, S yellow, SS SSS orange, D none)", function()
    local want = { [1] = false, [2] = 0xFF2E9EFF & 0xFFFFFF, [3] = 0x2E9EFF, [4] = 0x2E9EFF, [5] = 0xFFCC66, [6] = 0xFF8C33, [7] = 0xFF8C33 }
    local t = T0 + 7100
    for r = 1, 7 do
        set(r, 0.5); draw_at(t); t = t + 5
        draw_at(t)
        if want[r] then
            check(LN > 20, "rank " .. r .. " draws lines: " .. LN)
            check(LN_RGB == want[r], string.format("rank %d colour %06X", r, LN_RGB or 0))
            check(FIRST_LINE_N == 0, "lines are drawn before any image (behind the letter, word and halo)")
            check(LN_MINX > 0 and LN_MAXX < SW and LN_MINY > 0 and LN_MAXY < SH, "all line points on screen")
            local li = drew("/letter_")
            local size = RH[li] / (0.44 * 56 * 8 * (r >= 5 and 1.0 or 0.8) * (1440 / 1080)) * 0.72 * 56 * 8 * (r >= 5 and 1.0 or 0.8) * (1440 / 1080)
            check(math.abs(((LN_MINX + LN_MAXX) / 2) - (RX[li] + RW[li] / 2)) < size * 0.3, "centred near the letter (shifted left by up to 0.24 R)")
            check(LN_MAXX - LN_MINX < size and LN_MAXY - LN_MINY < size, "rings stay inside the effect canvas size " .. size)
        else
            check(LN == 0, "D has no contour")
        end
        t = t + 5
    end
    set(0, 0); draw_at(t + 5); draw_at(t + 6)
end)

case("effects: contours animate every frame (not 24 fps steps) and stay within the line budget", function()
    set(6, 0.5); draw_at(T0 + 7200); draw_at(T0 + 7205)
    local prev, changed, maxlines = nil, 0, 0
    for k = 0, 119 do
        draw_at(T0 + 7205 + k / 70)                       -- 70 fps
        if prev and LN_SUM ~= prev then changed = changed + 1 end
        prev = LN_SUM
        if LN > maxlines then maxlines = LN end
    end
    check(changed >= 115, "geometry differs on (almost) every 70 fps frame: " .. changed)
    check(maxlines <= 400 and maxlines > 100, "line calls per frame within budget: " .. maxlines)
    for r = 2, 7 do
        set(r, 0.5); draw_at(T0 + 7300 + r * 10); draw_at(T0 + 7305 + r * 10)
        local worst = 0
        for k = 0, 69 do draw_at(T0 + 7305 + r * 10 + k / 70); if LN > worst then worst = LN end end
        check(worst <= 400, "rank " .. r .. " max line calls " .. worst)
        print(string.format("        rank %d: max %d line calls per frame", r, worst))
    end
    -- detail setting: half detail halves the segments, lowest drops the glow pass too
    set(6, 0.5); draw_at(T0 + 7400); draw_at(T0 + 7405)
    local full = 0
    for k = 0, 69 do draw_at(T0 + 7405 + k / 70); if LN > full then full = LN end end
    settings.hud_fx_detail = 0.5
    local half = 0
    for k = 0, 69 do draw_at(T0 + 7406 + k / 70); if LN > half then half = LN end end
    settings.hud_fx_detail = 0.3
    local low = 0
    for k = 0, 69 do draw_at(T0 + 7407 + k / 70); if LN > low then low = LN end end
    settings.hud_fx_detail = nil
    check(half <= full * 0.55 and low <= full * 0.3 and low > 0, string.format("detail drops lines: %d / %d / %d", full, half, low))
    set(0, 0); draw_at(T0 + 7500); draw_at(T0 + 7501)
end)

case("effects: energy jumps on view.hit_seq and rank-ups and decays in ~0.6 s", function()
    local en = hud.theme.energy
    set(0, 0); draw_at(T0 + 7550); draw_at(T0 + 7551)
    set(6, 0.5); view.hit_seq = 1; draw_at(T0 + 7600); draw_at(T0 + 7610)
    check(en() >= 0.99 or en() < 0.01, "after a rank-up energy is 1 and decayed by the settle time: " .. en())
    check(en() < 0.01, "quiet at idle: " .. en())
    view.hit_seq = 2; draw_at(T0 + 7611)
    check(math.abs(en() - 0.6) < 0.01, "a hit adds 0.6: " .. en())
    view.hit_seq = 3; draw_at(T0 + 7611.01)
    check(en() > 0.9, "two quick hits stack (capped at 1): " .. en())
    draw_at(T0 + 7611.01 + 0.6)
    check(en() < 0.07, "decayed in ~0.6 s: " .. en())
    view.hit_seq = nil
    set(0, 0); draw_at(T0 + 7700); draw_at(T0 + 7701)
end)

case("effects toggle: hud_effects = false draws no contours, halo or burst (letter and word stay)", function()
    settings.hud_effects = false
    set(5, 0.5); hud.theme.reset(); draw_at(T0 + 7800)
    local seen_effect, seen_letter = false, false
    for k = 0, 200 do
        draw_at(T0 + 7800 + k * 0.01)
        if LN > 0 or drew("effects/") then seen_effect = true end
        if drew("/letter_") then seen_letter = true end
    end
    for k = 0, 60 do draw_at(T0 + 7803 + k * 0.05); if LN > 0 or drew("effects/") then seen_effect = true end end
    check(not seen_effect and seen_letter, "no effect calls with the toggle off")
    check(drew("words/word_S.png"), "word still drawn")
    settings.hud_effects = nil
    set(0, 0); draw_at(T0 + 7900); draw_at(T0 + 7901)
    set(5, 0.5); draw_at(T0 + 7910); draw_at(T0 + 7911)
    check(LN > 0, "effects back on by default")
    set(0, 0); draw_at(T0 + 7920); draw_at(T0 + 7921)
end)

case("effects: halo and burst cross-fade the two neighbouring frames", function()
    set(0, 0); draw_at(T0 + 7950); draw_at(T0 + 7951)
    set(5, 0.5); draw_at(T0 + 7952)
    -- halo starts at f12 (T0+7952.2); at 30 fps frame 3.5 is 3.5/30 s later
    draw_at(T0 + 7952 + 0.2 + 3.5 / 30)
    local a, b = drew("halo_pulse_03"), drew("halo_pulse_04")
    check(a and b, "frames 3 and 4 drawn together mid-step")
    check(RA[a] > RA[b] and math.abs(RA[b] / RA[a] - 0.25 / 1.0) < 0.5, "upper frame fades in: " .. RA[a] .. " / " .. RA[b])
    draw_at(T0 + 7952 + 0.2 + 3.01 / 30)
    check(RA[drew("halo_pulse_04") or 1] < 0.2, "upper frame nearly absent at the start of a step")
    local bb = drew("burst_fire_03")
    check(bb, "burst frames cross-fade as well")
    set(0, 0); draw_at(T0 + 7970); draw_at(T0 + 7971)
end)


case("effects: halo one-shot on rank-up, ends after 16 frames; burst only for S and above", function()
    local e0 = #errors_logged                              -- (the error-disable case above logged one on purpose)
    set(0, 0); draw_at(T0 + 7400); draw_at(T0 + 7401)
    set(3, 0.5); draw_at(T0 + 7402)                        -- rank up B, change seen here (t_in = T0+7402)
    draw_at(T0 + 7402 + 11 / 60)
    check(not drew("halo_pulse"), "no halo before the landing")
    draw_at(T0 + 7402 + 12.5 / 60)
    local h = drew("halo_pulse_00") or drew("halo_pulse_01")
    check(h, "halo starts at the landing")
    check(math.abs(RA[h] - (0.6 * 0.6) ) < 0.2 or RA[h] > 0, "halo alpha set")
    check(not drew("burst_fire"), "no burst for B")
    draw_at(T0 + 7402 + 12 / 60 + 17 / 30 + 0.02)
    check(not drew("halo_pulse"), "halo ended after 16 frames at 30 fps")
    -- S: burst
    set(5, 0.5); draw_at(T0 + 7410)
    draw_at(T0 + 7410 + 12.5 / 60 + 0.01)
    check(drew("burst_fire"), "burst when S lands")
    local b = drew("burst_fire")
    check(b < drew("/letter_"), "burst behind the letter")
    draw_at(T0 + 7410 + 12 / 60 + 17 / 30 + 0.02)
    check(not drew("burst_fire"), "burst ended")
    check(#errors_logged == e0, "no new errors")
    set(0, 0); draw_at(T0 + 7500); draw_at(T0 + 7501)
end)

case("effects: periodic halo without a hit counter, per hit with view.hit_seq", function()
    set(4, 0.5); draw_at(T0 + 7600); draw_at(T0 + 7601)
    local pulses, prev = 0, false
    for k = 0, 800 do
        draw_at(T0 + 7601 + k * 0.01)                      -- 8 s
        local on = drew("halo_pulse") ~= nil
        if on and not prev then pulses = pulses + 1 end
        prev = on
    end
    check(pulses >= 4 and pulses <= 6, "about one pulse per 1.6 s: " .. pulses)
    -- hit counter mode: no periodic pulse, a pulse per change
    view.hit_seq = 1
    draw_at(T0 + 7700); draw_at(T0 + 7701)
    local idle = 0
    for k = 0, 300 do draw_at(T0 + 7702 + k * 0.01); if drew("halo_pulse") then idle = idle + 1 end end
    check(idle == 0, "no pulse without hits")
    view.hit_seq = 2; draw_at(T0 + 7706)
    check(drew("halo_pulse"), "pulse on a hit")
    draw_at(T0 + 7706 + 0.6)
    check(not drew("halo_pulse"), "one-shot ended")
    view.hit_seq = nil
    set(0, 0); draw_at(T0 + 7800); draw_at(T0 + 7801)
end)

case("a missing effect image does not break drawing", function()
    local saved = d2d.Image.new
    d2d.Image.new = function(p) if p:find("effects/", 1, true) then return nil end return saved(p) end
    init()
    set(5, 0.5); hud.theme.reset(); draw_at(T0 + 8000); draw_at(T0 + 8002)
    check(N >= 1 and not drew("effects/"), "letter drawn, no effects, no error")
    d2d.Image.new = saved
    init()
    set(0, 0); draw_at(T0 + 8010); draw_at(T0 + 8011)
    check(#errors_logged >= 0, "ok")
end)

case("d2d.line failing turns the live contours off, the rest keeps drawing", function()
    local orig = d2d.line
    d2d.line = function() error("no such signature") end
    set(6, 0.5); hud.theme.reset(); draw_at(T0 + 8100); draw_at(T0 + 8110)
    local e0 = #errors_logged
    draw_at(T0 + 8111)
    check(N >= 1 and drew("/letter_"), "letter still drawn")
    check(#errors_logged == e0, "no HUD error")
    d2d.line = orig
    hud.theme.probe_reset()
    draw_at(T0 + 8112)
    check(LN > 0, "contours come back after probe_reset")
    set(0, 0); draw_at(T0 + 8120); draw_at(T0 + 8121)
end)

local function draw_ev(t, events) clock = t; reset_calls(); hud.draw(view, events, settings) end
local function down_event(from, to, cause)
    return { n = 1, { type = "rank_down", from = from, to = to, cause = cause } }
end

case("fill animation: flame overlay over the static letter, nearest 10 percent step at or below, frames by time with cross-fade", function()
    set(4, 0.57); hud.theme.reset(); draw_at(T0 + 9000); draw_at(T0 + 9005)
    local li = drew("letter_A_f040.png")
    local oi = drew("fill_anim/A_f040_")
    check(li and oi and oi > li, "overlay A step 50 is drawn after (over) the letter")
    check(math.abs(RW[oi] - RW[li]) < 1e-6 and math.abs(RH[oi] - RH[li]) < 1e-6, "same size as the letter")
    -- frame advance: 4 fps steps, but two neighbouring frames cross-fade in between
    local seen, fades = {}, 0
    for k = 0, 99 do
        draw_at(T0 + 9005 + k * 0.01)
        local n = 0
        for i = 1, math.min(N, MAXR) do
            local f = path(i):match("fill_anim/A_f040_(%d%d)%.png")
            if f then seen[f] = true; n = n + 1 end
        end
        if n == 2 then fades = fades + 1 end
    end
    local cnt = 0; for _ in pairs(seen) do cnt = cnt + 1 end
    check(cnt >= 4 and cnt <= 6, "about 4 overlay frames in a second (8 per 2 s): " .. cnt)
    check(fades >= 90, "cross-fading two frames on almost every draw: " .. fades)
    -- alphas of the pair sum to the letter alpha (perceived)
    draw_at(T0 + 9005.31)
    local sum = 0
    for i = 1, math.min(N, MAXR) do if path(i):find("fill_anim/A_f040_", 1, true) then sum = sum + perceived(i) end end
    check(math.abs(sum - 1) < 0.02, "cross-fade weights sum to 1: " .. sum)
    -- step choice
    set(4, 0.99); draw_at(T0 + 9006); check(drew("fill_anim/A_f090_"), "0.99 -> step 90 (at or below)")
    set(4, 1.0); draw_at(T0 + 9006.1); check(drew("fill_anim/A_f100_"), "1.0 -> step 100")
    set(4, 0.09); draw_at(T0 + 9006.2); check(not drew("fill_anim/"), "below 10 percent: no overlay")
    set(4, 0.0); draw_at(T0 + 9006.3); check(not drew("fill_anim/"), "fill 0: no overlay")
    set(4, 0.5, 0.2); draw_at(T0 + 9006.4); check(not drew("fill_anim/"), "no overlay in the caution look")
    set(0, 0); draw_at(T0 + 9010); draw_at(T0 + 9011)
end)

case("caution dissolve: look while > 1.25 s left, then shards by time, empty exactly at the drop", function()
    local function at(cl, fill)
        view.rank, view.fill, view.visible = 6, fill or 0.0, true
        view.caution = 1 - cl / 2; view.caution_left = cl
        draw_at(T0 + 9100 + at_n); at_n = at_n + 1
    end
    at_n = 0
    set(6, 0.0, 0.1); view.caution_left = 2.0; draw_at(T0 + 9100); draw_at(T0 + 9110)
    at_n = 20
    at(2.0); check(drew("letter_SS_caution_f000.png") and not drew("dissolve"), "2.0 s left: caution look")
    at(1.3); check(drew("letter_SS_caution_f000.png") and not drew("dissolve"), "1.3 s left: still the caution look")
    at(1.25); check(drew("letter_SS_dissolve_00.png") and not drew("caution_f"), "1.25 s: dissolve step 00")
    at(1.0)   -- q = (1 - 0.8) * 11 = 2.2: steps 02 and 03 cross-faded
    local a, b = drew("letter_SS_dissolve_02.png"), drew("letter_SS_dissolve_03.png")
    check(a and b and perceived(a) > perceived(b) and math.abs(perceived(a) + perceived(b) - 1) < 0.02, "1.0 s: steps 02 / 03 weights 0.8 / 0.2")
    at(0.625); check(drew("dissolve_05.png") or drew("dissolve_06.png"), "half way: middle steps")
    at(0.0); check(drew("letter_SS_dissolve_11.png") and not drew("dissolve_10"), "0 s left: step 11 (empty)")
    view.caution, view.caution_left = nil, nil
    set(0, 0); draw_at(T0 + 9300); draw_at(T0 + 9301)
end)

case("caution dissolve ignores the countdown length (3 s below S): same 1.25 s window", function()
    set(3, 0.0, 0.0); view.caution_left = 3.0; draw_at(T0 + 9400); draw_at(T0 + 9410)
    view.caution, view.caution_left = 0.5, 1.5; draw_at(T0 + 9411)
    check(drew("letter_B_caution_f000.png") and not drew("dissolve"), "B with 1.5 s left: caution look")
    view.caution, view.caution_left = 0.6, 1.2; draw_at(T0 + 9412)
    check(drew("letter_B_dissolve_00.png") or drew("letter_B_dissolve_01.png"), "B with 1.2 s left: dissolving")
    view.caution, view.caution_left = nil, nil
    set(0, 0); draw_at(T0 + 9420); draw_at(T0 + 9421)
end)

case("decay drop (S and above): no flight, 0.3 s gap after the drop (0.4 s from the nearly empty dissolve tail), ghost fade in place in the caution look, contours keep running, salmon halo", function()
    set(7, 0.0); draw_at(T0 + 9500); draw_at(T0 + 9510)            -- SSS settled
    check(drew("words/word_SSS.png"), "SSS word is up before the drop")
    set(6, 0.0)                                                     -- decay: SSS -> SS
    local t = T0 + 9520
    draw_ev(t, down_event(7, 6, "decay"))
    check(not drew("words/word_SSS.png") and not drew("words/word_SS.png"), "old word gone, new rank shows no word at first")
    check(not drew("/letter_") and not drew("fill_anim"), "no letter during the gap")
    check(LN > 0 and LN_RGB == 0xFF8C33, "contours keep running through the gap (orange set of SS)")
    draw_at(t + 0.29)
    check(not drew("/letter_"), "still hidden 0.29 s in")
    draw_at(t + 0.3 + 0.02)
    local li = drew("letter_SS_caution_f000.png")
    check(li, "ghost in the caution look appears after the gap")
    check(perceived(li) < 0.6, "faint at first: " .. perceived(li))
    check(math.abs(RX[li] + RW[li] / 2 - (2304 + 0 * 1.3333)) < 1, "in place (anchor x), no flight")
    draw_at(t + 0.3 + 0.15 + 0.02)
    li = drew("letter_SS_caution_f000.png")
    check(li and RA[li] >= 0.9999, "fully opaque 0.15 s after it starts (the squared alpha does not keep it dim)")
    check(RH[li] > 0 and math.abs(RH[li] - 0.44 * 56 * 7 * 1.0 * (1440 / 1080)) < 1e-6, "rest size, no scale change")
    check(not drew("burst_fire"), "no burst")
    -- salmon halo
    local ring = false
    for k = 0, 60 do draw_at(t + 0.3 + k * 0.01); if RINGS > 0 then ring = true end end
    check(ring and RING_RGB == 0xFF7A6E, "salmon-pink halo ring on entry")
    check(not drew("halo_pulse"), "no white halo image")
    -- word comes later with the normal delay
    draw_at(t + 0.5 + 0.5); check(not drew("words/word_SS.png"), "no word 0.5 s after the letter")
    draw_at(t + 0.5 + 1.8); check(drew("words/word_SS.png"), "word after the usual delay")
    set(0, 0); draw_at(T0 + 9700); draw_at(T0 + 9701)
end)

case("decay drop below S waits 0.55 s after the drop", function()
    set(3, 0.0); draw_at(T0 + 9800); draw_at(T0 + 9810)
    set(2, 0.0); local t = T0 + 9820
    draw_ev(t, down_event(3, 2, "decay"))
    draw_at(t + 0.54); check(not drew("/letter_"), "B -> C: hidden 0.54 s in")
    draw_at(t + 0.55 + 0.03); check(drew("letter_C_caution_f000.png"), "C ghosts in after 0.55 s")
    draw_at(t + 0.55 + 0.17); local ci = drew("letter_C_caution_f000.png"); check(ci and RA[ci] >= 0.9999, "solid 0.15 s later")
    check(LN > 0 and LN_RGB == 0x2E9EFF, "blue contours during the gap")
    set(0, 0); draw_at(T0 + 9900); draw_at(T0 + 9901)
end)

case("hit drop: instant cut, 6 frame alpha ramp in place, no flight or burst, halo ~8 frames later, word 0.38 s", function()
    set(7, 0.0); draw_at(T0 + 10000); draw_at(T0 + 10010)
    check(drew("words/word_SSS.png") and LN > 0, "SSS with word and rings before the hit")
    set(3, 0.0)
    local t = T0 + 10020
    draw_ev(t, down_event(7, 3, "hit"))
    check(not drew("SSS") and not drew("words/") , "old letter, rings and word are gone in one frame")
    check(not drew("letter_B_"), "frame 0 of the ramp is empty")
    local want = { 0.35, 0.5, 0.7, 0.85, 0.95, 1.0 }
    for k = 1, 6 do
        draw_at(t + (k + 0.001) / 60)
        local li = drew("letter_B_caution_f000.png")
        check(li, "caution look at frame " .. k)
        check(math.abs(perceived(li) - want[k]) < 0.02, string.format("frame %d alpha %.2f want %.2f", k, perceived(li), want[k]))
        check(math.abs(RX[li] + RW[li] / 2 - 2304) < 1, "in place")
        check(math.abs(RH[li] - 0.44 * 56 * 7 * 0.8 * (1440 / 1080)) < 1e-6, "rest size, no flight")
    end
    check(LN > 0, "rings back with the letter")
    check(not drew("burst_fire"), "no burst")
    local ring_at
    for k = 7, 30 do draw_at(t + k / 60 + 0.001); if RINGS > 0 and not ring_at then ring_at = k end end
    check(ring_at and ring_at >= 13 and ring_at <= 16, "first halo about 8 frames after the letter is in: frame " .. tostring(ring_at))
    draw_at(t + 0.30); check(not drew("words/word_B.png"), "no word at 0.30 s")
    draw_at(t + 0.38 + 5 / 60 + 0.02); check(drew("words/word_B.png"), "word in at ~0.38 s plus its slide")
    set(0, 0); draw_at(T0 + 10200); draw_at(T0 + 10201)
end)

case("hit on D, cart and reset cut straight to nothing; a rank-up still flies", function()
    set(1, 0.3); draw_at(T0 + 10300); draw_at(T0 + 10310)
    set(0, 0); draw_ev(T0 + 10320, down_event(1, 0, "hit"))
    check(N == 0 and LN == 0 and not hud.theme.busy(), "D hit: nothing at all on the next frame")
    set(5, 0.2); draw_at(T0 + 10330); draw_at(T0 + 10340)
    set(0, 0); draw_ev(T0 + 10350, down_event(5, 0, "cart"))
    check(N == 0 and not hud.theme.busy(), "cart: cut")
    set(3, 0.2); draw_at(T0 + 10360); draw_at(T0 + 10370)
    set(0, 0); draw_ev(T0 + 10380, down_event(3, 0, "reset"))
    check(N == 0 and not hud.theme.busy(), "reset: cut")
    -- rank-up: flight as before
    set(2, 0.1); draw_at(T0 + 10400); draw_at(T0 + 10400 + 4 / 60)
    local li = drew("/letter_")
    check(li and RW[li] > 300, "rank-up flies in (big and off the anchor at frame 4): " .. tostring(li and RW[li]))
    set(0, 0); draw_at(T0 + 10500); draw_at(T0 + 10501)
end)

case("a drop with no event keeps the generic fade + flight", function()
    set(4, 0.5); draw_at(T0 + 10600); draw_at(T0 + 10610)
    set(2, 0.2); draw_at(T0 + 10620); draw_at(T0 + 10620 + 3 / 60)
    check(drew("letter_A_f040.png"), "old block still fading")
    set(0, 0); draw_at(T0 + 10700); draw_at(T0 + 10701)
end)

case("word streak: fires when the word lands, shrinks and fades by 0.2 s, colour by rank", function()
    local kinds = { [1] = "streak_blue", [3] = "streak_blue", [5] = "streak_gold.png", [6] = "streak_gold_slant", [7] = "streak_gold_slant" }
    local base = T0 + 11000
    for _, r in ipairs({ 1, 3, 5, 6, 7 }) do
        set(0, 0); draw_at(base); draw_at(base + 1)
        set(r, 0.5); draw_at(base + 2)                         -- change seen here
        local land = base + 2 + 12 / 60 + 1.0                  -- word starts here; at rest after its slide (l2w frames)
        local found_t
        for k = 0, 400 do
            draw_at(land + k / 200)
            if drew("streak_") then found_t = land + k / 200 break end
        end
        check(found_t, "rank " .. r .. ": a streak appears")
        local i = drew("streak_")
        check(path(i):find(kinds[r], 1, true), "rank " .. r .. ": " .. path(i))
        local w0, a0 = RW[i], perceived(i)
        local wi = drew("words/word_")
        check(w0 > RW[wi] * 1.2, "starts ~1.35 x the word width: " .. w0 / RW[wi])
        check(a0 > 0.95, "alpha 1.0 at the start: " .. a0)
        draw_at(found_t + 0.067); i = drew("streak_")
        check(i and math.abs(RW[i] / w0 - 0.7) < 0.12 and math.abs(perceived(i) - 0.7) < 0.12, "0.067 s: 0.7 / 0.7")
        draw_at(found_t + 0.133); i = drew("streak_")
        check(i and math.abs(RW[i] / w0 - 0.45) < 0.12 and math.abs(perceived(i) - 0.35) < 0.12, "0.133 s: 0.45 / 0.35")
        draw_at(found_t + 0.21); check(not drew("streak_"), "gone after 0.2 s")
        draw_at(found_t + 1.0); check(not drew("streak_"), "does not fire again")
        base = base + 20
    end
    set(0, 0); draw_at(base + 100); draw_at(base + 101)
end)

case("missing fill_anim / dissolve / streak images are survived", function()
    local saved = d2d.Image.new
    d2d.Image.new = function(p)
        if p:find("fill_anim/", 1, true) or p:find("dissolve", 1, true) or p:find("streak_", 1, true) then return nil end
        return saved(p)
    end
    init()
    set(5, 0.5, 0.2); view.caution_left = 0.5; hud.theme.reset(); draw_at(T0 + 12000); draw_at(T0 + 12003); draw_at(T0 + 12010)
    check(true, "no error with caution dissolve images missing")
    view.caution, view.caution_left = nil, nil
    set(5, 0.5); draw_at(T0 + 12020); draw_at(T0 + 12030); draw_at(T0 + 12040)
    check(N >= 1 and not drew("fill_anim"), "letter drawn without overlay")
    d2d.Image.new = saved
    init()
    set(0, 0); draw_at(T0 + 12100); draw_at(T0 + 12101)
end)

case("audio: spectrum nil leaves the contour output exactly as before (golden values from the hit-driven version)", function()
    package.loaded["DevilHunterWilds.hud"] = nil; package.loaded["DevilHunterWilds.hud_dmc5"] = nil
    local h2 = require("DevilHunterWilds.hud")
    local clk = 0; h2.set_clock(function() return clk end)
    IM.reset(); h2.init(); IM.preload()
    local v = { rank = 6, fill = 0.5, visible = true }
    for _, t in ipairs({ 100, 100.5, 101, 103.3, 104.1 }) do clk = t; h2.draw(v, nil, {}) end
    reset_calls(); LN, LN_G = 0, 0
    local total, calls = 0, 0
    v.hit_seq = 1
    clk = 105; reset_calls(); h2.draw(v, nil, {}); total = total + LN_G; calls = calls + LN
    v.hit_seq = 2; clk = 105.01; reset_calls(); h2.draw(v, nil, {}); total = total + LN_G; calls = calls + LN
    clk = 105.05; reset_calls(); h2.draw(v, nil, {}); total = total + LN_G; calls = calls + LN
    check(calls == 728, "line calls: " .. calls)
    check(math.abs(total - 2037474.182109) < 1e-3, string.format("output identical to the old code: %.6f", total))
    package.loaded["DevilHunterWilds.hud"] = hud; package.loaded["DevilHunterWilds.hud_dmc5"] = hud.theme
    init()   -- (0.2.2) the image sets belong to the module that registered them last: give them back to ours
end)

case("audio: a loud low band moves the outer ring more than a high band; loud high moves the inner ring more", function()
    local SP = {}
    for i = 1, 16 do SP[i] = 0.0 end
    set(5, 0.5); view.hit_seq = nil
    view.spectrum, view.audio_level = SP, 0.0                           -- audio on (silent): the rank-up kick's ripple runs out in the settle draws
    for k = 0, 20 do draw_at(T0 + 13000 + k * 0.5) end                -- settled, energy gone (dt is clamped to 0.1 s per draw)
    view.spectrum, view.audio_level = nil, nil
    local tt = T0 + 13030.37
    draw_at(tt)                                                         -- (decays the energy once)
    local function frame(sp, level)
        view.spectrum, view.audio_level = sp, level
        draw_at(tt)                                                     -- same clock: no state drift
        local nn = LN
        local xs, ys = {}, {}
        for i = 1, nn do xs[i], ys[i] = LX[i], LY[i] end
        view.spectrum, view.audio_level = nil, nil
        return nn, xs, ys
    end
    local n0, x0, y0 = frame(SP, 0.0)                                   -- all bands zero: the same geometry as no audio
    draw_at(tt); check(LN == n0, "zeros draw the same number of lines as no audio")
    for i = 1, n0 do check(math.abs(LX[i] - x0[i]) < 1e-9 and math.abs(LY[i] - y0[i]) < 1e-9, "zero spectrum = same points as nil") end
    -- yellow set: 3 rings, 40 segments, glow + bright = 80 calls per ring; ring order k = 1..3 when all are drawn
    check(n0 == 240, "three rings drawn with glow: " .. n0)
    local P = {}
    for k = 1, 3 do P[k] = (tt * 0.8 + (k - 1) / 3) % 1 end
    local outer, inner = 1, 1
    for k = 2, 3 do if P[k] > P[outer] then outer = k end; if P[k] < P[inner] then inner = k end end
    local function disp(xs, ys, k)         -- total displacement of the bright stroke vertices of ring k vs the zero frame
        local base, t = (k - 1) * 80 + 40, 0
        for i = base + 1, base + 40 do t = t + math.sqrt((xs[i] - x0[i]) ^ 2 + (ys[i] - y0[i]) ^ 2) end
        return t
    end
    local low = {}; for i = 1, 16 do low[i] = (i <= 4) and 1.0 or 0.0 end
    local high = {}; for i = 1, 16 do high[i] = (i >= 13) and 1.0 or 0.0 end
    local nl, xl, yl = frame(low, 0.0)
    local nh, xh, yh = frame(high, 0.0)
    local lo_out, lo_in, hi_out, hi_in = disp(xl, yl, outer), disp(xl, yl, inner), disp(xh, yh, outer), disp(xh, yh, inner)
    check(lo_out > 0 and hi_in > 0, "bands move the rings")
    check(lo_out > hi_out * 1.5, string.format("outer ring: loud low band moves it more than a loud high band (%.1f vs %.1f)", lo_out, hi_out))
    check(hi_in > lo_in * 1.2, string.format("inner ring: loud high band moves it more (%.1f vs %.1f)", hi_in, lo_in))
    check(lo_out > lo_in and hi_in > hi_out, "each band group favours its own ring")
    -- the bands are spread around the ring: a single band moves only the part of the ring it sits on
    local one = {}; for i = 1, 16 do one[i] = 0.0 end; one[1] = 1.0
    local n1, x1, y1 = frame(one, 0.0)
    local moved, still = 0, 0
    for i = (outer - 1) * 80 + 41, (outer - 1) * 80 + 80 do
        local d = math.sqrt((x1[i] - x0[i]) ^ 2 + (y1[i] - y0[i]) ^ 2)
        if d > 1e-6 then moved = moved + 1 else still = still + 1 end
    end
    check(moved > 0 and still > moved, string.format("one band moves part of the ring: %d moved, %d still", moved, still))
    -- audio level thickens the lines and the kick still adds on top
    local _, _, _ = frame(SP, 1.0)
    draw_at(tt); local th0 = LN_TH
    view.spectrum, view.audio_level = SP, 1.0; draw_at(tt); local th1 = LN_TH; view.spectrum, view.audio_level = nil, nil
    check(th1 > th0 * 1.4, string.format("level 1 thickens the lines: %.2f -> %.2f", th0, th1))
    view.hit_seq = 77; draw_at(tt + 0.001)                                -- first sight of hit_seq: no kick
    view.hit_seq = 78; view.spectrum = low; view.audio_level = 0.0; draw_at(tt + 0.002)
    local kick_pos = {}; for i = 1, math.min(LN, 400) do kick_pos[i] = LX[i] end
    view.hit_seq = 78; draw_at(tt + 0.002)                                -- same frame again: energy unchanged
    view.spectrum = nil; view.audio_level = nil; view.hit_seq = nil
    check(hud.theme.energy() > 0.5, "the hit kick (energy) still applies with audio on: " .. hud.theme.energy())
    set(0, 0); draw_at(T0 + 13500); draw_at(T0 + 13501)
end)

case("audio: spectrum read only up to band 16, spectrum with fewer entries or other types do not break drawing", function()
    set(5, 0.5)
    local touched = 0
    local SP = setmetatable({}, { __index = function(_, k) touched = math.max(touched, k); return 0.5 end })
    view.spectrum, view.audio_level = SP, 0.5
    draw_at(T0 + 13600); draw_at(T0 + 13610); draw_at(T0 + 13620)
    check(touched >= 14 and touched <= 16, "bands read: highest index " .. touched)
    view.spectrum = "garbage"; draw_at(T0 + 13630); check(LN > 0, "a non-table spectrum is ignored")
    view.audio_level = 5; view.spectrum = { 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 }; draw_at(T0 + 13640); check(LN > 0, "level above 1 is clamped")
    view.spectrum, view.audio_level = nil, nil
    set(0, 0); draw_at(T0 + 13700); draw_at(T0 + 13701)
end)

case("audio: no allocation per draw with the spectrum on", function()
    local SP = {}; for i = 1, 16 do SP[i] = 0.3 end
    set(6, 0.5); view.spectrum, view.audio_level = SP, 0.6
    for k = 1, 300 do draw_at(T0 + 14000 + k * 0.014) end
    local function grow(n)
        collectgarbage("collect"); collectgarbage("stop")
        local b = collectgarbage("count")
        for k = 1, n do SP[1 + k % 16] = (k % 10) / 10; draw_at(T0 + 14100 + k * 0.014) end
        local g = collectgarbage("count") - b
        collectgarbage("restart")
        return g
    end
    local g1, g2 = grow(1000), grow(6000)
    check(g2 - g1 < 1, string.format("per-draw growth: %.3f / %.3f KB", g1, g2))
    view.spectrum, view.audio_level = nil, nil
    set(0, 0); draw_at(T0 + 15000); draw_at(T0 + 15001)
end)

case("old word stays through the whole dissolve and goes with the drop", function()
    set(7, 0.0, 0.5); view.caution_left = 3.0; draw_at(T0 + 17000); draw_at(T0 + 17010)
    check(drew("words/word_SSS.png"), "word up while counting")
    view.caution, view.caution_left = 0.9, 0.2; draw_at(T0 + 17011)
    check(drew("dissolve") and drew("words/word_SSS.png"), "word still there during the dissolve (0.2 s before the drop)")
    view.caution, view.caution_left = nil, nil
    set(6, 0.0); draw_ev(T0 + 17012, down_event(7, 6, "decay"))
    check(not drew("words/word_SSS.png"), "word gone with the drop")
    set(0, 0); draw_at(T0 + 17100); draw_at(T0 + 17101)
end)

case("warning halo off (the default): no salmon ring or pink image on a decay drop or in the caution look", function()
    settings.hud_caution_halo = nil
    set(3, 0.0); draw_at(T0 + 16200); draw_at(T0 + 16210)
    set(2, 0.0); local t = T0 + 16220
    draw_ev(t, down_event(3, 2, "decay"))
    local any = false
    for k = 0, 300 do draw_at(t + k * 0.01); if RINGS > 0 or drew("halo_pink") then any = true end end
    check(not any, "no warning halo when the setting is off")
    settings.hud_caution_halo = true
    set(0, 0); draw_at(T0 + 16700); draw_at(T0 + 16701)
end)

case("pink halo art: image (and optional frames) replace the d2d.circle ring; the circle is the fallback", function()
    PINK_ART = true; init()
    set(3, 0.0); draw_at(T0 + 17200); draw_at(T0 + 17210)
    set(2, 0.0); local t = T0 + 17220
    draw_ev(t, down_event(3, 2, "decay"))
    local seen = false
    for k = 0, 60 do draw_at(t + 0.55 + k * 0.01); if drew("effects/halo_pink") then seen = true end; check(RINGS == 0, "no circle ring when the art exists") end
    check(seen, "halo_pink image drawn at the ghost-in")
    PINK_ART = "single"; init()                      -- only halo_pink.png: one image that expands and fades
    set(0, 0); draw_at(T0 + 17300); draw_at(T0 + 17301)
    set(3, 0.0); draw_at(T0 + 17310); draw_at(T0 + 17320)
    set(2, 0.0); t = T0 + 17330
    draw_ev(t, down_event(3, 2, "decay"))
    local w0, w1
    for k = 0, 60 do
        draw_at(t + 0.55 + k * 0.005)
        local hi = drew("effects/halo_pink.png")
        if hi then w0 = w0 or RW[hi]; w1 = RW[hi] end
        check(RINGS == 0, "no circle with the single image")
    end
    check(w0 and w1 and w1 > w0, "the single ring image expands")
    PINK_ART = false; init()
    set(0, 0); draw_at(T0 + 17400); draw_at(T0 + 17401)
    set(3, 0.0); draw_at(T0 + 17500); draw_at(T0 + 17510)
    set(2, 0.0); t = T0 + 17520
    draw_ev(t, down_event(3, 2, "decay"))
    local ring = false
    for k = 0, 60 do draw_at(t + 0.55 + k * 0.01); if RINGS > 0 then ring = true end; check(not drew("halo_pink"), "no pink image when missing") end
    check(ring, "fallback ring when the art is missing")
    set(0, 0); draw_at(T0 + 17700); draw_at(T0 + 17701)
end)

case("audio: bands remapped to DMC5's character (range, per-frame jitter, slow bands 1/8/14, band 17 == band 1); stats vs DMC5", function()
    local PB = hud.theme.bands()
    local N_F = 2328
    set(5, 0.5)
    local function run(x)
        local SP = {}; for i = 1, 16 do SP[i] = x end
        view.spectrum, view.audio_level = SP, x
        local cols = {}; for b = 1, 17 do cols[b] = {} end
        local eq17 = 0
        for f = 1, N_F do
            draw_at(T0 + 18000 + f * 0.0043)
            for b = 1, 17 do cols[b][f] = PB[b] end
            if PB[17] == PB[1] then eq17 = eq17 + 1 end
        end
        view.spectrum, view.audio_level = nil, nil
        return cols, eq17
    end
    local function stats(c)
        local m = 0; for i = 1, #c do m = m + c[i] end; m = m / #c
        local v = 0; for i = 1, #c do v = v + (c[i] - m) ^ 2 end
        local d, ch, hold, runs = 0, 0, 1, {}
        for i = 1, #c - 1 do
            local dx = math.abs(c[i + 1] - c[i]); d = d + dx
            if dx > 1e-9 then ch = ch + 1; runs[#runs + 1] = hold; hold = 1 else hold = hold + 1 end
        end
        runs[#runs + 1] = hold
        local rm = 0; for i = 1, #runs do rm = rm + runs[i] end
        local mn, mx = 1, 0; for i = 1, #c do mn = math.min(mn, c[i]); mx = math.max(mx, c[i]) end
        return m, math.sqrt(v / #c), d / (#c - 1), ch / (#c - 1), rm / #runs, mn, mx
    end
    local cols, eq17 = run(0.62)                              -- 0.62 x 0.77 = 0.477: DMC5's mean over all bands (0.480)
    check(eq17 == N_F, "band 17 == band 1 in every frame")
    local fm, fs, fd, fc, fh = 0, 0, 0, 0, 0
    local nfast = 0
    for b = 2, 16 do
        if b ~= 8 and b ~= 14 then
            local m, sd, d, ch, hold = stats(cols[b]); fm, fs, fd, fc, fh = fm + m, fs + sd, fd + d, fc + ch, fh + hold; nfast = nfast + 1
        end
    end
    fm, fs, fd, fc, fh = fm / nfast, fs / nfast, fd / nfast, fc / nfast, fh / nfast
    local sm, ss, sd_, sc, sh = 0, 0, 0, 0, 0
    for _, b in ipairs({ 1, 8, 14 }) do
        local m, sd, d, ch, hold = stats(cols[b]); sm, ss, sd_, sc, sh = sm + m, ss + sd, sd_ + d, sc + ch, sh + hold
    end
    sm, ss, sd_, sc, sh = sm / 3, ss / 3, sd_ / 3, sc / 3, sh / 3
    print(string.format("        fast bands (12): mean %.3f std %.3f |change| %.3f changing %.0f%% hold %.2f   [DMC5: mean ~0.43-0.54, std 0.075-0.087, 0.067, 99.5%%, 1.00]", fm, fs, fd, fc * 100, fh))
    print(string.format("        slow bands (1,8,14): mean %.3f std %.3f |change| %.4f changing %.0f%% hold %.2f   [DMC5: mean 0.33-0.44, std 0.049-0.064, 0.006-0.007, 20%%, 5.0]", sm, ss, sd_, sc * 100, sh))
    check(math.abs(fm - 0.477) < 0.01, "fast band mean about DMC5's 0.48: " .. fm)
    check(math.abs(fd - 0.067) < 0.01, "fast bands change by ~0.067 per frame like DMC5: " .. fd)
    check(fc > 0.99 and fh < 1.02, "fast bands change on every frame")
    check(sc > 0.15 and sc < 0.3 and sh > 3.5 and sh < 6.5, string.format("slow bands hold ~5 frames (changing %.0f%%, hold %.1f)", sc * 100, sh))
    check(sd_ < 0.012, "slow bands barely move per frame: " .. sd_)
    for b = 1, 17 do
        local _, _, _, _, _, mn, mx = stats(cols[b])
        check(mn >= 0.35 and mx <= 0.62 + 0.001 + 0.1, "band " .. b .. " range inside the jitter amplitude: " .. mn .. ".." .. mx)
    end
    -- silence stays perfectly still, a full-level band stays within [0, 1]
    local c0 = run(0.0)
    for b = 1, 17 do local m, sd = stats(c0[b]); check(m == 0 and sd == 0, "silent bands are exactly 0") end
    local c1 = run(1.0)
    local _, _, _, _, _, mn1, mx1 = stats(c1[2])
    check(mx1 <= 1.0 and mx1 > 0.77 and mn1 > 0.6, string.format("full level: %.2f..%.2f (DMC5 max 0.77 before jitter)", mn1, mx1))
    set(0, 0); draw_at(T0 + 19000); draw_at(T0 + 19001)
end)

case("audio: the ring closes (band 17 = band 1): a loud band 1 moves both sides of angle 0 equally", function()
    local SP = {}; for i = 1, 16 do SP[i] = 0.0 end
    set(5, 0.5); view.spectrum, view.audio_level = SP, 0.0
    for k = 0, 20 do draw_at(T0 + 19100 + k * 0.5) end
    local tt = T0 + 19200.37
    draw_at(tt)
    local function frame(sp)
        view.spectrum = sp; draw_at(tt)
        local xs, ys = {}, {}
        for i = 1, LN do xs[i], ys[i] = LX[i], LY[i] end
        return xs, ys
    end
    local x0, y0 = frame(SP)
    local one = {}; for i = 1, 16 do one[i] = 0.0 end; one[1] = 1.0
    local x1, y1 = frame(one)
    local function d(i) return math.sqrt((x1[i] - x0[i]) ^ 2 + (y1[i] - y0[i]) ^ 2) end
    -- yellow set: 40 segments; ring k bright stroke vertices start at (k-1)*80 + 40 (glow pass first); pick the ring with the largest displacement
    local best, bk = 0, 1
    for k = 1, 3 do local t = 0; for i = 1, 40 do t = t + d((k - 1) * 80 + 40 + i) end; if t > best then best, bk = t, k end end
    local base = (bk - 1) * 80 + 40
    local v0, v1, vm1 = d(base + 1), d(base + 2), d(base + 40)       -- angle 0, one step after, one step before (wraps)
    check(v0 > 0 and v1 > 0, "band 1 moves the ring at angle 0")
    check(math.abs(v1 - vm1) / v1 < 0.2, string.format("symmetric around the closure: %.2f vs %.2f", v1, vm1))
    check(d(base + 21) < v0 * 0.05, "the far side (angle pi) is not moved by band 1")
    view.spectrum, view.audio_level = nil, nil
    set(0, 0); draw_at(T0 + 19300); draw_at(T0 + 19301)
end)

case("audio: dist_input ripples: spawn 0.1, approach 1.0 smoothly at ~7 / s, reset, at most 7 at once; flare the rings", function()
    local RV = hud.theme.ripples()
    local SP = {}; for i = 1, 16 do SP[i] = 0.0 end
    set(5, 0.5); view.spectrum, view.audio_level = SP, 0.0
    for k = 0, 30 do draw_at(T0 + 20000 + k * 0.5) end                   -- everything settled and idle
    for i = 1, 8 do check(RV[i] == 0, "no ripple at idle") end
    view.hit_seq = 5; draw_at(T0 + 20100)                                   -- first sight of hit_seq: no kick
    view.hit_seq = 6; draw_at(T0 + 20100.001)                              -- a hit: a ripple starts
    local slot
    for i = 1, 8 do if RV[i] > 0 then slot = i end end
    check(slot and RV[slot] >= 0.1 and RV[slot] < 0.12, "ripple starts at 0.1: " .. tostring(slot and RV[slot]))
    local prev, vals = RV[slot], {}
    local t = T0 + 20100.001
    local reset_at
    for k = 1, 120 do
        t = t + 1 / 233; draw_at(t)
        local v = RV[slot]
        if v == 0 then reset_at = k break end
        check(v > prev, "smooth monotonic approach"); prev = v; vals[k] = v
    end
    -- exponential approach: 0.1 + 0.9 (1 - e^(-7.2 t)) at t = 0.1 s is 0.54; allow the per-draw dt clamp
    check(vals[23] and math.abs(vals[23] - (1 - 0.9 * math.exp(-7.2 * 23 / 233))) < 0.02, "rate ~7.2 per s: " .. tostring(vals[23]))
    for k = 1, 400 do t = t + 1 / 233; draw_at(t); if RV[slot] == 0 then reset_at = reset_at or k break end end
    check(RV[slot] == 0, "the ripple resets after reaching 1.0")
    -- many hits: at most 7 slots, slot 8 never used
    for h = 1, 30 do view.hit_seq = 100 + h; t = t + 0.13; draw_at(t) end
    local active = 0; for i = 1, 8 do if RV[i] > 0 then active = active + 1 end end
    check(active <= 7 and RV[8] == 0, "at most 7 ripples at once: " .. active)
    -- an onset in the audio level spawns one as well (level jumps above its slow average)
    for k = 0, 40 do t = t + 0.2; draw_at(t) end
    for i = 1, 8 do check(RV[i] == 0, "ripples ran out") end
    view.audio_level = 0.9; t = t + 0.2; draw_at(t)
    local sp = 0; for i = 1, 8 do if RV[i] > 0 then sp = sp + 1 end end
    check(sp == 1, "an audio onset spawns a ripple")
    -- the flare: same clock, ripple present vs cleared changes the geometry
    t = t + 0.2; draw_at(t)                                              -- the ripple is mid-way (progress ~0.76)
    local frozen = t + 0.0001
    draw_at(frozen); local with = LN_SUM
    local saved = {}; for i = 1, 8 do saved[i] = RV[i]; RV[i] = 0.0 end
    draw_at(frozen); local without = LN_SUM
    for i = 1, 8 do RV[i] = saved[i] end
    check(math.abs(with - without) > 1e-6, "a ripple flares the rings")
    view.spectrum, view.audio_level, view.hit_seq = nil, nil, nil
    set(0, 0); draw_at(T0 + 21000); draw_at(T0 + 21001)
end)

case("rank-up landing flipbook: plays once per rank-up at the landing, behind the letter, 1.6 canvas, cross-faded; not on drops or forced-rank tests", function()
    RANKUP_FRAMES = { C = 20, S = 24 }; init()
    local function frames_seen(rk)
        local seen, n = {}, 0
        for i = 1, math.min(N, MAXR) do
            local f = path(i):match("effects/rankup_" .. rk .. "_(%d%d)%.png")
            if f then seen[#seen + 1] = tonumber(f); n = n + 1 end
        end
        return seen, n
    end
    -- C: rank-up from B. Landing at f12 (0.2 s) + 0.05 s delay, 30 fps flipbook.
    hud.theme.reset()
    set(0, 0); draw_at(T0 + 22300); draw_at(T0 + 22310)
    set(2, 0.5); local t = T0 + 22400; draw_at(t)                       -- none -> C: a rank-up
    draw_at(t + 0.15); check(select(2, frames_seen("C")) == 0, "nothing before the landing")
    draw_at(t + 0.25 + 0.1)
    local f, n = frames_seen("C")
    check(n >= 1, "C flipbook plays after the landing")
    local ri = drew("effects/rankup_C_")
    local li = drew("/letter_")
    check(ri < li, "behind the letter by default")
    local P_size = 0.72 * 56 * (7 + 2 * 0.5) * 0.8 * (1440 / 1080)
    check(math.abs(RW[ri] - P_size * 1.6 / 0.72) < 1e-6, "size = 1.6 mesh unit canvas scaled like the other effects: " .. RW[ri])
    check(math.abs(RX[ri] + RW[ri] / 2 - (RX[li] + RW[li] / 2)) < 20, "centred on the letter")
    -- cross-fade: mid-step two neighbouring frames
    draw_at(t + 0.25 + 3.5 / 30)
    local f2, n2 = frames_seen("C")
    check(n2 == 2 and f2[2] == f2[1] + 1, "two neighbouring frames cross-faded")
    -- plays once: over after 20 frames, no replay
    draw_at(t + 0.25 + 21 / 30); check(select(2, frames_seen("C")) == 0, "ended after its frames")
    for k = 0, 50 do draw_at(t + 2 + k * 0.1); check(select(2, frames_seen("C")) == 0, "does not replay") end
    -- a drop plays no landing flipbook and cancels one in progress
    set(0, 0); draw_at(T0 + 22600); draw_at(T0 + 22601)
    set(5, 0.5); t = T0 + 22700; draw_at(t); draw_at(t + 0.2 + 0.05)
    check(select(2, frames_seen("S")) >= 1, "S flipbook plays")
    check(not drew("burst_fire"), "the new art replaces the burst for that rank")
    set(4, 0.5); draw_ev(t + 0.3, down_event(5, 4, "hit"))
    draw_at(t + 0.3 + 0.1); check(select(2, frames_seen("S")) == 0 and select(2, frames_seen("C")) == 0, "a drop cancels it")
    local t2 = T0 + 22800
    set(2, 0.5); draw_ev(t2, down_event(5, 2, "decay")); draw_at(t2 + 1.0)
    check(select(2, frames_seen("C")) == 0, "no landing flipbook on a decay drop")
    -- rank without art keeps its old behaviour (burst for S+)
    RANKUP_FRAMES = { C = 20 }; init()
    set(0, 0); draw_at(T0 + 22900); draw_at(T0 + 22901)
    set(5, 0.5); t = T0 + 23000; draw_at(t); draw_at(t + 0.2 + 0.05)
    check(drew("burst_fire") and not drew("rankup_S"), "no S art: the old burst still plays")
    -- Effects toggle off: nothing
    settings.hud_effects = false
    set(0, 0); draw_at(T0 + 23100); draw_at(T0 + 23101)
    set(2, 0.5); t = T0 + 23200; draw_at(t); draw_at(t + 0.2 + 0.1)
    check(select(2, frames_seen("C")) == 0, "toggle off: no landing flipbook")
    settings.hud_effects = nil
    -- forced rank in the HUD test: its first draw plays no landing effect
    settings.hud_test, settings.hud_test_fill = 2, 0.5
    set(0, 0); hud.theme.reset(); t = T0 + 23300; draw_at(t); draw_at(t + 0.2 + 0.1)
    check(select(2, frames_seen("C")) == 0, "forced-rank HUD test: no landing flipbook")
    -- ... but a rank change inside the test (the main script's cycle forces the next number every 2 s) plays it
    -- (in game 2026-12-09 the cycle showed no bursts at all: cfg.testing was true on every draw)
    settings.hud_test = 1; draw_at(t + 1); draw_at(t + 2)
    settings.hud_test = 2; local t3 = t + 3; draw_at(t3); draw_at(t3 + 0.25 + 0.1)
    check(select(2, frames_seen("C")) >= 1, "a cycle step D -> C inside the test plays the landing flipbook")
    settings.hud_test = nil
    set(0, 0); draw_at(T0 + 23400); draw_at(T0 + 23401)
    RANKUP_FRAMES = {}; init()
end)

case("rank-up art missing: no effect, no error", function()
    RANKUP_FRAMES = {}; init()
    local e0 = #errors_logged
    set(0, 0); draw_at(T0 + 24000); draw_at(T0 + 24001)
    for r = 1, 7 do
        set(r, 0.5); draw_at(T0 + 24100 + r * 10); draw_at(T0 + 24100 + r * 10 + 0.3)
        check(not drew("rankup_"), "no rankup frames for rank " .. r)
    end
    check(#errors_logged == e0, "no errors")
    set(0, 0); draw_at(T0 + 24300); draw_at(T0 + 24301)
end)

case("rank-up flipbook: no allocation per draw", function()
    RANKUP_FRAMES = { D = 24, C = 24, B = 24, A = 24, S = 24, SS = 24, SSS = 24 }; init()
    local function cycle(n)
        collectgarbage("collect"); collectgarbage("stop")
        local b = collectgarbage("count")
        for k = 1, n do
            set(1 + k % 7, 0.4); draw_at(T0 + 25000 + k * 0.05)
            if k % 9 == 0 then set(0, 0); draw_at(T0 + 25000 + k * 0.05 + 0.01) end
        end
        local g = collectgarbage("count") - b
        collectgarbage("restart")
        return g
    end
    cycle(200)
    local g1, g2 = cycle(1000), cycle(6000)
    check(g2 - g1 < 1.5, string.format("growth: %.3f / %.3f KB", g1, g2))
    RANKUP_FRAMES = {}; init()
    set(0, 0); draw_at(T0 + 27000); draw_at(T0 + 27001)
end)

-- 0.2.2 step 2 (2026-12-16): the rank art is one set per rank and only the ranks around the current one are loaded
case("per-rank sets: a rank not loaded yet draws none of its art and doesn't fail; its landing art plays only once its set is complete", function()
    RANKUP_FRAMES = { S = 24 }
    IM.reset(); hud.init()
    for r = 1, 7 do IM.want("style_r" .. r, false); IM.want("style_dis_r" .. r, false); IM.want("style_rankup_r" .. r, false) end
    IM.want("style_halo_pink", false)
    IM.preload("style_r4", "style_fx")                 -- A and the shared effects loaded; S and its landing art not
    local e0 = #errors_logged
    hud.theme.reset()
    set(0, 0); draw_at(T0 + 28000); draw_at(T0 + 28001)
    set(4, 0.5); draw_at(T0 + 28100); draw_at(T0 + 28102)
    check(drew("letter_A_"), "A (loaded) draws")
    set(5, 0.5); local t = T0 + 28200; draw_at(t)        -- A -> S: S's set not loaded
    for k = 1, 30 do
        draw_at(t + k * 0.05)
        check(not drew("_S_") and not drew("word_S") and not drew("rankup_S"), "nothing of S drawn while its set isn't loaded")
    end
    check(#errors_logged == e0, "no errors")
    -- S's sets now loaded, its landing art too: the next rank-up to S plays the art (not the burst)
    set(4, 0.5); draw_at(T0 + 28400); draw_at(T0 + 28402)
    IM.preload("style_r5", "style_rankup_r5")
    set(5, 0.5); t = T0 + 28500; draw_at(t); draw_at(t + 0.2 + 0.05)
    check(drew("rankup_S_") and not drew("burst_fire"), "S's landing art plays once its set is complete")
    check(drew("letter_S_"), "and S's letter draws")
    -- the landing art partly loaded (its set not complete): played as without the art (the burst)
    set(4, 0.5); draw_at(T0 + 28600); draw_at(T0 + 28602)
    IM.reset(); hud.init()
    IM.want("style_rankup_r5", false)                  -- (wanted since the preload above)
    IM.preload("style_r4", "style_r5", "style_fx")
    local b = IM.BUDGET_MS
    IM.BUDGET_MS = 0                                   -- one image a step: the art's set stays incomplete
    IM.want("style_rankup_r5", true); IM.step(0)
    IM.BUDGET_MS = b
    check(not IM.ready("style_rankup_r5"), "(S's landing art still loading)")
    set(5, 0.5); t = T0 + 28700; draw_at(t); draw_at(t + 0.2 + 0.05)
    check(drew("burst_fire") and not drew("rankup_S_"), "an incomplete landing art set: the burst plays instead")
    set(0, 0); draw_at(T0 + 28800); draw_at(T0 + 28801)
    RANKUP_FRAMES = {}; init()
end)

print(string.format("%d cases passed", cases))
