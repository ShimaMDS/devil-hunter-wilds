-- Devil Hunter - Wilds: the Devil Trigger HUD (docs\spec-b5-1-level1.md section 3): DMC5's DT gauge (ten cells) as DMC5
-- draws it. d2d drawing of the view the glue fills each frame. M.init() registers the images with images.lua (loaded while
-- wanted, 0.2.2; a missing or not yet loaded image is skipped, never an error); M.draw(view, cfg) only draws (no tables, closures or strings per draw).
-- Pieces: art\dmc5-bars\dt (round 4, 2026-12-15: DMC5's own DT shaders and HUD effect, calibrated on lossless 60 fps
-- captures of DMC5, art\dmc5-bars\reference\dt\live2), staged to images\DevilHunterWilds\bars\dt\. What each state draws
-- (layout_dt.json states_summary; docs\dmc5-dt-hud-live.md):
--   DT off   per cell k: dt_frame, then a part-filled cell = dt_fill_sNN (NN = round(32 x fraction), 1..31: the whole cell
--            in blue, brighter as it fills); a complete cell = the violet loop dt_fill_s32_FF (95 frames at 20 fps, the
--            noise drifting). With 3+ complete cells: the outline dt_possible_NN (base) + its glint delta dt_possible_NN_FFF
--            (113 frames over 1.88 s, offsets in dt_possible_deltas.lua).
--   ready    when the gauge rises through 3 bars (view.t_ready): the 3-cell outline shrinks onto the cells from 1.8x (7 frames
--            at 60 fps), and DMC5's efd_03_Hud_008_00 flash + violet smoke (dt_ready_00..43, 60 fps) plays under the cells.
--   DT on    a cell is drawn complete while the gauge is above its start (the cell being drained keeps the full violet look
--            and goes dark when it empties: DMC5 has no part-filled cell in DT, measured 2026-12-15 on live2\on_g03875.mkv);
--            dt_lightning_BB_FF over the lit cells (32 frames at 60 fps; its end follows the gauge continuously), growing in
--            over 3 frames at activation; dt_break_00..31 (DMC5's TRANSFORMATION_IN specks) once at activation. No outline.
--
-- view = { visible, now, gauge, on, t_on, t_off, t_ready }: times are the glue's clock (seconds), an event that never
-- happened is -1000. cfg = the settings (dt_hud_x / y / scale).
local G = require("DevilHunterWilds.glassbar")
local DELTAS = require("DevilHunterWilds.dt_possible_deltas")
local IM = require("DevilHunterWilds.images")

local M = {}
local floor, sqrt = math.floor, math.sqrt

local DIR = "DevilHunterWilds/bars/dt/"       -- under reframework\images\

-- Layout in DMC5 GUI units (one unit = cfg.dt_hud_scale * screen height / 1080 pixels), from art\dmc5-bars\layout_dt.json
-- (measured on a DMC5 recording: the HUD is a perspective layer, so the flat GUI numbers are off by up to 30 u). Every cell
-- image shares one canvas, drawn centred on the cell's centre: cells 0-2 are DMC5's big cells, 3-9 the small ones.
local CX_U = { 18.9, 55.8, 90.8, 126.4, 153.5, 180.1, 206.7, 233.8, 259.9, 286.5 }
local BIG_CY_U, SMALL_CY_U = 122.4, 116.0
local BIG_W_U, BIG_H_U = 90.956, 68.217
local SMALL_W_U, SMALL_H_U = 69.966, 52.474
-- dt_local_to_layout: layout = a + b * DT-local unit
local LX_A, LY_A, L_B = 144.5909, 116.0, 1.351515
local FILL_FRAMES, FILL_FPS = 95, 20          -- the complete cell's loop (4.76 s)
local CELL_PHASE = FILL_FRAMES / 10            -- loop frames between neighbouring cells: the ten phases cover the loop once
-- the outline (round 5: thin stroke + glint arcs, no bloom): base images at 1.4 px per DT-local unit, left / top at
-- DT-local (-127, -19.64), 70 px tall, width per N
local POS_UPX = L_B / 1.4                     -- layout units per outline pixel
local POS_X_U, POS_Y_U = LX_A + L_B * -127.0, LY_A + L_B * -19.642857
local POS_W_PX = { [3] = 168, [4] = 195, [5] = 222, [6] = 249, [7] = 277, [8] = 308, [9] = 335, [10] = 361 }
local POS_H_PX = 70
-- the dark back plate behind the cells (DMC5's gaps are dark in every state; measured on live2, not in the GUI data):
-- 529 x 109 px at 0.66667 u per px, left / top in layout units, drawn once under everything
local BK_X_U, BK_Y_U, BK_W_U, BK_H_U = -28.578, 86.292, 529 * 0.66667, 109 * 0.66667
local POS_FRAMES, POS_FPS = 113, 113 / 1.88   -- the glint period is 1880 ms; round 8: 113 frames (60 fps) of the shader sweep (round 5 look)
-- ready (3 bars): the outline's scale-in, one step per 60 fps frame from t_ready, the previous step drawn again at half
-- alpha as DMC5's trail; then the burst from frame 9, 264 x 176 px at 1.25 u per px, left / top in layout units
local RD_SCALE = { 1.8, 1.65, 1.5, 1.3, 1.26, 1.1, 1.0 }
local RD_ALPHA = { 0.45, 0.6, 0.7, 0.8, 0.85, 0.9, 1.0 }
local RD_BURST_AT, RD_FRAMES = 9, 44
local RD_X_U, RD_Y_U, RD_W_U, RD_H_U = -91.1, 12.4, 264 * 1.25, 176 * 1.25
-- lightning strip: left / top in layout units, 0.90101 u per px, 133 px tall; width per lit bar count
local LT_X_U, LT_Y_U, LT_UPX, LT_H_PX = -6.779, 60.363, 0.90101, 133
local LT_W_PX = { [0] = 28, 63, 98, 132, 167, 201, 236, 270, 304, 339, 355 }   -- [0]: the 1-bar strip's length minus a bar's step
-- DMC5's strip end follows the gauge continuously (measured: end = 31.07 u x bars - 26). We draw the pre-cut strip of the
-- next whole bar count (b = ceil(bars), so its tapered tip is kept) squeezed to the length between b - 1 and b.
local LT_FRAMES, LT_FPS = 32, 60              -- a new pattern every frame, as DMC5 (0.533 s loop, its seam crossfaded)
local LT_GROW = { 0.45, 0.85 }                -- activation: the strip's length in its first two 60 fps frames
-- activation specks: centred at (60.797, 113.297) u, 243.27 x 189.21 u, 32 frames at 60 fps, alpha 0.35
local BR_CX_U, BR_CY_U, BR_W_U, BR_H_U = 60.797, 113.297, 243.27, 189.21
local BR_FRAMES, BR_FPS, BR_A = 32, 60, 0.35
-- Placement (the user, 2026-12-15: to the right of Wilds' sharpness gauge, not under the health bars as in DMC5):
-- cfg.dt_hud_x / dt_hud_y = the gauge's left edge and vertical middle in screen %. The left edge is cell 0's frame
-- (centre 18.9 u minus half the frame, 41.33 u x the big scale 1.7576); the middle is the big cells' middle.
local LEFT_U, MID_U = 18.9 - 41.33 * 1.7576 / 2, 122.4

local fill = {}                               -- [1..31] part-filled steps
local loop = {}                               -- [1..95] the complete cell
local pos_base = {}                           -- [3..10]
local pos_delta = {}                          -- [3..10][frame 1..113]
local ready = {}                              -- [1..44]
local lightning = {}                          -- [bars 1..10][frame 1..32]
local spark = {}                              -- [1..32]
local one = {}                                -- one.frame, one.back

M.draws = 0                                    -- image draws in the last M.draw (tests and the menu read it)

-- Registers the image sets with the image manager (images.lua, 0.2.2, 2026-12-16), so each can be wanted on its own:
-- "dt_gauge" (frame, back plate, part fills, the complete cell's loop), "dt_ready_break" (the 3-bar burst, the
-- activation specks), and per bar count (0.2.2 step 3, 2026-12-16: measured, all the DT effect art held ~1,230 images
-- once the gauge reached 2 bars, though only one bar count's art is drawn at a time) "dt_possible_nNN" (NN = 03..10: the
-- outline round NN cells, its base and its 113 glint frames) and "dt_lightning_nNN" (NN = 01..10: the strip's 32
-- frames). Which count is drawn: M.possible_n / M.lightning_n below. Loads nothing itself; a piece not loaded (yet) is
-- nil and skipped (G.image).
M.SET_POSSIBLE, M.SET_LIGHTNING = {}, {}       -- [n] = the set's name (the main script's image_wants uses them)
for n = 3, 10 do M.SET_POSSIBLE[n] = ("dt_possible_n%02d"):format(n) end
for b = 1, 10 do M.SET_LIGHTNING[b] = ("dt_lightning_n%02d"):format(b) end
local SETS = { "dt_gauge", "dt_ready_break" }
for n = 3, 10 do SETS[#SETS + 1] = M.SET_POSSIBLE[n] end
for b = 1, 10 do SETS[#SETS + 1] = M.SET_LIGHTNING[b] end
M.SETS = SETS
function M.init()
    local fmt = string.format
    IM.set_slots("dt_gauge", function(add)
        add(one, "frame", DIR .. "dt_frame.png")
        add(one, "back", DIR .. "dt_back.png")
        for s = 1, 31 do add(fill, s, DIR .. fmt("dt_fill_s%02d.png", s)) end
        for f = 1, FILL_FRAMES do add(loop, f, DIR .. fmt("dt_fill_s32_%02d.png", f - 1)) end
    end)
    for n = 3, 10 do                           -- (step 3) one set per outline: its base goes with its glints
        IM.set_slots(M.SET_POSSIBLE[n], function(add)
            add(pos_base, n, DIR .. fmt("dt_possible_%02d.png", n))
            pos_delta[n] = pos_delta[n] or {}
            for f = 1, POS_FRAMES do add(pos_delta[n], f, DIR .. fmt("dt_possible_%02d_%03d.png", n, f - 1)) end
        end)
    end
    IM.set_slots("dt_ready_break", function(add)
        for f = 1, RD_FRAMES do add(ready, f, DIR .. fmt("dt_ready_%02d.png", f - 1)) end
        for f = 1, BR_FRAMES do add(spark, f, DIR .. fmt("dt_break_%02d.png", f - 1)) end
    end)
    for b = 1, 10 do                           -- (step 3) one set per strip length
        IM.set_slots(M.SET_LIGHTNING[b], function(add)
            lightning[b] = lightning[b] or {}
            for f = 1, LT_FRAMES do add(lightning[b], f, DIR .. fmt("dt_lightning_%02d_%02d.png", b, f - 1)) end
        end)
    end
end

-- (step 3, 2026-12-16) Which bar count's art gauge_draw draws for a gauge (0..100), so the main script wants exactly
-- that set. The outline (DT off): floor(bars), up to 10; drawn only from 3 (the 3-bar ready intro draws outline 3).
-- The lightning (DT on): the strip of the next whole bar count, ceil(bars) up to 10; 0 = none (0.02 bars or less).
function M.possible_n(gauge)
    local n = floor(gauge / 10)
    return n > 10 and 10 or n
end
function M.lightning_n(gauge)
    local x = gauge / 10
    if x > 10 then x = 10 end
    if x <= 0.02 then return 0 end
    local b = floor(x)
    if b < x then b = b + 1 end
    return b
end

function M.counts()
    local l, m = 0, 0
    for i = 1, #SETS do
        local a, b = IM.counts(SETS[i])
        l, m = l + a, m + b
    end
    return l, m
end

local image = G.image

-- the outline round the first n cells: base + the glint delta of this time; scale s about its centre (the ready intro)
local function outline(n, t, ax, ay, u, s, a)
    local k = POS_UPX * u
    local w, h = POS_W_PX[n] * k, POS_H_PX * k
    local x, y = ax + POS_X_U * u, ay + POS_Y_U * u
    if s ~= 1.0 then
        x, y = x + w * (1 - s) * 0.5, y + h * (1 - s) * 0.5
        k, w, h = k * s, w * s, h * s
    end
    image(pos_base[n], x, y, w, h, a)
    -- the glint: a highlight that sweeps along the rim, 113 frames over 1.88 s (60 fps), nearest frame. Round 8
    -- (2026-12-15): no crossfade. Two alpha-over layers at (1 - lk) and lk cover only a - a^2 lk (1 - lk), so the rim
    -- dimmed between frames and flickered, and a sweeping highlight crossfaded shows two ghosts instead of moving.
    local fr = floor(t * POS_FPS + 0.5) % POS_FRAMES + 1
    local d = DELTAS[n][fr]
    image(pos_delta[n][fr], x + d[1] * k, y + d[2] * k, d[3] * k, d[4] * k, a)
end

-- Screen shapes (2026-12-16, before 0.2): dt_hud_x / y were a share of the whole screen, measured on a 2560 x 1440 16:9
-- screen only, so on 21:9 the gauge would drift right of the sharpness gauge. Now the position lives in Wilds' own GUI
-- space: M.anchor (set by the glue from GUI020003, the game's health panel, refreshed every second) = { vw, vh = the
-- GUI view's ScreenSize (1920 x 1080 on 16:9), dx, dy = how far the game moved its health panel from (70, 65), where
-- it sits on 16:9 }. The view is scaled by the screen height and centred (as the party bars do); dt_hud_x / y are read
-- as a share of the 16:9 base (1920 x 1080 GUI units, NOT of the view: a view widened for 21:9 keeps left-anchored
-- panels at the same GUI x, and the panel shift covers a game that moves them). On 16:9 this gives exactly the old
-- position. Without an anchor (no GUI read yet) the old formula is used.
M.anchor = nil
M.HP_BASE_X, M.HP_BASE_Y = 70.0, 65.0          -- GUI020003's RootWindow on 16:9 (bridge, 2026-12-16)

function M.place(cfg, sw, sh, a)
    if a and a.vw and a.vw > 0 and a.vh and a.vh > 0 then
        local s = math.min(sw / a.vw, sh / a.vh)   -- (0.2.4) the same mapping as the party bars; by height only before
        local ox = (sw - a.vw * s) * 0.5
        local oy = (sh - a.vh * s) * 0.5
        return ox + (cfg.dt_hud_x / 100 * 1920 + (a.dx or 0)) * s, oy + (cfg.dt_hud_y / 100 * 1080 + (a.dy or 0)) * s
    end
    return cfg.dt_hud_x / 100 * sw, cfg.dt_hud_y / 100 * sh
end

local function gauge_draw(view, cfg, sw, sh)
    local u = cfg.dt_hud_scale * sh / 1080
    local px, py = M.place(cfg, sw, sh, M.anchor)
    local ax = px - LEFT_U * u
    local ay = py - MID_U * u
    local t, on = view.now, view.on
    local bars = view.gauge / 10
    local rf = on and -1 or floor((t - view.t_ready) * 60)   -- frames since the gauge reached 3 bars (DT off only)

    image(one.back, ax + BK_X_U * u, ay + BK_Y_U * u, BK_W_U * u, BK_H_U * u, 1.0)

    -- ready burst next: DMC5 draws it under the cells
    local bf = rf - RD_BURST_AT + 1
    if bf >= 1 and bf <= RD_FRAMES then
        image(ready[bf], ax + RD_X_U * u, ay + RD_Y_U * u, RD_W_U * u, RD_H_U * u, 1.0)
    end

    -- complete cells: DMC5's shader drifts continuously, our loop is sampled at 20 fps, so crossfade to the next
    -- frame every display frame (2026-12-15: round 6's stronger contrast made the 20 fps steps visible, "choppier")
    -- Each cell runs the loop at its own phase, spread evenly (CELL_PHASE frames apart) (2026-12-15, compared with DMC5's
    -- off_full capture: DMC5's patches drift across the gauge, different in every cell, while ours showed the same frame in
    -- all ten cells, so the loop's brightness swing (top R 143-207) pulsed the whole gauge at once).
    local lt0 = t * FILL_FPS
    for k = 0, 9 do
        local lt = lt0 + k * CELL_PHASE
        local lf = floor(lt) % FILL_FRAMES + 1
        local lf2, lk = lf % FILL_FRAMES + 1, lt - floor(lt)
        local big = k < 3
        local w = (big and BIG_W_U or SMALL_W_U) * u
        local h = (big and BIG_H_U or SMALL_H_U) * u
        local x = ax + CX_U[k + 1] * u - w * 0.5
        local y = ay + (big and BIG_CY_U or SMALL_CY_U) * u - h * 0.5
        image(one.frame, x, y, w, h, 1.0)
        local f = bars - k
        if f > 0 then
            local s = (on or f >= 1) and 32 or floor(f * 32 + 0.5)   -- fill_steps: 0 = frame only; in DT, complete
            if s >= 32 then
                image(loop[lf], x, y, w, h, 1.0)
                image(loop[lf2], x, y, w, h, sqrt(lk))   -- G.image squares alpha: sqrt = a linear blend
            elseif s > 0 then image(fill[s], x, y, w, h, 1.0) end
        end
    end

    if on then
        local x = bars > 10 and 10 or bars
        if x > 0.02 then
            local b = floor(x)
            if b < x then b = b + 1 end                -- ceil
            local wpx = LT_W_PX[b - 1] + (x - (b - 1)) * (LT_W_PX[b] - LT_W_PX[b - 1])
            local af = floor((t - view.t_on) * 60)     -- frames since activation: the strip grows in
            if af >= 0 and af < 2 then wpx = wpx * LT_GROW[af + 1] end
            local fr = floor(t * LT_FPS) % LT_FRAMES + 1
            image(lightning[b][fr], ax + LT_X_U * u, ay + LT_Y_U * u, wpx * LT_UPX * u, LT_H_PX * LT_UPX * u, 1.0)
        end
        local fr = floor((t - view.t_on) * BR_FPS) + 1
        if fr >= 1 and fr <= BR_FRAMES then
            local w, h = BR_W_U * u, BR_H_U * u
            image(spark[fr], ax + BR_CX_U * u - w * 0.5, ay + BR_CY_U * u - h * 0.5, w, h, BR_A)
        end
    else
        local n = floor(bars)
        if n > 10 then n = 10 end
        if n >= 3 then
            if rf >= 0 and rf < #RD_SCALE then
                -- the ready intro: the 3-cell outline shrinking onto the cells, the previous step as a half-alpha trail
                if rf >= 1 then outline(3, t, ax, ay, u, RD_SCALE[rf], RD_ALPHA[rf] * 0.5) end
                outline(3, t, ax, ay, u, RD_SCALE[rf + 1], RD_ALPHA[rf + 1])
            else
                outline(n, t, ax, ay, u, 1.0, 1.0)
            end
        end
    end
end

function M.draw(view, cfg)
    G.draws = 0
    if view.visible then
        local sw, sh = d2d.surface_size()
        gauge_draw(view, cfg, sw, sh)
    end
    M.draws = G.draws
end

return M
