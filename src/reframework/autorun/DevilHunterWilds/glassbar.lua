-- Shared drawing of the DMC5 "glass" bar fills (the 1024 x 128 pieces): used by hud_bars.lua (stamina) and hud_boss.lua
-- (the monster bar). Moved out of hud_bars.lua unchanged (docs\spec-b3-boss.md section 2).
--
-- d2d draws whole images with no source rectangle and no additive blend, so a fill that ends mid-image is built from
-- pre-cut pieces: a coarse prefix (eighths) plus 64 narrow slices per colour. A "set" is { p = { [colour] = { [1..8] } },
-- q = { [colour] = { [1..7] } }, f = { [colour] = { [0..63] } } } of d2d images. Nothing here allocates per call.
local model = require("DevilHunterWilds.bars_model")
local IM = require("DevilHunterWilds.images")

local M = {}
local floor = math.floor

M.draws = 0                      -- image draws since the owner last reset it (hud_bars / hud_boss read it)
local alpha_ok = true

-- one fill step in the art's columns
M.STEP_COLS = (model.X1 - model.X0) * model.W / 64

-- d2d's opacity looks too strong at low values (docs\game-facts.md): square it; never pass more than 1.
-- (x, y, w, h) = where the image's ORIGINAL canvas goes; a cropped image (0.2.2 step 4: the DT gauge's art, never the
-- bar pieces) is drawn at its own part of it (IM.place), so it looks exactly as the full canvas did.
local place = IM.place
function M.image(im, x, y, w, h, a)
    if im == nil or a <= 0.003 then return end
    M.draws = M.draws + 1
    x, y, w, h = place(im, x, y, w, h)
    if a >= 0.997 then
        d2d.image(im, x, y, w, h)
    elseif alpha_ok then
        if not pcall(d2d.image, im, x, y, w, h, a * a) then
            alpha_ok = false
            d2d.image(im, x, y, w, h)
        end
    else
        d2d.image(im, x, y, w, h)
    end
end
local image = M.image

local function rnd(x) return floor(x + 0.5) end
M.rnd = rnd

-- one layer of a bar: the coarse prefix p (0..8), the whole slices s0..s1, then the next slice squeezed to the filled
-- fraction ff of its width (smooth movement). Every inner boundary sits on a whole pixel and the pieces meet exactly: any
-- overlap draws the translucent glow twice (faint gray lines) and any gap shows the dark body (black lines). So the prefix
-- is the hard-cut copy (_q<k>, cropped at its cut) with its right edge rounded, and each slice fills the whole pixels up to
-- the next one (the art's 1 px overlap column is squeezed in). Only the fill's moving end stays fractional.
function M.layer(set, colour, p, s0, s1, ff, a, bx, by, bw, bh)
    if a <= 0.003 then return end
    local W = model.W
    local k = bw / W
    if p >= 8 then
        image(set.p[colour][8], bx, by, bw, bh, a)
    elseif p > 0 then
        local q = set.q[colour][p]
        if q then
            -- both ends on whole pixels: d2d appears to drop a width's fraction (measured 2026-12-13: a fractional start
            -- with a whole-pixel end left the last column empty, a black line where the slices begin)
            local cut = model.slice_cols(p * 8)
            local xb = rnd(bx)
            image(q, xb, by, rnd(bx + cut * k) - xb, bh, a)
        else
            image(set.p[colour][p], bx, by, bw, bh, a)
        end
    end
    local fr = set.f[colour]
    for j = s0, s1 do
        local c0, n = model.slice_cols(j)
        local x0 = rnd(bx + c0 * k)
        local x1 = rnd(bx + (c0 + n - 1) * k)              -- the next slice's start
        if x1 > x0 then image(fr[j], x0, by, x1 - x0, bh, a) end
    end
    local j = s1 + 1
    if ff > 0 and j >= s0 and j <= 63 then
        local c0 = model.slice_cols(j)
        local x0 = rnd(bx + c0 * k)
        local xe = bx + (c0 + ff * M.STEP_COLS) * k              -- the fill's end stays exact (smooth movement)
        if xe > x0 then image(fr[j], x0, by, xe - x0, bh, a) end
    end
end

-- Registers the images of one colour of a set (0.2.2, 2026-12-16: was load_colour, which loaded them at once): makes the
-- colour's tables and calls add(tbl, key, path) per image (images.lua's set_slots: the handle arrives when its set loads,
-- a piece not loaded yet is nil and M.image skips it); names are <dir><colour>_p<k>.png (1..8), _q<k> (1..7), _f<jj> (00..63).
function M.add_colour(set, c, dir, name, add)
    set.p[c], set.q[c], set.f[c] = {}, {}, {}
    for p = 1, 8 do add(set.p[c], p, string.format("%s%s_p%d.png", dir, name, p)) end
    for p = 1, 7 do add(set.q[c], p, string.format("%s%s_q%d.png", dir, name, p)) end
    for j = 0, 63 do add(set.f[c], j, string.format("%s%s_f%02d.png", dir, name, j)) end
end

function M.new_set() return { p = {}, q = {}, f = {} } end

return M
