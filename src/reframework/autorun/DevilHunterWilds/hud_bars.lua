-- DMC5-style health and stamina bars: d2d drawing of the view made by bars_model.lua (docs\spec-b3-bars.md section 5).
-- M.init() registers the images with images.lua (loaded while wanted, 0.2.2); M.draw(view, cfg) only draws (no tables, closures or strings per
-- draw). d2d draws whole images with no source rectangle, so fills are pre-cut: cell fills in 32 steps per colour, stamina as
-- 8 coarse prefixes (full-width images) plus 64 narrow slices per colour (art\dmc5-bars\steps, staged to images\...\bars\).
local model = require("DevilHunterWilds.bars_model")
local G = require("DevilHunterWilds.glassbar")
local IM = require("DevilHunterWilds.images")

local M = {}
local floor, ceil = math.floor, math.ceil

local DIR = "DevilHunterWilds/bars/"     -- under reframework\images\

-- Layout in DMC5 GUI units (layout.json). One unit = cfg.bars_scale * screen height / 1080 pixels.
local PITCH_U = 72                        -- cell pitch = the cell PNG's width
local CELL_H_U = 56 * 0.28125             -- 256 x 56 px at 0.28125 u / px
local ROW2_Y_U = 30
local CAP_X0, CAP_X1 = 1 / 256, 1.0       -- the capsule's opaque columns in the cell PNG (cell_fill_health.png alpha)
local GLOW_W_U = 24 * 0.28125             -- cell_edge_glow.png is 24 x 56
local BAR_W_U, BAR_H_U = 600, 75          -- boss bar piece: 600 u wide for max 100, 75 u tall
local STAMINA_H = 0.6                     -- height scale (the PNG's 75 u include glow margins): tuned in game
local STAMINA_Y_U = 62                    -- stamina centre line below row 1's capsule centre: tuned in game
local ST_REF = 150                       -- stamina total whose fill spans exactly the health row (Wilds' max stamina);
                                          -- less is shorter, more (tough on top) is squeezed to the same length
local EDGE_W_U = 48 / 2048 * 600          -- boss_fill_edge.png: 48 px of the 2048 px piece = 14 u
-- Vergil's glass (v2, 2026-12-15: DMC5's Glass_Default_v2 shader rebuilt from its disassembly, docs\dmc5-glass-shader.md):
-- the piece (v3: the whole shard, past DMC5's screen edge, so moving the bars never shows a cut) covers DMC5 screen px
-- x -62..884, y -84..365 at 2560 x 1440, where health row 1 starts at x 302, y 89.6 px and one GUI unit is 1.01 px
-- (727 px for the 720 u row). Its alpha already holds how much of the scene shows through.
local GLASS_X_U, GLASS_Y_U, GLASS_W_U = (-62 - 302) / 1.01, (-84 - 89.6) / 1.01, 946 / 1.01
local GLASS_ASPECT = 449 / 946

local CELL_COLOURS = { "health", "red", "lost", "heat", "heal" }    -- cell_img index 1..5
local C_HEALTH, C_RED, C_LOST, C_HEAT, C_HEAL = 1, 2, 3, 4, 5
local ST_COLOURS = { "fill", "exhaust", "cold", "tough" }           -- stamina_p / stamina_f index 1..4
local S_FILL, S_EXHAUST, S_COLD, S_TOUGH = 1, 2, 3, 4

local cell_img = {}      -- cell_img[colour][1..32]
local st_p = {}          -- st_p[colour][1..8]
local st_f = {}          -- st_f[colour][0..63]
local st_q = {}          -- st_q[colour][1..7]: prefix k cropped hard at its cut (no soft end)
local one = {}           -- the single pieces: empty, edge, flash_dmg, flash_heal, glass, body, st_edge

M.draws = 0                      -- image draws in the last M.draw (tests and the menu read it)

-- Registers the image sets with the image manager (images.lua, 0.2.2, 2026-12-16): "bars" (health cells, stamina; the
-- party bars use the cells) and "bars_glass" (Vergil's glass). Loads nothing itself: the main script wants the sets while
-- the bars would show, and every draw skips a piece that is not loaded (G.image). The single pieces use the names that
-- exist (the "first candidate that exists" fallbacks of the old loader are gone: their names are fixed now).
function M.init()
    local fmt = string.format
    IM.set_slots("bars", function(add)
        for c = 1, 5 do
            cell_img[c] = {}
            for s = 1, 32 do add(cell_img[c], s, DIR .. fmt("cell/%s_s%02d.png", CELL_COLOURS[c], s)) end
        end
        for c = 1, 4 do
            st_p[c], st_f[c] = {}, {}
            for p = 1, 8 do add(st_p[c], p, DIR .. fmt("stamina/%s_p%d.png", ST_COLOURS[c], p)) end
            st_q[c] = {}
            for p = 1, 7 do add(st_q[c], p, DIR .. fmt("stamina/%s_q%d.png", ST_COLOURS[c], p)) end
            for j = 0, 63 do add(st_f[c], j, DIR .. fmt("stamina/%s_f%02d.png", ST_COLOURS[c], j)) end
        end
        add(one, "empty", DIR .. "cell/cell_empty.png")
        add(one, "edge", DIR .. "cell/cell_edge_glow.png")
        add(one, "flash_dmg", DIR .. "cell/cell_flash_damage.png")
        add(one, "flash_heal", DIR .. "cell/cell_flash_heal.png")
        add(one, "body", DIR .. "stamina/boss_body_1024x128.png")
        add(one, "st_edge", DIR .. "stamina/boss_fill_edge.png")
    end)
    IM.set_slots("bars_glass", function(add)
        add(one, "glass", DIR .. "cell/glass_shard.png")
    end)
end

-- every bar image loaded (the main script hides Wilds' bars only once ours can draw whole). 0.2.5: none may be missing:
-- a finished set with missing images counted as ready, so Wilds' bars were hidden and ours drew nothing
function M.broken()
    if not IM.ready("bars") then return false end
    local _, missing = IM.counts("bars")
    return missing > 0
end
function M.ready() return IM.ready("bars") and not M.broken() end

function M.counts()
    local l1, m1 = IM.counts("bars")
    local l2, m2 = IM.counts("bars_glass")
    return l1 + l2, m1 + m2
end

local image = G.image
local set = { p = st_p, q = st_q, f = st_f }
local function stamina_layer(colour, p, s0, s1, ff, a, bx, by, bw, bh)
    G.layer(set, colour, p, s0, s1, ff, a, bx, by, bw, bh)
end

-- The health cells of one bar (docs\spec-b3-bars.md section 5), shared by the player's bar and each party member's mini bar
-- (docs\spec-b3-party.md). ax, ay = top-left of the cell grid in pixels, u = pixels per layout unit, ga = the block's alpha.
function M.draw_cells(view, ax, ay, u, ga)
    local cw, ch = PITCH_U * u, CELL_H_U * u
    local hp_a, red_a, lost_a = view.hp_a, view.red_a, view.lost_a
    local heat_a, heal_a = view.heat_a, view.heal_a
    local lost_s, red_s, hp_s, heal_s = view.s_lost, view.s_red, view.s_hp, view.s_heal
    for i = 1, 20 do
        local ca = view.cell_a[i]
        if ca > 0.003 then
            local row = i > 10 and 1 or 0
            local x = ax + ((i - 1) % 10) * cw
            local y = ay + row * ROW2_Y_U * u
            local a = ga * ca
            if view.locked[i] then
                image(one.empty, x, y, cw, ch, a * model.LOCKED_A)
            else
                -- an opaque full fill hides the empty cell under it: skip that draw (saves up to 20)
                if not (hp_s[i] == 32 and a * hp_a >= 0.997) then image(one.empty, x, y, cw, ch, a) end
                local s = lost_s[i]
                if s > 0 then image(cell_img[C_LOST][s], x, y, cw, ch, a * lost_a) end
                s = red_s[i]
                if s > 0 then image(cell_img[C_RED][s], x, y, cw, ch, a * red_a) end
                s = hp_s[i]
                if s > 0 then
                    image(cell_img[C_HEALTH][s], x, y, cw, ch, a * hp_a)
                    if heat_a > 0 then image(cell_img[C_HEAT][s], x, y, cw, ch, a * heat_a) end
                end
                s = heal_s[i]
                if s > 0 then image(cell_img[C_HEAL][s], x, y, cw, ch, a * heal_a) end
                local f = view.f_dmg[i]
                if f > 0 then image(one.flash_dmg, x, y, cw, ch, a * f) end
                f = view.f_heal[i]
                if f > 0 then image(one.flash_heal, x, y, cw, ch, a * f) end
            end
        end
    end
    local gi = view.glow_i
    if gi > 0 then
        local ca = view.cell_a[gi]
        if ca > 0.003 then
            local row = gi > 10 and 1 or 0
            local x = ax + ((gi - 1) % 10) * cw + (CAP_X0 + view.glow_f * (CAP_X1 - CAP_X0)) * cw
            image(one.edge, x - GLOW_W_U * u * 0.5, ay + row * ROW2_Y_U * u, GLOW_W_U * u, ch, ga * ca * view.glow_a)
        end
    end
end

-- Vergil's glass, drawn on its own and first (the glue calls it before the Devil Trigger gauge and the bars): in DMC5
-- it sits behind the emblem, the cells and the DT gauge. Counts its draw into M.draws like M.draw.
function M.draw_glass(view, cfg)
    G.draws = 0
    if view.visible and cfg.bars_glass then
        local sw, sh = d2d.surface_size()
        local u = cfg.bars_scale * sh / 1080
        local ax, ay = cfg.bars_x / 100 * sw, cfg.bars_y / 100 * sh
        image(one.glass, ax + GLASS_X_U * u, ay + GLASS_Y_U * u, GLASS_W_U * u, GLASS_W_U * GLASS_ASPECT * u, view.ga)
    end
    M.draws = G.draws
end

local draw_impl
function M.draw(view, cfg)
    G.draws = 0
    draw_impl(view, cfg)
    M.draws = G.draws
end

draw_impl = function(view, cfg)
    if not view.visible then return end
    local sw, sh = d2d.surface_size()
    local u = cfg.bars_scale * sh / 1080
    local ax, ay = cfg.bars_x / 100 * sw, cfg.bars_y / 100 * sh
    local ga = view.ga
    local cw, ch = PITCH_U * u, CELL_H_U * u

    M.draw_cells(view, ax, ay, u, ga)

    -- stamina: body, the fill (or the red exhausted fill), the cold overlay, the tough segment, the edge glow
    -- the fill's visible span (X0..X1 of the piece) lines up with the health row's capsules: same left end, and as long as
    -- the row at ST_REF stamina
    local row_w = 10 * cw * (CAP_X1 - CAP_X0)
    local span = row_w * view.st_total / math.max(ST_REF, view.st_total)
    local bw = span / (model.X1 - model.X0)
    local bh = BAR_H_U * STAMINA_H * u
    local bx = ax + CAP_X0 * cw - model.X0 * bw
    local by = ay + (CELL_H_U * 0.5 + STAMINA_Y_U) * u - bh * 0.5
    image(one.body, bx, by, bw, bh, ga)
    local p, s0, s1 = view.st_p, view.st_s0, view.st_s1
    stamina_layer(view.st_main == 2 and S_EXHAUST or S_FILL, p, s0, s1, view.st_ff, ga * view.st_a, bx, by, bw, bh)
    if view.cold_a > 0 then stamina_layer(S_COLD, p, s0, s1, view.st_ff, ga * view.cold_a, bx, by, bw, bh) end
    if view.tough_a > 0 then stamina_layer(S_TOUGH, 0, view.tough_s0, view.tough_s1, view.tough_ff, ga * view.tough_a, bx, by, bw, bh) end
    if view.edge_a > 0 then
        local ex = bx + (model.X0 + view.edge_v * (model.X1 - model.X0)) * bw
        image(one.st_edge, ex - EDGE_W_U * u * 0.5, by, EDGE_W_U * u, bh, ga * view.edge_a)
    end
end

-- Party members' mini bars (docs\spec-b3-party.md): the health cells only, at the game's own gauge spot. sts[i].view is the
-- row's model view, inps[i].x / .y the gauge panel's position in GUI units, inps[i].vw / .vh the size of the party HUD's view in
-- the same units (nil = 1920 x 1080). The view keeps its aspect and is centred. cfg.party_bars_dx / dy move every bar in those
-- units. 0.2.4: the view's real size is used; 1920 x 1080 was assumed, which put the bars off on 16:10 screens.
M.party_draws = 0
function M.draw_party(sts, inps, n, cfg)
    G.draws = 0
    local sw, sh = d2d.surface_size()
    local dx, dy = cfg.party_bars_dx, cfg.party_bars_dy
    for i = 1, n do
        local v = sts[i].view
        if v.visible then
            local p = inps[i]
            local vw, vh = p.vw or 1920, p.vh or 1080
            local s = math.min(sw / vw, sh / vh)
            M.draw_cells(v, (sw - vw * s) / 2 + (p.x + dx) * s, (sh - vh * s) / 2 + (p.y + dy) * s, cfg.party_bars_scale * s, v.ga)
        end
    end
    M.party_draws = G.draws
end

return M
