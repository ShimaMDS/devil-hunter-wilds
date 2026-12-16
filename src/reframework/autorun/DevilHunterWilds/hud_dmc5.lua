-- DMC5 style-rank HUD theme: draws the rank cluster from DMC5's own art (art\dmc5-hud, see its NOTES.md).
-- Pure drawing + a small animation state machine. hud.lua owns settings, the clock and the d2d registration.
-- Everything per frame is arithmetic on preloaded images and upvalues: no tables, closures or strings are created in draw().
local M = {}

local IMG_DIR = "DevilHunterWilds/dmc5/"          -- under reframework\images\
-- Letter art: folder of the letter images (fill steps, caution variants, dissolve) and the canvas they are framed on, in mesh
-- units. Re-rendering the letters at 512 px with the same framing only needs LETTER_DIR changed (the canvas stays 0.44).
local LETTER_DIR = "letters/256/"
local LETTER_CANVAS = 0.44
local NAMES = { "D", "C", "B", "A", "S", "SS", "SSS" }

-- Per rank (index 1..7 = D..SSS), from layout.json: letter pos, panel scale, idle sway amplitude (deg),
-- LETTER_IN start yaw, word pos / scale / size / LETTER_TO_WORD frames, flash colour (rgb255, lightened at load).
local LAY = {
    { x = 0,  y = 0,   panel = 0.8, amp = 8,  yaw0 = 33, wx = -8,  wy = 220, ws = 0.8,  ww = 240, wh = 120, l2w = 4, fr = 72,  fg = 128, fb = 118 },
    { x = 14, y = -8,  panel = 0.8, amp = 13, yaw0 = 90, wx = -25, wy = 220, ws = 0.8,  ww = 240, wh = 120, l2w = 8, fr = 72,  fg = 128, fb = 118 },
    { x = 0,  y = 0,   panel = 0.8, amp = 15, yaw0 = 0,  wx = -10, wy = 230, ws = 0.8,  ww = 270, wh = 120, l2w = 5, fr = 72,  fg = 128, fb = 118 },
    { x = 0,  y = 0,   panel = 0.8, amp = 20, yaw0 = 30, wx = -6,  wy = 220, ws = 0.7,  ww = 442, wh = 120, l2w = 5, fr = 72,  fg = 128, fb = 118 },
    { x = 6,  y = -10, panel = 1.0, amp = 15, yaw0 = 0,  wx = -12, wy = 240, ws = 0.8,  ww = 300, wh = 180, l2w = 5, fr = 128, fg = 105, fb = 71 },
    { x = 0,  y = -16, panel = 1.0, amp = 30, yaw0 = 0,  wx = -5,  wy = 220, ws = 0.76, ww = 300, wh = 204, l2w = 5, fr = 128, fg = 105, fb = 71 },
    { x = -6, y = -16, panel = 1.0, amp = 15, yaw0 = 0,  wx = -29, wy = 230, ws = 0.78, ww = 480, wh = 264, l2w = 5, fr = 128, fg = 105, fb = 71 },
}
for i = 1, 7 do
    local p = LAY[i]
    p.flash = ((p.fr + 255) // 2) << 16 | ((p.fg + 255) // 2) << 8 | ((p.fb + 255) // 2)
    p.flash_a = i >= 5 and 0.6 or 0.4
end

-- Visible fill height of each letter step f000..f100 as a fraction of the glyph (art layout.json fill_visual.ours, measured from the
-- masks). A gauge g is shown at DMC5's height: (0, 0), (0.5, 0.5), (1.0, 0.9) interpolated; the two steps whose heights bracket it are
-- cross-faded by where it falls. (The letter's own size still swells with the gauge, 7 -> 9.)
local FILL_H = {
    { [0] = 0.0, 0.284, 0.353, 0.431, 0.5, 0.574, 0.657, 0.725, 0.794, 0.873, 0.946 },    -- D
    { [0] = 0.0, 0.17, 0.245, 0.335, 0.415, 0.5, 0.601, 0.676, 0.766, 0.851, 0.931 },     -- C
    { [0] = 0.0, 0.273, 0.338, 0.412, 0.481, 0.551, 0.63, 0.694, 0.769, 0.838, 0.898 },   -- B
    { [0] = 0.0, 0.284, 0.349, 0.423, 0.493, 0.563, 0.642, 0.707, 0.777, 0.847, 0.912 },  -- A
    { [0] = 0.0, 0.173, 0.251, 0.34, 0.419, 0.503, 0.586, 0.675, 0.749, 0.843, 0.921 },   -- S
    { [0] = 0.0, 0.178, 0.257, 0.335, 0.419, 0.503, 0.592, 0.675, 0.749, 0.843, 0.916 },  -- SS
    { [0] = 0.0, 0.162, 0.251, 0.335, 0.424, 0.508, 0.586, 0.67, 0.754, 0.843, 0.916 },   -- SSS
}

-- LETTER_IN keys (frames 0, 12, 14, 16, 18). Segment 0-12 is a Hermite ease (smoothstep), the rest is linear.
local KF = { 0, 12, 14, 16, 18 }
local KX = { -815, 0, -100, -50, 0 }
local KY = { 162, 0, 40, -6, 0 }
local KZ = { -2630, 0, -300, -150, 0 }
local KYAW_REST = { 0, 0, 23, 23, 0 }              -- B, S, SS, SSS
local KYAW = {                                      -- start value differs per rank; D and C return to 0 at f16
    [1] = { 33, 0, 23, 0, 0 }, [2] = { 90, 0, 23, 0, 0 }, [3] = KYAW_REST, [4] = { 30, 0, 23, 23, 0 },
    [5] = KYAW_REST, [6] = KYAW_REST, [7] = KYAW_REST,
}
local LETTER_IN_END = 18        -- frames
local FPS = 60

-- Images: registered by M.init with the image manager (images.lua, 0.2.2, 2026-12-16: all of them at startup cost ~1.9 GB
-- of VRAM) and loaded only while the main script wants their set (in a fight with the HUD on; since step 2 only the ranks
-- around the current one); until then, and after a free, the entries are nil. nil entries are skipped when drawn.
local IM = require("DevilHunterWilds.images")
local fill_img = {}    -- fill_img[rank][step 0..10]
local caut_img = {}    -- caut_img[rank][0|1]  (caution_f000, caution_f030)
local yaw_img = {}     -- yaw_img[rank][1..13]  (-30..+90 step 10)
local word_img = {}    -- word_img[rank]
local rankup_img = {}   -- rankup_img[rank][1..n]: the rank-up landing flipbook (effects/rankup_<R>_<NN>.png, 30 fps), counted by probing
local rankup_n = { 0, 0, 0, 0, 0, 0, 0 }
local single = {}           -- single.halo_pink = effects/halo_pink.png (optional)
local halo_pink_frames = {} -- effects/halo_pink_00.. (optional)
local halo_pink_n = 0       -- how many of them exist (an empty frame is a nil entry, so not #halo_pink_frames)
local halo_img = {}    -- halo_img[1..16]            effects (art\dmc5-hud\pieces\effects), drawn behind the letter
local burst_img = {}   -- burst_img[1..16]
local ov_img = {}      -- ov_img[rank][step 1..10][frame 0..7]  animated fill overlay (fill_anim), in the rank's set
local dis_img = {}     -- dis_img[rank][step 0..11]            caution dissolve (shards)
local streak_img = {}  -- streak_img[rank]: its word streak (one slot per rank, so each rank's set owns its own slot; the
                       -- ranks sharing a streak share the handle through images.lua's cache)
local STREAK_FILE = { "streak_blue", "streak_blue", "streak_blue", "streak_blue", "streak_gold", "streak_gold_slant",
                      "streak_gold_slant" }   -- rank -> file (as STREAK_OF below: blue D..A, gold S, slanted SS SSS)
local CONTOUR_OF = { 0, 1, 1, 1, 2, 3, 3 }   -- rank -> live contour set (D has none; C B A blue; S yellow; SS SSS orange)
-- 0.2.2 step 2 (2026-12-16): the rank art is one set per rank (all ranks at once held ~830 images in a fight), so the
-- main script can keep only the ranks around the current one. Set names per rank (built once: no strings per frame);
-- the main script's image_wants uses the same names.
local SET_R, SET_DIS, SET_RANKUP = {}, {}, {}
for r = 1, 7 do SET_R[r], SET_DIS[r], SET_RANKUP[r] = "style_r" .. r, "style_dis_r" .. r, "style_rankup_r" .. r end

local alpha_ok = true  -- d2d.image takes a 6th alpha argument (probed on first use, falls back if not)
local flash_ok = true  -- d2d.fill_circle works
local circle_ok = true -- d2d.circle works (the salmon halo ring of the caution look)

M.now_s = 0                                    -- clock of the current draw (read by the caution pulse)
local floor, sin, cos, min, max =math.floor, math.sin, math.cos, math.min, math.max

-- The optional flipbooks' lengths follow what loaded (images.lua's put): frame table -> rank (rank-up art) or "pink"
local COUNT_OF = {}
local function seq_put(tbl, k, im, present)
    local r = COUNT_OF[tbl]
    if r == nil then return end
    local n = r == "pink" and halo_pink_n or rankup_n[r]
    if present then
        if k > n then n = k end
    elseif k <= n then
        n = k - 1                                      -- freed (or gone): the flipbook ends before this frame
    end
    if r == "pink" then halo_pink_n = n else rankup_n[r] = n end
end

-- Registers the image sets with the image manager (call from d2d.register's init; a device reset calls it again). Loads
-- nothing itself (0.2.2). Per rank r (0.2.2 step 2): "style_r<r>" = its letters (fill steps, caution), yaw flipbook,
-- word, streak and fill_anim, the letters first (a rank still loading shows its letter soonest); "style_dis_r<r>" = its
-- caution dissolve; "style_rankup_r<r>" = its rank-up landing art (only A..SSS have any on disk: the other chains end at
-- their first frame). Shared: "style_fx" = halo and burst; "style_halo_pink" = the caution halo art.
function M.init()
    COUNT_OF = {}
    local fmt = string.format
    for r = 1, 7 do
        local n = NAMES[r]
        fill_img[r], caut_img[r], yaw_img[r], dis_img[r], ov_img[r] = {}, {}, {}, {}, {}
        IM.set_slots(SET_R[r], function(add)
            for s = 0, 10 do add(fill_img[r], s, IMG_DIR .. fmt(LETTER_DIR .. "letter_%s_f%03d.png", n, s * 10)) end
            add(caut_img[r], 0, IMG_DIR .. fmt(LETTER_DIR .. "letter_%s_caution_f000.png", n))
            add(caut_img[r], 1, IMG_DIR .. fmt(LETTER_DIR .. "letter_%s_caution_f030.png", n))
            for i = 1, 13 do
                add(yaw_img[r], i, IMG_DIR .. fmt("flipbooks/yaw/letter_%s_yaw_%+04d.png", n, (i - 1) * 10 - 30))
            end
            add(word_img, r, IMG_DIR .. fmt("words/word_%s.png", n))
            add(streak_img, r, IMG_DIR .. "words/" .. STREAK_FILE[r] .. ".png")
            for st = 1, 10 do
                ov_img[r][st] = {}
                for f = 0, 7 do add(ov_img[r][st], f, IMG_DIR .. fmt("fill_anim/%s_f%03d_%02d.png", n, st * 10, f)) end
            end
        end)
        IM.set_slots(SET_DIS[r], function(add)
            for i = 0, 11 do add(dis_img[r], i, IMG_DIR .. fmt(LETTER_DIR .. "letter_%s_dissolve_%02d.png", n, i)) end
        end)
        IM.set_slots(SET_RANKUP[r], function(add)   -- as many consecutive frames as exist (none = no effect)
            rankup_img[r], rankup_n[r] = {}, 0
            COUNT_OF[rankup_img[r]] = r
            for i = 0, 119 do
                add(rankup_img[r], i + 1, IMG_DIR .. fmt("effects/rankup_%s_%02d.png", n, i), "rankup_" .. r)
            end
        end, seq_put)
    end
    IM.set_slots("style_fx", function(add)
        for i = 1, 16 do
            add(halo_img, i, IMG_DIR .. fmt("effects/halo_pulse_%02d.png", i - 1))
            add(burst_img, i, IMG_DIR .. fmt("effects/burst_fire_%02d.png", i - 1))
        end
    end)
    IM.set_slots("style_halo_pink", function(add)
        halo_pink_frames, halo_pink_n = {}, 0
        COUNT_OF[halo_pink_frames] = "pink"
        add(single, "halo_pink", IMG_DIR .. "effects/halo_pink.png", "pink")
        for i = 0, 15 do                               -- optional pulse frames, as many as the art provides
            add(halo_pink_frames, i + 1, IMG_DIR .. fmt("effects/halo_pink_%02d.png", i), "pink_frames")
        end
    end, seq_put)
end


-- ---------------------------------------------------------------- live contours (drawn with d2d.line every frame)
-- Recipe from art\dmc5-hud\layout.json effects.analyser_drive / work\effects_recipe.json: each set has N rings; ring k
-- has phase p = frac(t * 0.8 + k/N), swells outward (R = base * (0.5 + 0.95 p + 0.12 k/N)), fades in over p 0..0.18 and out
-- over 0.7..1, and its radius wobbles with 4 harmonics (j = 2..5) plus a lobe to the left (the teardrop). The centre is shifted
-- left by 0.24 R. Each ring is drawn twice: a wide faint stroke (glow) and a thin bright one.
-- Units: recipe radii are in px of the 288 px effect canvas; scaled by size / 288.
local SETS = {
    { n = 4, seg = 36, base = 37.5, rgb = (46 << 16) | (158 << 8) | 255,  rings = {
        { j = {2,3,4,5}, a = {0.0775,0.0412,0.0578,0.0462}, ph = {5.637,1.886,0.033,2.94}, m = {1,2,-1,2}, ba = 0.334, bp = 1.904 },
        { j = {2,3,4,5}, a = {0.0553,0.0563,0.0547,0.0279}, ph = {2.796,6.255,3.909,1.007}, m = {-1,1,-1,2}, ba = 0.263, bp = 3.849 },
        { j = {2,3,4,5}, a = {0.0421,0.0731,0.0443,0.0214}, ph = {3.235,3.954,3.122,1.209}, m = {2,-1,-1,-2}, ba = 0.31, bp = 4.348 },
        { j = {2,3,4,5}, a = {0.0622,0.0379,0.058,0.0413}, ph = {0.023,1.681,3.203,4.661}, m = {1,2,2,2}, ba = 0.412, bp = 0.575 },
    } },
    { n = 3, seg = 40, base = 67.5, rgb = (255 << 16) | (204 << 8) | 102, rings = {
        { j = {2,3,4,5}, a = {0.0775,0.0642,0.0435,0.0515}, ph = {5.475,0.372,2.03,2.384}, m = {1,-1,-2,-2}, ba = 0.427, bp = 6.15 },
        { j = {2,3,4,5}, a = {0.0839,0.0415,0.0374,0.0568}, ph = {4.009,2.767,2.529,1.351}, m = {1,1,2,-2}, ba = 0.34, bp = 4.221 },
        { j = {2,3,4,5}, a = {0.1017,0.0767,0.0648,0.0298}, ph = {4.161,5.937,3.58,5.83}, m = {1,-2,-1,-2}, ba = 0.304, bp = 3.47 },
    } },
    { n = 5, seg = 28, base = 67.5, rgb = (255 << 16) | (140 << 8) | 51,  rings = {
        { j = {2,3,4,5}, a = {0.1117,0.0578,0.0408,0.043}, ph = {4.031,2.582,0.239,3.441}, m = {1,1,2,2}, ba = 0.618, bp = 2.024 },
        { j = {2,3,4,5}, a = {0.0498,0.0437,0.0596,0.0583}, ph = {2.339,6.077,2.691,2.163}, m = {2,-2,-2,1}, ba = 0.592, bp = 3.709 },
        { j = {2,3,4,5}, a = {0.0736,0.0873,0.072,0.056}, ph = {3.262,0.949,0.033,0.859}, m = {1,2,1,2}, ba = 0.643, bp = 2.632 },
        { j = {2,3,4,5}, a = {0.049,0.0653,0.0402,0.0321}, ph = {3.949,4.561,1.247,2.174}, m = {-1,2,2,-1}, ba = 0.549, bp = 5.957 },
        { j = {2,3,4,5}, a = {0.0725,0.0615,0.0532,0.0534}, ph = {1.706,6.16,3.275,3.648}, m = {-2,2,2,2}, ba = 0.667, bp = 2.681 },
    } },
}

-- per-segment tables (cos / sin of the angle, sin / cos of its harmonics j = 2..5, the lobe's gaussian around the left)
for c = 1, 3 do
    local S = SETS[c]
    S.cos, S.sin, S.lobe, S.sj, S.cj, S.band, S.low, S.bfrac = {}, {}, {}, {}, {}, {}, {}, {}
    for j = 2, 5 do S.sj[j], S.cj[j] = {}, {} end
    for i = 0, S.seg - 1 do
        local th = i * 6.2831853 / S.seg
        S.cos[i], S.sin[i] = math.cos(th), math.sin(th)
        local d = (th - 3.14159265) / 0.6
        S.lobe[i] = math.exp(-d * d)
        for j = 2, 5 do S.sj[j][i], S.cj[j][i] = math.sin(j * th), math.cos(j * th) end
        -- audio: the 16 bands are spread symmetrically around the ring (left and right mirror each other): the angle 0 side
        -- is band 1 (lowest) and the left (pi) is band 16; low[i] is +1 for the lowest bands and -1 for the highest
        -- DMC5 spreads its 17 bands (17 == 1: the ring closes) once around the ring: band k sits at angle (k-1)/16 * 2 pi and the
        -- radius interpolates between neighbours. (Measured: dmc5-equalizer-watch.txt, band 1 == band 17 in every frame.)
        local t = i / S.seg * 16
        local b0 = floor(t)
        S.band[i], S.bfrac[i] = b0 + 1, t - b0                   -- band b0+1 and b0+2 (17 wraps to 1 through PB[17] = PB[1])
        local nb = t - b0 < 0.5 and b0 + 1 or b0 + 2
        if nb > 16 then nb = 1 end
        S.low[i] = 1 - 2 * (nb - 1) / 15
    end
end

local SPEC, LEVEL = nil, 0.0             -- view.spectrum (16 bands 0..1) and view.audio_level this draw; nil = hit-driven behaviour only
local SPEC_GAIN = 0.45                   -- radius added by a band value (DMC5 range, up to ~0.77)
local rank_kick = false                 -- a rank-up happened: spawn a ripple on the next draw (audio on)
local energy, energy_t = 0.0, 0.0        -- 0..1: jumps on a scoring hit / rank-up, decays with tau 0.2 s (gone in ~0.6 s)
local fx_stride, fx_glow = 1, true       -- detail: stride over the segments, and whether the glow pass is drawn
local line_ok = true
function M.probe_reset() alpha_ok, flash_ok, line_ok, circle_ok = true, true, true, true end   -- re-try the d2d features that were turned off
function M.energy() return energy end    -- (tests / tuning)
M.lines = 0                              -- line calls of the last frame (tests / budget)
local PX, PY, CH, SH = {}, {}, {}, {}    -- scratch (vertices, harmonic cos / sin of this frame)
local TWO_PI = 6.2831853

-- ---- DMC5's audio character (docs\dmc5-equalizer-watch.txt, tools\eq_analyse.py): bloom_input[1..17] are a -48..0 dB map that sits at
-- 0.20-0.77 in battle music (mean 0.48, std ~0.08); 12 of the 16 bands change on EVERY frame (mean |change| 0.067, near white noise,
-- lag-1 autocorrelation 0.4-0.5), bands 1, 8 and 14 hold for ~5 frames at 233 fps (a new value every ~21 ms, mean |change| 0.007 per
-- frame); band 17 == band 1. Our spectrum is peak-normalised 0..1 and smoothed (30 ms attack / 250 ms release), so it is remapped to
-- DMC5's range (x 0.77) and given the same per-frame jitter, scaled with the level so silence stays still.
local PB = {}                              -- processed bands 1..17 (PB[17] = PB[1])
for i = 1, 17 do PB[i] = 0.0 end
local SLOWB = { [1] = true, [8] = true, [14] = true }
local JF = {}                              -- held jitter of the slow bands
for i = 1, 16 do JF[i] = 0.0 end
local DMC_PEAK, FAST_JIT, SLOW_JIT, SLOW_PERIOD = 0.77, 0.10, 0.075, 0.021
local jit_next = 0.0
local random = math.random
local function process_bands(sp, now)
    local slow_tick = now >= jit_next
    if slow_tick then jit_next = now + SLOW_PERIOD end
    for b = 1, 16 do
        local x = sp[b]
        if type(x) ~= "number" then x = 0.0 elseif x < 0 then x = 0.0 elseif x > 1 then x = 1.0 end
        local amp = x >= 0.5 and 1.0 or x * 2          -- jitter fades out with the level
        local j
        if SLOWB[b] then
            if slow_tick then JF[b] = random() * 2 - 1 end
            j = JF[b] * SLOW_JIT * amp
        else
            j = (random() * 2 - 1) * FAST_JIT * amp
        end
        local v = x * DMC_PEAK + j
        PB[b] = v < 0 and 0.0 or (v > 1 and 1.0 or v)
    end
    PB[17] = PB[1]
end
function M.bands() return PB end           -- (tests)

-- ---- the wavy distortion (dist_input[1..8]): each slot is a ripple that starts at 0.1 and approaches 1.0 smoothly
-- (v += (1 - v) * 0.03 per frame at ~240 fps = a rate of ~7 / s, 0.1 -> 0.99 in ~0.65 s), then resets to 0 and may be reused; up to
-- 7 run at once. A ripple crossing a ring flares its wobble. Spawned on audio onsets, hits and rank-ups (only when audio is on).
local RV = {}
for i = 1, 8 do RV[i] = 0.0 end
local RIP_RATE = 7.2
local lv_avg, last_spawn = 0.0, -1e9
local function spawn_ripple(now)
    for i = 1, 7 do
        if RV[i] == 0.0 then RV[i] = 0.1; last_spawn = now return end
    end
end
local function update_ripples(dt, now, kick)
    local k = 1 - math.exp(-RIP_RATE * dt)
    for i = 1, 8 do
        local v = RV[i]
        if v > 0 then
            v = v + (1 - v) * k
            RV[i] = v >= 0.999 and 0.0 or v
        end
    end
    lv_avg = lv_avg + (LEVEL - lv_avg) * (1 - math.exp(-2 * dt))      -- slow average: an onset is a jump above it
    if (LEVEL > lv_avg * 1.2 + 0.04 or kick) and now - last_spawn > 0.12 then spawn_ripple(now) end
end
function M.ripples() return RV end         -- (tests)

local function smooth(x)
    if x <= 0 then return 0 elseif x >= 1 then return 1 end
    return x * x * (3 - 2 * x)
end

local function contours_inner(c, cx, cy, size, a, now)
    local S = SETS[c]
    local sc = size / 288
    local nr, stride = S.n, fx_stride
    local n = S.seg // stride
    local e = energy
    local ampm = 0.8 + 1.2 * e
    local rbase = S.base * sc * (1 + 0.15 * e)
    local th_b = 1.7 * sc; if th_b < 1 then th_b = 1 end
    local th_g = 5 * sc;   if th_g < 2 then th_g = 2 end
    local sp, lv = SPEC, LEVEL
    if sp then                                    -- the game's audio: a little more wobble, size and line weight with the level
        ampm = ampm + 0.3 * lv
        rbase = rbase * (1 + 0.1 * lv)
        th_b, th_g = th_b * (1 + 0.6 * lv), th_g * (1 + 0.6 * lv)
    end
    local rgb, cs, sn, lobe, sj, cj, band, low, bfrac = S.rgb, S.cos, S.sin, S.lobe, S.sj, S.cj, S.band, S.low, S.bfrac
    local lines = 0
    for k = 1, nr do
        local p = (now * 0.8 + (k - 1) / nr) % 1
        local al = smooth(p / 0.18) * (1 - smooth((p - 0.7) / 0.3)) * a
        if sp then al = al * (0.7 + 0.3 * lv) end
        if al > 0.02 then
            local R = S.rings[k]
            local rk = rbase * (0.5 + 0.95 * p + 0.12 * (k - 1) / nr)
            for h = 1, 4 do
                local psi = R.ph[h] + TWO_PI * R.m[h] * now
                CH[h], SH[h] = math.cos(psi), math.sin(psi)
            end
            local lb = math.sin(now * 2.2 + R.bp)               -- the lobe comes and goes: a teardrop to the left
            lb = lb > 0 and lb * lb * R.ba * (0.4 + 0.6 * e) or 0
            local shift = 0.24 * rk
            local pf = (p * 2 - 1) * 0.6          -- outer rings (large p) follow the low bands, inner rings the high ones
            local ampk = ampm
            if sp then                            -- ripples (dist_input): a ripple at progress u flares the ring whose phase p it reaches
                for ri = 1, 8 do
                    local rv = RV[ri]
                    if rv > 0 then
                        local u = (rv - 0.1) / 0.9
                        local dd = (u - p) / 0.3
                        ampk = ampk + 1.4 * math.exp(-dd * dd) * (1 - 0.5 * u)
                    end
                end
            end
            for i = 0, n - 1 do
                local idx = i * stride
                local f = 1
                for h = 1, 4 do
                    local j = R.j[h]
                    f = f + ampk * R.a[h] * (sj[j][idx] * CH[h] + cj[j][idx] * SH[h])
                end
                if sp then
                    local b0 = band[idx]
                    local bl = PB[b0]
                    f = f + SPEC_GAIN * (bl + (PB[b0 + 1] - bl) * bfrac[idx]) * (1 + low[idx] * pf)
                end
                f = (f + lb * lobe[idx]) * rk
                PX[i], PY[i] = cx - shift + f * cs[idx], cy + f * sn[idx]
            end
            PX[n], PY[n] = PX[0], PY[0]
            if fx_glow then
                local col = (floor(al * 0.35 * 255) << 24) | rgb
                for i = 0, n - 1 do d2d.line(PX[i], PY[i], PX[i + 1], PY[i + 1], th_g, col) end
                lines = lines + n
            end
            local col = (floor(al * 255) << 24) | rgb
            for i = 0, n - 1 do d2d.line(PX[i], PY[i], PX[i + 1], PY[i + 1], th_b, col) end
            lines = lines + n
        end
    end
    M.lines = M.lines + lines
end

-- Guarded: a failing d2d.line (wrong signature in some build) turns the live contours off, the rest keeps drawing.
local function contours(c, cx, cy, size, a, now)
    if not line_ok then return end
    if not pcall(contours_inner, c, cx, cy, size, a, now) then line_ok = false end
end

-- ---------------------------------------------------------------- animation state
local cur, t_in, last_v = 0, 0, 0       -- shown rank, when its block started, its last fill (kept for the fade-out)
local old, old_t0, old_v = 0, 0, 0      -- previous block fading out (FADE_OUT 6 frames; only for a drop without a known cause)
local out, out_t0, out_v = 0, 0, 0      -- block leaving to "none" (WORD_OUT 18 frames)
local rankup_t0, rankup_rank = -1e9, 0   -- start of the rank-up landing flipbook, and its rank
local halo_t0, burst_t0 = -1e9, -1e9    -- start times of the one-shot effects (may be in the future: f12 of a landing)
local halo_pink = false                 -- the current halo pulse is the salmon ring of the caution look, not the white image
local next_pulse, last_hit = 0, nil     -- periodic halo timer; last view.hit_seq seen
local HALO_FRAMES, HALO_FPS, BURST_FPS, CONTOUR_FPS = 16, 30, 30, 24
local PULSE_EVERY = 1.6                 -- s between halo pulses when the view carries no hit counter
local PINK_ON = false   -- the salmon caution halo (DMC5's warning pulse); off by default: the user found it distracting (2026-12-09)
-- Rank-up landing art (effects/rankup_<R>_<NN>.png): 30 fps, a 1.6 mesh unit canvas centred on the letter (the other effects use 0.72),
-- played once when a rank-up lands (f12 of LETTER_IN) plus RANKUP_DELAY. Behind the letter by default; flip RANKUP_FRONT once the
-- art says it draws in front (layout.json rankup).
local RANKUP_CANVAS = 1.6 / 0.72
-- S / SS / SSS fire drawn smaller: in game it spread to ~3x the letter's height, DMC5's is ~1.7x (the user, 2026-12-09)
local RANKUP_FIRE_SCALE = 0.75
local RANKUP_AT, RANKUP_DELAY, RANKUP_FPS = 12 / 60, 0.05, 30   -- delay from layout.json rankup (DMC5: ~0.05 s after rest)
local RANKUP_FRONT = false
local PULSE_CAUTION = 0.5               -- ... and while in the caution look (salmon ring)

-- How the current block came in (art layout.json decay_observed / hit_drop):
--   0 = LETTER_IN flight (rank up, or a drop of unknown cause), 1 = decay drop (gap, then a ghost fade-in in place),
--   2 = hit drop (instant cut, 6 frame alpha ramp in place).
local entry, l_t0, ready_t = 0, 0, 0    -- entry kind, when the letter starts to appear, when its entry is over
local word_base, word_fixed = 0, nil    -- the word starts at word_base + (word_fixed or cfg word_delay)
local word_done = false                 -- the word has reached its rest position (the streak fired)
local streak_t0, streak_rank = -1e9, 0
-- decay: gap between the drop (the dissolve ends here, its last two steps are nearly empty) and the next letter, S and above / below S,
-- and the ghost fade-in. DMC5 measured (fill_decay.mp4): old letter gone -> next letter 0.4 s / 0.7 s; the dissolve's near-empty tail
-- (~0.1 s) is already part of that, so the gaps start from the drop slightly shorter. The letter reaches full alpha in 0.15 s.
local GAP_HIGH, GAP_LOW, GHOST = 0.3, 0.55, 0.15
local HK = { [0] = 0.0, 0.35, 0.5, 0.7, 0.85, 0.95, 1.0 }  -- hit drop alpha keys at 60 fps frames 0..6
local HIT_WORD_DELAY = 0.38
local dcause, dcause_t = nil, -1e9      -- cause of the last rank_down event, and when it arrived

function M.reset()
    cur, old, out, last_v = 0, 0, 0, 0
    halo_t0, burst_t0, streak_t0, rankup_t0 = -1e9, -1e9, -1e9, -1e9
end

-- True while something is on screen (a rank is shown or an exit animation runs).
function M.busy() return cur > 0 or old > 0 or out > 0 end

local TESTING = false                   -- the HUD test forces one rank: no landing effects on its first draw
-- 0.2.2 step 2 (2026-12-16): a rank's landing art counts only once its set has fully loaded (it is preloaded for the next
-- rank, but a fast climb can land before it is done): a flipbook cut short by frames still loading would look broken, so
-- until then the landing plays as without the art (the burst at S and above).
local function rankup_count(r) return IM.ready(SET_RANKUP[r]) and rankup_n[r] or 0 end
local function change(to, now, cause)
    local was = cur
    rankup_t0 = -1e9                           -- any rank change cancels a landing flipbook still playing
    word_done = false
    if cause ~= nil then                        -- a drop whose cause the core told us
        old, out = 0, 0
        if to == 0 or cause == "cart" or cause == "reset" then
            cur = 0                             -- D hit / decayed / cart / quest end: nothing is left on screen
            return
        end
        cur, t_in, streak_t0 = to, now, -1e9
        if cause == "decay" then
            entry = 1
            l_t0 = now + (was >= 5 and GAP_HIGH or GAP_LOW)
            ready_t = l_t0 + GHOST
            word_base, word_fixed = ready_t, nil
            halo_t0 = l_t0
        else                                    -- "hit"
            entry = 2
            l_t0, ready_t = now, now + 0.1
            word_base, word_fixed = now, HIT_WORD_DELAY
            halo_t0 = now + 14 / FPS            -- ~8 frames after the letter is fully in
        end
        halo_pink = PINK_ON
        if not PINK_ON then halo_t0 = -1e9 end  -- no white pulse in its place either
        burst_t0 = -1e9                         -- no landing burst when dropping
        next_pulse = ready_t + PULSE_CAUTION
        return
    end
    if cur > 0 then
        if to > 0 then
            old, old_t0, old_v = cur, now, last_v      -- rank up or down: old block fades, new one flies in
        else
            out, out_t0, out_v = cur, now, last_v      -- to none: WORD_OUT
        end
    end
    if to > 0 then out = 0 end
    cur, t_in, streak_t0 = to, now, -1e9
    entry, l_t0, ready_t = 0, now, now + 18 / FPS
    word_base, word_fixed = now + 12 / FPS, nil
    if to > 0 then
        halo_pink = false
        if to > was then halo_t0 = now + 12 / FPS; energy = 1; rank_kick = true end             -- beat flash when the new letter lands (f12)
        local rn = rankup_count(to)
        if to >= 5 and rn == 0 then burst_t0 = now + 12 / FPS end   -- S or higher: landing burst at f12 (unless the new art replaces it)
        if to > was and rn > 0 and not TESTING then rankup_t0, rankup_rank = now + RANKUP_AT + RANKUP_DELAY, to end
        next_pulse = now + 12 / FPS + PULSE_EVERY
    end
end

-- ---------------------------------------------------------------- drawing helpers
local sw, sh, ax, ay, pxu = 1920, 1080, 0, 0, 1     -- screen size, anchor px, px per GUI unit (set per draw)
local K, CAM_D, SWAY_SQUASH, WORD_DELAY, WORD_DY = 56, 4400, true, 1.0, 175
local FX_ON = true

-- (cx, cy, w, h) = the centre and size of the image's ORIGINAL canvas; a cropped image (0.2.2 step 4, img_crop.lua) is
-- drawn at its own part of that canvas (IM.place), so it looks exactly as the full canvas did.
local place = IM.place
local function image(im, cx, cy, w, h, a)
    if a <= 0.003 then return end
    local x, y = cx - w * 0.5, cy - h * 0.5
    x, y, w, h = place(im, x, y, w, h)
    if a >= 0.997 then
        d2d.image(im, x, y, w, h)
    elseif alpha_ok then
        -- d2d's opacity looks too strong at low values (seen in game 2026-12-09, SDR output: 0.1 looked ~35 %, 0.3
        -- ~60 %), so square it to make fades look as the art's keys intend. Values above 1 overbrighten: never pass them.
        if not pcall(d2d.image, im, x, y, w, h, a * a) then
            alpha_ok = false
            d2d.image(im, x, y, w, h)
        end
    else
        d2d.image(im, x, y, w, h)
    end
end

-- Letter of rank r at GUI offset (gx, gy) from the anchor (plus the rank's own offset); size multiplier m
-- (flight perspective); fill v 0..1; alpha a; yaw in degrees; caution 0..1 or nil.
-- `squash` fakes a yaw by narrowing the fill image (keeps the gauge visible); otherwise the yaw strip frame is used.
local CL = nil          -- seconds left of the caution countdown for this draw (view.caution_left), nil when not counting
local OV_PERIOD = 2.0     -- fill_anim loop: 8 frames over 2.0 s
local function letter(r, gx, gy, m, v, a, yaw, caution, squash)
    local P = LAY[r]
    local size = LETTER_CANVAS * K * (7 + 2 * v) * P.panel * pxu * m
    local cx, cy = ax + (P.x + gx) * pxu, ay + (P.y + gy) * pxu
    local w = size
    if caution and CL and CL <= 1.25 then
        -- caution dissolve: shards vanish until the letter is gone exactly when the rank drops (time based, not the countdown length)
        local q = (1 - (CL > 0 and CL or 0) / 1.25) * 11
        if q > 11 then q = 11 end
        local i = floor(q)
        local fr = q - i
        if yaw ~= 0 then w = size * max(0.12, cos(yaw * 0.0174533)) end
        local lo = dis_img[r][i]
        if i >= 11 then
            if lo then image(lo, cx, cy, w, size, a) end
        else
            if lo then image(lo, cx, cy, w, size, a * (1 - fr)) end
            local hi = dis_img[r][i + 1]
            if hi then image(hi, cx, cy, w, size, a * fr) end
        end
        return
    end
    if caution then
        -- DMC5's caution letter is steady and fully opaque (only the halo pulses): no alpha flicker here
        local im = caut_img[r][v < 0.15 and 0 or 1]
        if im then
            if yaw ~= 0 then w = size * max(0.12, cos(yaw * 0.0174533)) end
            image(im, cx, cy, w, size, a)
        end
        return
    end
    local ya = yaw < 0 and -yaw or yaw
    if ya >= 5 and not squash then
        local i = floor((min(90, max(-30, yaw)) + 30) / 10 + 0.5) + 1
        local im = yaw_img[r][i]
        if im then image(im, cx, cy, size, size, a) return end
    end
    if ya > 0 then w = size * max(0.12, cos(yaw * 0.0174533)) end
    local hgt = v <= 0.5 and v or 0.5 + (v - 0.5) * 0.8          -- DMC5's visible height for this gauge
    local HT = FILL_H[r]
    local lo = 10                                              -- a full gauge shows f100 (its height is within 0.01 of DMC5's 0.9)
    if v < 0.999 then
        for j = 0, 9 do
            if hgt < HT[j + 1] then lo = j break end
        end
    end
    local fr = 0.0
    if lo < 10 then fr = (hgt - HT[lo]) / (HT[lo + 1] - HT[lo]) end
    if fr < 0 then fr = 0.0 end
    local im = fill_img[r][lo]
    if im then image(im, cx, cy, w, size, a) end
    if fr > 0.02 and lo < 10 then            -- cross-fade the next step over the nearest one
        im = fill_img[r][lo + 1]
        if im then image(im, cx, cy, w, size, a * fr) end
    end
    -- animated flame overlay on the filled part: step = nearest 10 percent at or below the gauge, the 8 frames advance by
    -- time (4 fps) and cross-fade so the flow is smooth at any frame rate. Not at fill 0, not on yaw-strip frames.
    local st = lo                            -- the step pair's lower step (same pair as the letter)
    if st >= 1 then
        local tf = (M.now_s % OV_PERIOD) / OV_PERIOD * 8
        local f0 = floor(tf)
        local ff = tf - f0
        local set = ov_img[r][st]
        local o0 = set[f0]
        local o1 = set[(f0 + 1) % 8]
        if o0 then image(o0, cx, cy, w, size, a * (1 - ff)) end
        if o1 then image(o1, cx, cy, w, size, a * ff) end
    end
end

-- Word of rank r: x from the layout, y a fixed distance under the letter centre (live captures: ~175 px at 1440p,
-- cfg.word_dy), slid right by dx GUI units.
local function word(r, dx, a)
    local im = word_img[r]
    if not im or a <= 0.003 then return end
    local P = LAY[r]
    image(im, ax + (P.wx + dx) * pxu, ay + P.y * pxu + WORD_DY * 0.75 * pxu, P.ww * P.ws * pxu, P.wh * P.ws * pxu, a)
end

-- Effects behind the letter, centred on it and scaled with it (their canvas is 0.72 mesh units, the letter's 0.44).
-- One-shots (halo, burst) end by themselves; a missing image just skips that effect.
local HALO_ALPHA, HALO_SCALE = 0.6, 0.85
-- burst_fire and halo_pink are framed on a 1.04-unit canvas (416 px), the other effects on 0.72 (288 px): scale them up
local WIDE = 1.04 / 0.72
local pink_ring                         -- (defined below, used by effects)

-- A 16-frame flipbook played by elapsed time at its own fps, cross-fading the two neighbouring frames so it stays smooth
-- at the game's frame rate. The upper frame fades in over the lower one; the last frame fades out.
local function oneshot(imgs, el, fps, cx, cy, size, a, n)
    n = n or 16
    local fpos = el * fps
    if fpos < 0 or fpos >= n then return end
    local i = floor(fpos)
    local fr = fpos - i
    local lo, hi = imgs[i + 1], imgs[i + 2]
    if i < n - 1 then
        if lo then image(lo, cx, cy, size, size, a) end
        if hi then image(hi, cx, cy, size, size, a * fr) end
    elseif lo then
        image(lo, cx, cy, size, size, a * (1 - fr))
    end
end
-- The halo in the caution look is a salmon-pink ring, not the white image (the art has no pink variant, so it is drawn):
-- a ring that expands and fades over the halo's 16 frames at 30 fps, drawn twice (wide faint, thin bright).
local PINK = (255 << 16) | (122 << 8) | 110
-- art: effects/halo_pink.png (a thick soft salmon ring, one image) and, if the art provides them, halo_pink_00.png.. frames. With
-- frames they play like the white halo; with one image it expands and fades over the same 16 frames at 30 fps; with neither, the
-- d2d.circle ring below is the fallback.
local function pink_image(cx, cy, size, el, a)
    local nf = halo_pink_n
    if nf > 0 then
        oneshot(halo_pink_frames, el, HALO_FPS, cx, cy, size * WIDE, a, nf)  -- radii are baked into the frames
        return true
    end
    local im = single.halo_pink
    if not im then return false end
    local p = el * HALO_FPS / HALO_FRAMES
    if p < 0 or p >= 1 then return true end
    local sz = size * WIDE * (0.6 + 0.5 * p)
    image(im, cx, cy, sz, sz, a * (1 - p))
    return true
end
local function pink_ring_inner(cx, cy, size, el, a)
    local p = el * HALO_FPS / HALO_FRAMES
    if p < 0 or p >= 1 then return end
    local al = (1 - p) * a * 0.9
    local rad = size * 0.5 * HALO_SCALE * (0.35 + 0.55 * p)
    local sc = size / 288
    d2d.circle(cx, cy, rad, 7 * sc + 2, (floor(al * 0.3 * 255) << 24) | PINK)
    d2d.circle(cx, cy, rad, 2.2 * sc + 1, (floor(al * 255) << 24) | PINK)
end
function pink_ring(cx, cy, size, el, a)
    if pink_image(cx, cy, size, el, a) then return end
    if not circle_ok then return end
    if not pcall(pink_ring_inner, cx, cy, size, el, a) then circle_ok = false end
end
-- The rank-up landing flipbook: frames cross-faded by elapsed time, centred on the letter, scaled with it.
local function rankup(r, v, now, a)
    local n = rankup_n[r]
    if n == 0 or rankup_rank ~= r then return end
    local P = LAY[r]
    local size = 0.72 * K * (7 + 2 * v) * P.panel * pxu * RANKUP_CANVAS
    if r >= 5 then size = size * RANKUP_FIRE_SCALE end
    oneshot(rankup_img[r], now - rankup_t0, RANKUP_FPS, ax + P.x * pxu, ay + P.y * pxu, size, a, n)
end
local function effects(r, v, now, a)
    local P = LAY[r]
    local size = 0.72 * K * (7 + 2 * v) * P.panel * pxu
    local cx, cy = ax + P.x * pxu, ay + P.y * pxu
    local c = CONTOUR_OF[r]
    if c > 0 then contours(c, cx, cy, size, a, now) end
    if halo_pink then
        pink_ring(cx, cy, size, now - halo_t0, a)
    else
        oneshot(halo_img, now - halo_t0, HALO_FPS, cx, cy, size * HALO_SCALE, HALO_ALPHA * a)
    end
    oneshot(burst_img, now - burst_t0, BURST_FPS, cx, cy, size * WIDE, 0.9 * a)
    if not RANKUP_FRONT then rankup(r, v, now, a) end
end

-- Piecewise value of a LETTER_IN key array at frame f (f < 18). Allocation-free.
local function key(arr, f, smooth)
    for i = 1, 4 do
        local f0, f1 = KF[i], KF[i + 1]
        if f < f1 then
            local u = (f - f0) / (f1 - f0)
            if smooth and i == 1 then u = u * u * (3 - 2 * u) end
            return arr[i] + (arr[i + 1] - arr[i]) * u
        end
    end
    return arr[5]
end

-- Idle sway: 400-frame loop, yaw 0, -a, 0, +a, 0 at frames 0/100/200/300/400.
local function sway(amp, seconds)
    local ph = (seconds * FPS % 400) * 0.01
    if ph < 1 then return -amp * ph
    elseif ph < 2 then return -amp * (2 - ph)
    elseif ph < 3 then return amp * (ph - 2) end
    return amp * (4 - ph)
end

-- Landing flash at LETTER_IN f12 (DMC5 uses a VFX burst; d2d has no additive blend, so a short soft disc behind the letter).
local function flash(r, f, m)
    if not flash_ok or f < 12 or f >= 18 then return end
    local p = (f - 12) / 6
    local P = LAY[r]
    local a = floor((1 - p) * P.flash_a * 255)
    if a <= 0 then return end
    local size = LETTER_CANVAS * K * 7 * P.panel * pxu
    local ok = pcall(d2d.fill_circle, ax + P.x * pxu, ay + P.y * pxu, size * (0.45 + 0.35 * p), (a << 24) | P.flash)
    if not ok then flash_ok = false end
end

-- A block at rest (used for the fading old block): letter + word.
local function block(r, v, a)
    letter(r, 0, 0, 1, v, a, 0, nil, true)
    word(r, 0, a)
end

-- Meters are hidden for now (concentration and Devil Trigger don't exist yet): nothing is drawn.
local function draw_meters(view) end
M.draw_meters = draw_meters

-- Word streak: a light line on the word's baseline that fires when the word reaches its rest position and shrinks away in
-- 0.2 s. Width and alpha keys measured from the video (layout.json word_streak); the streak is 1.35 x the word wide at its
-- longest, its left edge 6 percent of the word width left of the word. Blue for D..A, gold for S, slanted gold for SS and SSS.
local ST_T = { [0] = 0.0, 0.067, 0.133, 0.2 }
local ST_W = { [0] = 1.0, 0.7, 0.45, 0.0 }
local ST_A = { [0] = 1.0, 0.7, 0.35, 0.0 }
local STREAK_OF = { 1, 1, 1, 1, 2, 3, 3 }
local function streak(r, el)
    if el < 0 or el >= 0.2 then return end
    local i = 0
    while i < 2 and el >= ST_T[i + 1] do i = i + 1 end
    local u = (el - ST_T[i]) / (ST_T[i + 1] - ST_T[i])
    local sw_, sa = ST_W[i] + (ST_W[i + 1] - ST_W[i]) * u, ST_A[i] + (ST_A[i + 1] - ST_A[i]) * u
    local k = STREAK_OF[r]
    local im = streak_img[r]                 -- (0.2.2 step 2: one slot per rank, the same art as STREAK_OF[r])
    if not im then return end
    local P = LAY[r]
    local ww, wh = P.ww * P.ws * pxu, P.wh * P.ws * pxu
    local wcx, wcy = ax + P.wx * pxu, ay + P.y * pxu + WORD_DY * 0.75 * pxu
    local full = 1.35 * ww
    local h = full * (k == 3 and 96 or 48) / 384
    local width = full * sw_
    local left = wcx - ww * 0.5 - 0.06 * ww
    image(im, left + width * 0.5, wcy + wh * 0.5 - 3 * pxu, width, h, sa)
end

-- cfg: x (% of width), y (% of height), scale, k, cam_d, sway ("squash" | "yaw"), word_delay (s), word_dy, effects, fx_detail.
-- `now` in seconds (any monotonic clock). view: rank 0..7, fill, caution, caution_left (s, nil when not counting), visible,
-- hit_seq. events (optional, array with .n or #): rank_down events with their cause decide how a drop looks:
--   "decay": no flight; after the dissolve a gap (0.4 s S+, 0.7 s below), then the lower letter ghosts in place in the caution look;
--   "hit": instant cut, the lower letter ramps in over 6 frames in place; D hit / cart / reset cut to nothing.
-- A drop with no event keeps the generic fade + flight. Rank-ups always fly in.
function M.draw(view, now, cfg, events)
    TESTING = cfg.testing == true
    if events ~= nil then
        local n = events.n or #events
        for i = 1, n do
            local e = events[i]
            if e and e.type == "rank_down" then dcause, dcause_t = e.cause, now end
        end
    end
    local to = view.rank or 0
    if view.visible == false then to = 0 end
    if to < 0 or to > 7 then to = 0 end
    if to ~= cur then
        local cause = nil
        if to < cur and now - dcause_t < 0.25 then cause = dcause end
        change(to, now, cause)
        dcause = nil
    end
    if cur == 0 and old == 0 and out == 0 then return end

    local w, h = d2d.surface_size()
    sw, sh = w, h
    ax, ay = w * cfg.x * 0.01, h * cfg.y * 0.01
    pxu = h / 1080 * cfg.scale
    K, CAM_D, SWAY_SQUASH, WORD_DELAY, WORD_DY = cfg.k, cfg.cam_d, cfg.sway ~= "yaw", cfg.word_delay, cfg.word_dy
    M.now_s = now
    M.lines = 0
    FX_ON = cfg.effects ~= false
    PINK_ON = cfg.caution_halo == true
    local det = cfg.fx_detail or 1                       -- frame budget: 1 full, >= 0.5 half the segments, below that quarter
    fx_stride = det >= 0.99 and 1 or (det >= 0.5 and 2 or 4)
    fx_glow = det >= 0.75
    local dt = now - energy_t
    if dt > 0 then energy = energy * math.exp(-dt * 5) end    -- tau 0.2 s
    energy_t = now
    local hs = view.hit_seq
    local hit_new = false
    if hs ~= nil and hs ~= last_hit then
        if last_hit ~= nil then energy = energy + 0.6; if energy > 1 then energy = 1 end; hit_new = true end
        last_hit = hs
    end
    CL = view.caution_left
    local spv = view.spectrum
    if type(spv) == "table" then
        SPEC = spv
        local lv = view.audio_level or 0
        LEVEL = lv < 0 and 0 or (lv > 1 and 1 or lv)
        process_bands(spv, now)
        update_ripples(dt > 0 and (dt < 0.1 and dt or 0.1) or 0.0, now, hit_new or rank_kick)
        rank_kick = false
    else
        SPEC, LEVEL = nil, 0.0
    end

    -- previous block fading out
    if old > 0 then
        local f = (now - old_t0) * FPS
        if f >= 6 then old = 0 else block(old, old_v, 1 - f / 6) end
    end

    -- block leaving to none: letter holds 12 frames, then slides right and fades in 6; the word fades in 4
    if out > 0 then
        local f = (now - out_t0) * FPS
        if f >= 18 then
            out = 0
        else
            local e = f > 12 and (f - 12) / 6 or 0
            letter(out, 300 * e, 0, 1, out_v, 1 - e, 0, nil, true)
            word(out, 0, 1 - f / 4)
        end
    end

    if cur > 0 then
        local fill = view.fill or 0
        if fill < 0 then fill = 0 elseif fill > 1 then fill = 1 end
        last_v = fill
        local el = now - t_in
        local f = el * FPS
        local P = LAY[cur]
        local caution = view.caution
        -- a freshly dropped rank shows the caution look (dark, empty gauge) until the gauge fills or its countdown shows it
        if caution == nil and entry > 0 and fill < 0.05 and now - l_t0 < 2.0 then caution = 0 end
        local la, fxa, ready           -- letter alpha, effects alpha, entry over
        if entry == 0 then
            local blockA = f < 6 and f / 6 or 1                       -- FADE_IN
            la = blockA * (f < 3 and f / 3 or 1)
            fxa = f >= 12 and (f < 24 and (f - 12) / 12 or 1) or 0
            ready = f >= LETTER_IN_END
        elseif entry == 1 then                                       -- decay: hidden gap, then a ghost fade in place
            local u = (now - l_t0) / GHOST
            la = u <= 0 and 0 or (u >= 1 and 1 or 0.4 + 0.6 * u)   -- faint ghost first, full alpha at 0.15 s (alpha is squared on draw)
            fxa = 1                                                  -- contours keep running through the gap, new colour set
            ready = now >= ready_t
        else                                                         -- hit: alpha ramp over 6 frames
            local fp = f
            if fp >= 6 then la = 1 else
                local i = floor(fp)
                la = HK[i] + (HK[i + 1] - HK[i]) * (fp - i)
            end
            fxa = la
            ready = now >= ready_t
        end
        -- halo trigger: per scoring hit if the view carries a counter (hit_seq changes), else a periodic pulse; in the caution look
        -- the pulse is the salmon ring about every 0.5 s
        if ready then
            if caution ~= nil then
                if PINK_ON and now >= next_pulse then halo_t0, halo_pink, next_pulse = now, true, now + PULSE_CAUTION end
            elseif hs ~= nil then
                if hit_new and now - halo_t0 > 0.15 then halo_t0, halo_pink = now, false end
            elseif now >= next_pulse then
                halo_t0, halo_pink, next_pulse = now, false, now + PULSE_EVERY
            end
        end
        if FX_ON and fxa > 0 then effects(cur, fill, now, fxa) end
        local front_fx = FX_ON and RANKUP_FRONT
        if entry == 0 and f < LETTER_IN_END then                    -- LETTER_IN: 2D flight with perspective
            local z = key(KZ, f, true)
            local s = CAM_D / (CAM_D + z)
            flash(cur, f, s)
            letter(cur, key(KX, f, true) * s, key(KY, f, true) * s, s, fill, la, key(KYAW[cur], f, false), caution, false)
        else
            letter(cur, 0, 0, 1, fill, la, sway(P.amp, el - (entry == 0 and LETTER_IN_END / FPS or 0)), caution, SWAY_SQUASH)
        end
        if front_fx then rankup(cur, fill, now, 1.0) end            -- front layer option (RANKUP_FRONT)
        -- word: LETTER_TO_WORD after the letter has landed (slides in from +300 while fading in); then the streak
        local pw = ((now - word_base - (word_fixed or WORD_DELAY)) * FPS) / P.l2w
        if pw > 0 then
            if pw > 1 then pw = 1 end
            word(cur, 300 * (1 - pw), pw)
            if pw >= 1 then
                if not word_done then word_done, streak_t0, streak_rank = true, now, cur end
                if streak_rank == cur then streak(cur, now - streak_t0) end
            end
        end
    end
end

return M
