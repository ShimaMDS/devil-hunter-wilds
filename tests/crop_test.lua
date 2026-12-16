-- Tests of the cropped HUD images (0.2.2 step 4, 2026-12-16; docs\spec-0.2.2-vram.md): tools\crop_images.py stores PNGs
-- cut to their visible pixels + 2 transparent px and writes img_crop.lua; images.lua tags each handle, IM.place maps a
-- draw of the original canvas onto the crop. The rule (the user's): nothing may look different. Checked here:
--   1. the table against the files on disk (each PNG's real size = its crop; the crop inside its canvas);
--   2. IM.place for every cropped image at several positions, scales, squashes: the crop's corners land exactly where
--      those pixels of the original canvas did (an affine map, so every pixel in between does too);
--   3. the real draw paths end to end: the rank HUD (hud.lua / hud_dmc5.lua: flight, yaw strip, fills, flame overlay,
--      caution, dissolve, words, streaks, halo, burst, rank-up art, pink halo) and the DT gauge (hud_dt.lua: back plate,
--      cells, fills, loop, ready burst, outline, lightning, specks) are played twice with fresh modules, once without the
--      crop table (full canvases, as before step 4) and once with it, at several screen sizes and HUD scales: the same
--      images in the same order with the same alpha, and every cropped draw maps back onto exactly the canvas rectangle
--      the uncropped run drew.
-- (The pixels themselves: py -3.14 -I tools\crop_images.py --verify, against git.)
-- Run from .claude\dhw:  lua54 tests\crop_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end
local function close(a, b) return math.abs(a - b) <= 1e-6 * math.max(1, math.abs(a), math.abs(b)) end

local IMG = "src/reframework/images/"
local CROP = dofile("src/reframework/autorun/DevilHunterWilds/img_crop.lua")

-- PNG size from the IHDR chunk (bytes 17..24, big-endian)
local function png_size(p)
    local f = io.open(IMG .. p, "rb")
    if not f then return nil end
    local s = f:read(24)
    f:close()
    if not s or #s < 24 or s:sub(2, 4) ~= "PNG" then return nil end
    return (">I4"):unpack(s, 17), (">I4"):unpack(s, 21)
end
local function exists(p) local f = io.open(IMG .. p, "rb"); if f then f:close() return true end return false end

-- ---------------------------------------------------------------- fake d2d (records image draws)
local SW, SH = 2560, 1440
local calls = {}
local bad_rects = {}             -- (the HUD draws inside a pcall: a failing check there would be swallowed)
local function reset_calls() for i = #calls, 1, -1 do calls[i] = nil end end
d2d = {
    Image = { new = function(path)
        if not exists(path) then return nil end
        return { path = path }
    end },
    surface_size = function() return SW, SH end,
    register = function() end,
    image = function(im, x, y, w, h, a)
        if not (x == x and y == y and w == w and h == h and w > 0 and h > 0) then bad_rects[#bad_rects + 1] = im.path end
        calls[#calls + 1] = { p = im.path, x = x, y = y, w = w, h = h, a = a or 1.0 }
    end,
    fill_circle = function() end,
    circle = function() end,
    line = function() end,
}
local logs = {}
log = { error = function(m) logs[#logs + 1] = m end }

-- fresh copies of every DHW module (no animation state carried from the other run)
local function fresh()
    for k in pairs(package.loaded) do
        if k:find("^DevilHunterWilds") then package.loaded[k] = nil end
    end
    local IM = require("DevilHunterWilds.images")
    return IM
end

-- ---------------------------------------------------------------- 1. the table and the files
case("img_crop.lua matches the files: each cropped PNG has its crop's size, the crop lies inside its canvas", function()
    local n, fam = 0, {}
    for p, c in pairs(CROP) do
        n = n + 1
        local ox, oy, cw, ch, W, H = c[1], c[2], c[3], c[4], c[5], c[6]
        check(ox >= 0 and oy >= 0 and cw > 0 and ch > 0 and ox + cw <= W and oy + ch <= H, "crop inside the canvas: " .. p)
        check(cw < W or ch < H, "a crop is smaller than its canvas: " .. p)
        local w, h = png_size(p)
        check(w == cw and h == ch, ("%s on disk is %sx%s, its crop %dx%d (re-run tools\\crop_images.py)"):format(p,
            tostring(w), tostring(h), cw, ch))
        local d = p:match("^DevilHunterWilds/(.+)/[^/]+$")
        fam[d] = (fam[d] or 0) + 1
    end
    check(n > 800, "the crop table lists the cropped images: " .. n)
    for _, d in ipairs({ "dmc5/letters/256", "dmc5/flipbooks/yaw", "dmc5/effects", "dmc5/words", "bars/dt", "dmc5/fill_anim" }) do
        check((fam[d] or 0) > 0, "something cropped in " .. d)
    end
    check(not fam["bars/cell"] and not fam["bars/stamina"] and not fam["bars/boss"], "the bar pieces stay uncropped")
    -- fill_anim: cropped since 2026-12-16 after its alpha-1 specks were cleared (the user's go, measured: tools\crop_images.py)
    check(fam["dmc5/fill_anim"] == 560, "every fill_anim frame cropped: " .. tostring(fam["dmc5/fill_anim"]))
    for p in pairs(CROP) do check(not p:find("dt_possible", 1, true), "the outline art stays as it is: " .. p) end
    local IM = fresh()
    local ix = IM.index()
    check(ix and ix.dup, "img_index.lua loads")
    for from, to in pairs(ix.dup) do
        local a, b = CROP[from], CROP[to]
        check((a == nil) == (b == nil), "a duplicate and its canonical image are both cropped or both not: " .. from)
        if a then
            for i = 1, 6 do check(a[i] == b[i], "a duplicate shares its canonical image's crop: " .. from) end
        end
    end
    print(("        (%d cropped images)"):format(n))
end)

-- ---------------------------------------------------------------- 2. IM.place
case("IM.place: every cropped image's corners land where those pixels of its canvas did (positions, scales, squash)", function()
    local IM = fresh()
    local RECTS = {
        { 0, 0, 1, 1 }, { 1234.5, 678.25, 0.37, 0.37 }, { -50.3, 900.9, 2.77, 2.77 }, { 2000.125, -12.5, 0.12, 1.0 },
        { 333.3, 444.4, 1.6, 0.4 }, { 7.0, 9.0, 0.5813, 0.5813 },
    }
    local checked = 0
    for p, c in pairs(CROP) do
        local im = { path = p }
        local ox, oy, cw, ch, W, H = c[1], c[2], c[3], c[4], c[5], c[6]
        IM.crop_of[im] = { ox / W, oy / H, cw / W, ch / H, cw, ch }
        for _, r in ipairs(RECTS) do
            local x, y, w, h = r[1], r[2], W * r[3], H * r[4]              -- the original canvas drawn at x, y, w x h
            local sx, sy = w / W, h / H
            local x2, y2, w2, h2 = IM.place(im, x, y, w, h)
            check(close(x2, x + ox * sx) and close(y2, y + oy * sy), "top left corner: " .. p)
            check(close(x2 + w2, x + (ox + cw) * sx) and close(y2 + h2, y + (oy + ch) * sy), "bottom right corner: " .. p)
            check(close(w2 / cw, sx) and close(h2 / ch, sy), "same pixel size: " .. p)
            checked = checked + 1
        end
        IM.crop_of[im] = nil
    end
    local plain = { path = "x.png" }
    local a, b, cc, d = IM.place(plain, 1.5, 2.5, 30, 40)
    check(a == 1.5 and b == 2.5 and cc == 30 and d == 40, "an uncropped image is drawn as given, bit for bit")
    print(("        (%d placements)"):format(checked))
end)

case("images.lua tags a loaded handle with its crop only when the bitmap has the crop's size", function()
    local IM = fresh()
    local p, c = next(CROP)
    local made = {}
    local real = d2d.Image.new
    d2d.Image.new = function(path)
        local o = { path = path }
        if made.size then o.size = made.size end
        return o
    end
    local slot = {}
    IM.set_index(nil)
    -- a stub with size() = the crop: tagged
    made.size = function() return c[3], c[4] end
    IM.set_slots("t1", function(add) add(slot, 1, p) end)
    IM.preload("t1")
    check(IM.crop_of[slot[1]] ~= nil, "cropped file: tagged")
    -- size() = the full canvas (an old full-size file): not tagged, drawn as a full canvas, one log line
    IM.reset()
    made.size = function() return c[5], c[6] end
    local nlog = #logs
    IM.set_slots("t2", function(add) add(slot, 2, p) end)
    IM.preload("t2")
    check(slot[2] ~= nil and IM.crop_of[slot[2]] == nil, "full-size file: not tagged")
    check(#logs == nlog + 1 and logs[#logs]:find("drawn uncropped", 1, true), "logged once")
    -- no crop table: never tagged
    IM.reset()
    IM.set_crop(nil)
    made.size = nil
    IM.set_slots("t3", function(add) add(slot, 3, p) end)
    IM.preload("t3")
    check(slot[3] ~= nil and IM.crop_of[slot[3]] == nil, "no table: not tagged")
    d2d.Image.new = real
    for i = #logs, 1, -1 do logs[i] = nil end         -- (the expected log line above)
end)

-- ---------------------------------------------------------------- 3. the draw paths, cropped vs not
-- maps a recorded draw back onto its image's original canvas (identity for an uncropped image)
local function canvas(cl)
    local c = CROP[cl.p]
    if not c then return cl.x, cl.y, cl.w, cl.h end
    local sx, sy = cl.w / c[3], cl.h / c[4]
    return cl.x - c[1] * sx, cl.y - c[2] * sy, c[5] * sx, c[6] * sy
end

local drawn_cropped = {}
local function compare(a, b, what)
    check(#a == #b, ("%s: %d draws without the crop, %d with it"):format(what, #a, #b))
    local nc = 0
    for i = 1, #a do
        local u, k = a[i], b[i]
        check(u.p == k.p, ("%s, draw %d: %s vs %s"):format(what, i, u.p, k.p))
        check(u.a == k.a, ("%s, draw %d (%s): alpha %s vs %s"):format(what, i, u.p, u.a, k.a))
        local x, y, w, h = canvas(k)
        if not (close(x, u.x) and close(y, u.y) and close(w, u.w) and close(h, u.h)) then
            error(("FAIL: %s, draw %d (%s): canvas %.6f %.6f %.6f %.6f with the crop, %.6f %.6f %.6f %.6f without"):format(
                what, i, u.p, x, y, w, h, u.x, u.y, u.w, u.h))
        end
        if CROP[k.p] then
            nc = nc + 1
            drawn_cropped[k.p] = true
            check(k.w < u.w - 1e-9 or k.h < u.h - 1e-9, "a cropped image draws a smaller rectangle: " .. k.p)
        end
    end
    return nc
end

-- the rank HUD: a scripted fight, one record list per run
local function hud_run(crop_on, sw, sh, settings, opts)
    SW, SH = sw, sh
    local IM = fresh()
    if not crop_on then IM.set_crop(nil) end
    local hud = require("DevilHunterWilds.hud")
    local clock = 0
    hud.set_clock(function() return clock end)
    IM.reset(); hud.init()
    if opts.no_rankup_art then                      -- the landing without its art: the burst at S and above
        local names = { "style_fx", "style_halo_pink" }
        for r = 1, 7 do names[#names + 1] = "style_r" .. r; names[#names + 1] = "style_dis_r" .. r end
        IM.preload(table.unpack(names))
    else
        IM.preload()
    end
    math.randomseed(7)
    reset_calls()
    local view = { rank = 0, fill = 0, caution = nil, visible = true, hit_seq = 0 }
    local ev = { n = 0 }
    local t = 100.0
    local function run(secs, fn)
        local steps = math.floor(secs * 60 + 0.5)
        for i = 1, steps do
            if fn then fn(i / steps) end
            hud.draw(view, ev, settings)
            ev.n = 0
            t = t + 1 / 60
            clock = t
            if i % 9 == 0 then view.hit_seq = view.hit_seq + 1 end   -- scoring hits: the halo pulse
        end
    end
    clock = t
    for r = 1, 7 do                                  -- climb D..SSS, each gauge filling 0 -> 1
        view.rank, view.fill = r, 0
        run(2.2, function(u) view.fill = u end)
    end
    view.caution, view.caution_left = 0.5, 3.0      -- caution at SSS: steady, then the dissolve to the drop
    run(3.0, function(u) view.fill = 0.6 * (1 - u); view.caution_left = 3.0 * (1 - u) end)
    view.caution, view.caution_left = nil, nil
    ev[1], ev.n = { type = "rank_down", cause = "decay" }, 1
    view.rank, view.fill = 6, 0.0
    run(2.0, function(u) view.fill = 0.02 + 0.5 * u end)
    ev[1], ev.n = { type = "rank_down", cause = "hit" }, 1
    view.rank = 4
    run(1.5)
    for r = 3, 1, -1 do                              -- a drop with no known cause (fade + flight), then caution per rank
        view.rank, view.fill = r, 0.3
        run(0.6)
        view.caution, view.caution_left = 0.2, 1.3
        run(1.3, function(u) view.fill = 0.1 + 0.3 * u; view.caution_left = 1.3 * (1 - u) end)
        view.caution, view.caution_left = nil, nil
    end
    view.rank = 0                                    -- out to none
    run(0.6)
    return calls
end

case("rank HUD: every draw of a cropped image covers exactly its full canvas's place (screens, HUD scales, sway modes)", function()
    local total, ncrop = 0, 0
    local runs = {
        { 2560, 1440, { hud_caution_halo = true }, {} },
        { 1920, 1080, { hud_scale = 0.6, hud_sway = "yaw", hud_caution_halo = true }, {} },
        { 3840, 2160, { hud_scale = 1.8, hud_x = 70, hud_y = 50 }, { no_rankup_art = true } },
        { 2560, 1080, { hud_scale = 1.3, hud_sway = "yaw" }, { no_rankup_art = true } },
        { 1280, 720, { hud_scale = 0.45, hud_effects = false }, {} },
    }
    for _, R in ipairs(runs) do
        local what = ("%dx%d %s"):format(R[1], R[2], tostring(R[3].hud_scale or 1.0))
        local a = {}
        for i, c in ipairs(hud_run(false, R[1], R[2], R[3], R[4])) do a[i] = c end
        local b = {}
        for i, c in ipairs(hud_run(true, R[1], R[2], R[3], R[4])) do b[i] = c end
        check(#a > 1000, what .. ": the scripted fight draws: " .. #a)
        ncrop = ncrop + compare(a, b, what)
        total = total + #a
    end
    check(#logs == 0, "no errors logged: " .. table.concat(logs, "; "))
    print(("        (%d draws, %d of them cropped images)"):format(total, ncrop))
end)

-- the DT gauge: DT off filling 0 -> 10 bars (the ready intro at 3), then DT on draining
local function dt_run(crop_on, sw, sh, cfg, anchor)
    SW, SH = sw, sh
    local IM = fresh()
    if not crop_on then IM.set_crop(nil) end
    local HD = require("DevilHunterWilds.hud_dt")
    HD.anchor = anchor
    IM.reset(); HD.init(); IM.preload()
    reset_calls()
    local v = { visible = true, now = 50.0, gauge = 0.0, on = false, need = 30.0,
        t_on = -1000.0, t_off = -1000.0, t_ready = -1000.0, t_empty = -1000.0 }
    local t = 50.0
    for i = 0, 600 do                                -- 10 s: 0 -> 100
        v.now, v.gauge = t, i / 6
        if v.gauge >= 30 and v.t_ready < 0 then v.t_ready = t end
        HD.draw(v, cfg)
        t = t + 1 / 60
    end
    v.on, v.t_on = true, t
    for i = 0, 1200 do                               -- 20 s: 100 -> 0 with DT on (the strips of every length)
        v.now, v.gauge = t, 100 - i / 12
        HD.draw(v, cfg)
        t = t + 1 / 60
    end
    return calls
end

case("DT gauge: every draw of a cropped image covers exactly its full canvas's place (screens, gauge scales, anchors)", function()
    local total, ncrop = 0, 0
    local runs = {
        { 2560, 1440, { dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 0.7 }, nil },
        { 1920, 1080, { dt_hud_x = 20, dt_hud_y = 30, dt_hud_scale = 0.45 }, nil },
        { 3440, 1440, { dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 1.6 }, { vw = 2520, vh = 1080, dx = 0, dy = 0 } },
        { 3840, 2160, { dt_hud_x = 50, dt_hud_y = 50, dt_hud_scale = 1.0 }, { vw = 1920, vh = 1080, dx = 12, dy = -7 } },
    }
    for _, R in ipairs(runs) do
        local what = ("DT %dx%d %.2f"):format(R[1], R[2], R[3].dt_hud_scale)
        local a = {}
        for i, c in ipairs(dt_run(false, R[1], R[2], R[3], R[4])) do a[i] = c end
        local b = {}
        for i, c in ipairs(dt_run(true, R[1], R[2], R[3], R[4])) do b[i] = c end
        check(#a > 5000, what .. ": the gauge draws: " .. #a)
        ncrop = ncrop + compare(a, b, what)
        total = total + #a
    end
    check(#logs == 0, "no errors logged: " .. table.concat(logs, "; "))
    print(("        (%d draws, %d of them cropped images)"):format(total, ncrop))
end)

local FAMILIES = { "rankup", "burst_fire", "halo_pulse", "halo_pink", "word", "streak", "dt_fill", "dt_frame", "dt_back",
                   "dt_ready", "dt_break", "dt_lightning" }
local function family(p)
    if p:find("/letters/", 1, true) then
        return p:find("dissolve", 1, true) and "dissolve" or (p:find("caution", 1, true) and "caution" or "letter")
    end
    if p:find("/yaw/", 1, true) then return "yaw" end
    for _, f in ipairs(FAMILIES) do if p:find("/" .. f, 1, true) then return f end end
    return "?"
end

case("the scripted runs drew every family of cropped images, all with sane rectangles", function()
    check(#bad_rects == 0, "every draw had a finite, positive rectangle: " .. table.concat(bad_rects, ", "))
    local fam, n, all = {}, 0, 0
    for p in pairs(CROP) do
        all = all + 1
        local f = family(p)
        fam[f] = fam[f] or { 0, 0 }
        fam[f][2] = fam[f][2] + 1
        if drawn_cropped[p] then fam[f][1] = fam[f][1] + 1; n = n + 1 end
    end
    local line = {}
    for f, c in pairs(fam) do
        line[#line + 1] = ("%s %d/%d"):format(f, c[1], c[2])
        if f ~= "halo_pink" then check(c[1] > 0, "no image drawn of " .. f) end
    end
    table.sort(line)
    print(("        (%d of %d cropped images drawn: %s)"):format(n, all, table.concat(line, ", ")))
end)

print(("crop_test: %d cases ok"):format(cases))
