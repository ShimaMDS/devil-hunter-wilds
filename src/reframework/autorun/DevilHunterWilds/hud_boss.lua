-- DMC5 boss bar for the monster: d2d drawing of the view made by boss_model.lua (docs\spec-b3-boss.md section 5).
-- M.init() registers the images with images.lua (loaded while wanted, 0.2.2); M.draw(view, cfg) only draws (no tables, closures or strings
-- per draw). The tiling is glassbar.lua's (whole-pixel inner edges, integer widths), shared with the stamina bar of part 1.
local model = require("DevilHunterWilds.bars_model")
local G = require("DevilHunterWilds.glassbar")
local IM = require("DevilHunterWilds.images")

local M = {}
local floor = math.floor

local DIR = "DevilHunterWilds/bars/boss/"      -- under reframework\images\

-- Layout (tuned in game). The art piece is 1024 x 128: bh = 128 px x boss_h at 1080p, scaled with the screen height.
local PIECE_H = 128
-- The stamina (fatigue) bar: a small bar under the name, above the health bar, left-aligned with the health fill (the
-- user, 2026-12-13: "put monster fatigue as a smaller bar below the monster name to keep things neat"; it was a 0.35-high
-- full-width bar under the health bar).
local ST_W = 0.30                 -- its width, as a share of the health bar's
local ST_H = 0.30                 -- its height, as a share of the health bar's
local ST_GAP = 0.04               -- gap between the stamina fill's bottom and the health fill's top, in health-piece heights
local NAME_GAP = 0.03             -- gap between the name's line and the stamina fill's top, in health-piece heights
local LINE_H = 1.3                -- the name's line height, in font sizes
local FILL_T, FILL_B = 34 / 128, 89 / 128   -- the fill's rows in the 128 px piece (alpha > 40, boss_p8.png); the rest
                                            -- is glow and the body's spikes (measured 2026-12-13)
local EDGE_FRAC = 48 / 2048       -- boss_fill_edge.png: 48 px of a 2048 px piece (as the stamina edge of part 1)
local NAME_DY = 0.10              -- the name's top above the health piece's top, in health-bar heights
-- The name (the user, 2026-12-13: "should be edited to be more readable": thin Cinzel at 22 px and 70 % white was lost on
-- bright ground): 26 px, opaque, a 1.5 px dark outline and a soft drop shadow.
local NAME_ALPHA = 1.0
local FONT_SIZE = 26              -- at 1440p; scaled with the screen height since 0.2.4 (fs / px in draw_impl)
local OUTLINE = 1.5               -- px; drawn as 4 offset copies in OUTLINE_RGB
local OUTLINE_A = 0.85
local SHADOW = 2.5                -- px down-right
local SHADOW_A = 0.55
local OUTLINE_RGB = 0x0A0A0A
-- Ailment buildup row (the user, 2026-12-13: next to the name when the name is on; when it's off, on the name's line,
-- centred over the bar: "would probably look nicer if all the ailments were in the center with names off").
-- One icon per ailment that has started building up or is active (boss_game.AILMENTS order), Wilds' own icons
-- (art\dmc5-bars\steps\ailment, 112 px squares with the icon centred). Under each icon a thin gauge: buildup (white)
-- filling, or while the ailment is active the time left (amber) draining.
local AIL_DIR = "DevilHunterWilds/bars/ailment/"
local AIL_KEYS = { "paralyse", "sleep", "blast", "stun", "poison", "tired", "capture" }
local AIL_ICON = 1.15             -- icon size, in font sizes
local AIL_GAP = 0.22              -- gap between icons, in font sizes
local AIL_NAME_GAP = 0.55         -- gap after the name, in font sizes
local AIL_GAUGE_H = 0.15          -- gauge height, in font sizes
local AIL_GAUGE_W = 0.8           -- gauge width, as a share of the icon
local AIL_MIN_F = 0.01            -- buildup below this is not shown
local AIL_BACK = 0x99000000       -- gauge background (ARGB)
local AIL_BUILD_RGB = 0xEDEDED
local AIL_ACTIVE_RGB = 0xFFB347
-- Capture threshold notch (the user, 2026-12-13): shown once the monster is capturable, at the threshold's HP share.
-- A thin dark cut through the fill, like a segment divider in the glass (the user: "something more subtle instead of
-- a white line"; the first version was a white line with an outline sticking out of the bar).
-- Styles (2026-12-15, a Nexus comment: "the capture threshold line is a bit hard to see"): subtle stays the default
-- (the user's look); bold and bright for players who want it plain. w px, a alpha, inset = share of the fill's height
-- kept clear at top and bottom; core = an inner light line (w, a) drawn over the dark one.
-- 2026-12-16 (the user: "remove subtle, and bold and bright should be something dark/light with our own texture so it
-- isnt just a line"): two glass-shard images, dark and light (tools\art\gen_capture_mark.py, 64 x 128 like the bar's
-- 128 px pieces), drawn at CAP_SCALE x the bar's height, centred on the fill at the threshold. The lines below are
-- only the fallback when an image is missing. Old saved values map over: subtle / bold -> dark, bright -> light.
local CAP_STYLES = {
    dark = { w = 3, a = 0.95, inset = 0.0, img = "capture_mark_dark.png" },
    light = { w = 4, a = 0.9, inset = 0.0, core_w = 2, core_a = 0.95, img = "capture_mark_light.png" },
}
CAP_STYLES.subtle, CAP_STYLES.bold, CAP_STYLES.bright = CAP_STYLES.dark, CAP_STYLES.dark, CAP_STYLES.light
M.CAP_SCALE = 0.3          -- the mark's height x the bar piece's (the piece has wide clear margins round the thin fill;
                           -- 1.6 then 1.0 were "way too big"; 0.3 picked by the user 2026-12-16 from in-game shots)
local CAP_W, CAP_H = 64, 128
local cap_img = {}           -- style -> image
local CAP_CORE_RGB = 0xFFFFFF
-- Draw the chunk as the full layer from the left (prefix + slices, under the fill: the spec). false = only the slices from
-- the fill's end (no tint under the fill, more draws for a big chunk). Switch if the red shows through the fill.
M.CHUNK_FULL = false   -- v2 pieces (2026-12-15): the fill is part-transparent over the chunk, so draw the chunk only past the fill end, as DMC5 does
-- ...up to this many slices; a longer chunk (a big combo) is drawn as the full layer (fewer draws; the fill is then tinted red
-- for the moment the chunk shows)
M.CHUNK_SLICES_MAX = 16

local COLOURS = { "boss", "boss_chunk", "mstam", "mtired" }
local C_BOSS, C_CHUNK, C_STAM, C_TIRED = 1, 2, 3, 4

local set = G.new_set()
local one = {}               -- one.body, one.edge: the single pieces (nil until the "boss" image set has loaded them)
local font
local ail_img = {}
local name_w, name_for = 0.0, nil   -- the name's measured width, for the string and font it was measured with
-- The name's font (settings boss_name_font; the user, 2026-12-13: "a more DMC-styled font"). Family names as Windows
-- registers them (read from the files' name tables); a family that isn't installed falls back to the system font.
-- Cinzel (Roman capitals, OFL) is the default; Segoe UI was the font before.
M.FONTS = {
    cinzel = { "Cinzel", true }, cinzel_black = { "Cinzel Black", false }, old_english = { "Old English Text MT", false },
    felix = { "Felix Titling", false }, segoe = { "Segoe UI", false },
}
local font_key, font_size = nil, FONT_SIZE
local function make_font(key, size)
    font_key, font_size = key, size
    font = nil
    if not (d2d and d2d.Font and d2d.Font.new) then return end
    local f = M.FONTS[key] or M.FONTS.cinzel
    local ok, fo = pcall(d2d.Font.new, f[1], size, f[2], false)
    if ok then font = fo end
    name_for = nil
end
local function measure_name(name)
    if name == name_for then return name_w end
    name_for = name
    local ok, w = pcall(function() return font:measure(name) end)
    name_w = (ok and type(w) == "number") and w or #name * font_size * 0.62
    return name_w
end
M.draws = 0

-- Registers the "boss" image set (the bar, ailment icons, capture marks) with the image manager (images.lua, 0.2.2,
-- 2026-12-16): loaded while the main script wants it (a fight with the monster bar on), freed after; until then every
-- piece is nil and skipped (G.image; the capture mark falls back to its line).
function M.init()
    IM.set_slots("boss", function(add)
        for c = 1, 4 do G.add_colour(set, c, DIR, COLOURS[c], add) end
        add(one, "body", DIR .. "boss_body_1024x128.png")
        add(one, "edge", DIR .. "boss_fill_edge.png")
        for _, k in ipairs(AIL_KEYS) do add(ail_img, k, AIL_DIR .. "ail_" .. k .. ".png") end
        add(cap_img, "dark", DIR .. CAP_STYLES.dark.img)
        add(cap_img, "light", DIR .. CAP_STYLES.light.img)
    end)
    font_key = nil   -- made at the first draw, from the setting
end

function M.counts() return IM.counts("boss") end

local image = G.image
local layer = G.layer

local function draw_impl(view, cfg)
    if not view.visible then return end
    local sw, sh = d2d.surface_size()
    local a = view.ga * view.ma
    if a <= 0.003 then return end
    local bh = floor(PIECE_H * cfg.boss_h * sh / 1080 + 0.5)
    local px = sh / 1440                                     -- the name, its outline and the icons were tuned at 1440p
    local fs = floor(FONT_SIZE * px + 0.5)
    local span = cfg.boss_w / 100 * sw                       -- the fill's visible span
    local bw = span / (model.X1 - model.X0)                  -- the whole piece
    -- the piece's left edge on a whole pixel: every inner boundary derives from it
    local bx = G.rnd(cfg.boss_x / 100 * sw - (model.X0 + model.X1) * 0.5 * bw)
    local by = G.rnd(cfg.boss_y / 100 * sh - bh * 0.5)
    local v = view.v

    image(one.body, bx, by, bw, bh, a)
    if view.chunk_on then
        local j0 = floor(v * 64 + 1e-9)
        if M.CHUNK_FULL or view.chunk_s1 - j0 >= M.CHUNK_SLICES_MAX then
            layer(set, C_CHUNK, view.chunk_p, view.chunk_s0, view.chunk_s1, view.chunk_ff, a, bx, by, bw, bh)
        else
            -- the slices from the one holding the fill's end to the chunk's end (the chunk's prefix part would cover the
            -- fill, so it isn't used: a chunk ending on a prefix boundary, e.g. from full HP, was drawn as nothing)
            layer(set, C_CHUNK, 0, j0, view.chunk_s1, view.chunk_ff, a, bx, by, bw, bh)
        end
    end
    layer(set, C_BOSS, view.fill_p, view.fill_s0, view.fill_s1, view.fill_ff, a, bx, by, bw, bh)
    if view.edge_a > 0 then
        local ex = bx + (model.X0 + view.edge_v * (model.X1 - model.X0)) * bw
        local ew = bw * EDGE_FRAC
        image(one.edge, ex - ew * 0.5, by, ew, bh, a * view.edge_a)
    end

    -- capture threshold: a notch across the health fill, once the monster is capturable (boss_game, M.capture_mark)
    if view.cap_on and view.cap_t > 0 and cfg.boss_capture ~= false and d2d.fill_rect then
        local cx = G.rnd(bx + (model.X0 + view.cap_t * (model.X1 - model.X0)) * bw)
        local st = CAP_STYLES[cfg.boss_capture_style] or CAP_STYLES.light
        local im = (st == CAP_STYLES.dark) and cap_img.dark or cap_img.light
        if im then
            local mh = bh * M.CAP_SCALE
            local mw = mh * CAP_W / CAP_H
            local ymid = by + bh * (FILL_T + FILL_B) * 0.5           -- the fill's middle = the image's fill middle
            image(im, G.rnd(cx - mw * 0.5), G.rnd(ymid - mh * (FILL_T + FILL_B) * 0.5), mw, mh, a)
        else
            local inset = bh * (FILL_B - FILL_T) * st.inset
            local y0, y1 = by + bh * FILL_T + inset, by + bh * FILL_B - inset
            d2d.fill_rect(cx - st.w * 0.5, y0, st.w, y1 - y0, (floor(a * st.a * 255 + 0.5) << 24) | OUTLINE_RGB)
            if st.core_w then
                d2d.fill_rect(cx - st.core_w * 0.5, y0, st.core_w, y1 - y0, (floor(a * st.core_a * 255 + 0.5) << 24) | CAP_CORE_RGB)
            end
        end
    end

    local fill_l = bx + model.X0 * bw
    local name_y = by - bh * NAME_DY
    if cfg.boss_stamina and view.has_st then
        local sbh = floor(bh * ST_H + 0.5)
        local sbw = bw * ST_W
        local sbx = G.rnd(fill_l - model.X0 * sbw)          -- its fill starts where the health fill starts
        -- the stamina fill's bottom just above the health fill's top (the pieces' transparent margins overlap)
        local sby = by + G.rnd(bh * (FILL_T - ST_GAP) - sbh * FILL_B)
        image(one.body, sbx, sby, sbw, sbh, a)
        local c = view.st_mode == 2 and C_TIRED or C_STAM
        layer(set, c, view.st_p, view.st_s0, view.st_s1, view.st_ff, a * view.st_a, sbx, sby, sbw, sbh)
        name_y = sby + sbh * FILL_T - bh * NAME_GAP - fs * LINE_H
    end

    if cfg.boss_name then
        local fk = cfg.boss_name_font or "cinzel"
        if fk ~= font_key or fs ~= font_size then make_font(fk, fs) end
    end
    local row_x = nil   -- nil = no name drawn: the row is centred over the bar (the user, 2026-12-13)
    if cfg.boss_name and font and view.name ~= "" then
        local aa = floor(a * NAME_ALPHA * 255 + 0.5)
        if aa > 0 then
            local name = view.name
            local sa = floor(aa * SHADOW_A + 0.5)
            local oa = floor(aa * OUTLINE_A + 0.5)
            local ol, sd = OUTLINE * px, SHADOW * px
            d2d.text(font, name, fill_l + sd, name_y + sd, (sa << 24) | OUTLINE_RGB)
            local oc = (oa << 24) | OUTLINE_RGB
            d2d.text(font, name, fill_l - ol, name_y, oc)
            d2d.text(font, name, fill_l + ol, name_y, oc)
            d2d.text(font, name, fill_l, name_y - ol, oc)
            d2d.text(font, name, fill_l, name_y + ol, oc)
            d2d.text(font, name, fill_l, name_y, (aa << 24) | 0xFFFFFF)
            row_x = fill_l + measure_name(name) + fs * AIL_NAME_GAP
        end
    end

    local ail = view.ail
    if cfg.boss_ailments ~= false and ail then
        local icon = floor(fs * AIL_ICON + 0.5)
        local gh = fs * AIL_GAUGE_H
        local gw = icon * AIL_GAUGE_W
        local line = fs * LINE_H
        local y = name_y + (line - icon - gh) * 0.5
        local x = row_x
        if not x then
            local n = 0
            for i = 1, #ail do local e = ail[i]; if e.on or e.f >= AIL_MIN_F then n = n + 1 end end
            local width = n * icon + (n > 1 and (n - 1) * fs * AIL_GAP or 0)
            x = bx + (model.X0 + model.X1) * 0.5 * bw - width * 0.5
        end
        local now = view.t or 0.0
        local rect = d2d.fill_rect
        for i = 1, #ail do
            local e = ail[i]
            if e.on or e.f >= AIL_MIN_F then
                image(ail_img[e.key], x, y, icon, icon, a)
                if rect then
                    local gx, gy = x + (icon - gw) * 0.5, y + icon
                    local ba = floor(((AIL_BACK >> 24) & 0xFF) * a + 0.5)
                    rect(gx, gy, gw, gh, (ba << 24) | (AIL_BACK & 0xFFFFFF))
                    local frac, rgb = e.f, AIL_BUILD_RGB
                    if e.on then
                        local left = e.left - (now - (e.at or now))
                        frac = (e.len > 0 and left > 0) and left / e.len or 0.0
                        rgb = AIL_ACTIVE_RGB
                    end
                    if frac > 1.0 then frac = 1.0 end
                    if frac > 0.0 then rect(gx, gy, gw * frac, gh, (floor(a * 255 + 0.5) << 24) | rgb) end
                end
                x = x + icon + fs * AIL_GAP
            end
        end
    end
end

function M.draw(view, cfg)
    G.draws = 0
    draw_impl(view, cfg)
    M.draws = G.draws
end

return M
