-- HUD front end: settings, clock, HUD test mode, error guard and the d2d registration. The drawing is in hud_dmc5.lua
-- (the only theme in B2).
--
-- Main script wiring (once, at load):   hud.register(function() return view, events, settings end)
-- or, if it registers d2d itself:        d2d.register(hud.init, function() hud.draw(view, events, settings) end)
--
-- Settings read (all optional; flat key `hud_<name>`, or a nested table `settings.hud.<name>`):
--   show (true)  x (90, % of screen width)  y (34, % of height)  scale (1.0 = 1080p layout scaled by screen height)
--   test (false | "cycle" | rank 0..7): ignores the core and shows a forced rank; "cycle" steps through every rank, 2 s each,
--        filling over each step, so rank-ups, the word, and the exit to none all play.   test_fill (0..1, forced rank)
--   test_caution (nil | 0..1, forced rank)
--   k (56: GUI units per mesh unit; letter ~210 px tall for D..A and ~263 px for S+ at fill 0.5 on 1440p)
--   cam_d (4400, flight camera distance: the landing starts ~2.5x rest size)
--   sway ("squash" | "yaw")   word_delay (1.0 s after the letter lands)   word_dy (175 px under the letter centre at 1440p)
--   effects (true): the live contours / rings, halo and fire burst behind the letter; false = off, the rest stays
--   fx_detail (1.0 full; >= 0.5 half the segments; < 0.75 no glow pass; < 0.5 a quarter): the frame budget for the contours
--   view.hit_seq (optional counter that changes on each scoring hit): fires the halo pulse; without it the halo pulses on
--   rank-ups and every 1.6 s
-- `events` (array with .n, as the main script passes it): rank_down events with their cause ("decay" | "hit" | "cart" | "reset")
-- choose how a drop looks (see hud_dmc5.lua M.draw). Otherwise the HUD follows view.rank changes, so a multi rank-up from one
-- tick just plays one flight. view.caution_left (seconds left of the caution countdown) drives the dissolve.
local theme = require("DevilHunterWilds.hud_dmc5")

local M = {}

local DEFAULTS = { show = true, x = 90, y = 34, scale = 1.0, test = false, test_fill = 0.5, test_caution = nil,
                   k = 56, cam_d = 4400, sway = "squash", word_delay = 1.0, word_dy = 175, effects = true, fx_detail = 1.0,
                   caution_halo = false }
local NAMES = { "show", "x", "y", "scale", "test", "test_fill", "test_caution", "k", "cam_d", "sway", "word_delay", "word_dy", "effects", "fx_detail", "caution_halo" }
local FLAT = {}
for i = 1, #NAMES do FLAT[NAMES[i]] = "hud_" .. NAMES[i] end

local cfg = { x = 90, y = 34, scale = 1.0, k = 56, cam_d = 4400, sway = "squash", word_delay = 1.0, word_dy = 175, effects = true, fx_detail = 1.0, caution_halo = false }  -- passed to the theme (reused)
local tview = { rank = 0, fill = 0, caution = nil, visible = true }                                       -- HUD test view (reused)

local disabled, errors = false, 0
local off_t, logged = nil, false   -- (0.2.5) when the drawing was switched off (math.huge = for good: no d2d, no init)
M.RETRY_S = 30.0
local clock_fn = nil

local function log_error(msg)
    if log and log.error then log.error("[DHW] " .. msg) end
end

-- Default clock: the game's up-time (seconds), falling back to os.clock outside the game / on failure.
local up_method
if sdk and sdk.find_type_definition then
    local ok, m = pcall(function()
        return sdk.find_type_definition("via.Application"):get_method("get_UpTimeSecond()")
    end)
    if ok then up_method = m end
end
local function now()
    if clock_fn then return clock_fn() end
    if up_method then
        local ok, t = pcall(up_method.call, up_method, nil)
        if ok and type(t) == "number" then return t end
    end
    return os.clock()
end
function M.set_clock(fn) clock_fn = fn end

local function get(s, name)
    local v
    if s then
        v = s[FLAT[name]]
        if v == nil then
            local h = s.hud
            if type(h) == "table" then v = h[name] end
        end
    end
    if v == nil then v = DEFAULTS[name] end
    return v
end

function M.init()
    if disabled and off_t == math.huge then return end
    local ok, loaded, missing = pcall(theme.init)
    if not ok then
        disabled, off_t = true, math.huge
        log_error("HUD image load failed, HUD disabled: " .. tostring(loaded))
    elseif missing and missing > 0 then
        log_error("HUD: " .. missing .. " image(s) missing under reframework\\images\\DevilHunterWilds\\dmc5 (loaded " .. loaded .. ")")
    end
end

local prev_test = false   -- the previous draw's test setting (see cfg.testing)
local function draw(view, events, settings)
    local t = now()
    if not get(settings, "show") then theme.reset() return end

    local test = get(settings, "test")
    if test then
        if test == "cycle" or test == true then
            local step = math.floor(t / 2) % 8
            tview.rank, tview.fill, tview.caution = step, (t % 2) / 2, nil
        else
            tview.rank, tview.fill, tview.caution = test, get(settings, "test_fill"), get(settings, "test_caution")
        end
        view, events = tview, nil
    end
    if not view then return end

    cfg.x, cfg.y, cfg.scale = get(settings, "x"), get(settings, "y"), get(settings, "scale")
    cfg.k, cfg.cam_d, cfg.sway, cfg.word_delay = get(settings, "k"), get(settings, "cam_d"), get(settings, "sway"), get(settings, "word_delay")
    cfg.word_dy = get(settings, "word_dy")
    cfg.effects, cfg.fx_detail = get(settings, "effects"), get(settings, "fx_detail")
    cfg.caution_halo = get(settings, "caution_halo")
    -- a forced rank plays no landing effect on the draw where the test starts (it would fire from nothing); rank changes
    -- inside the test (the main script's cycle forces a new number every 2 s) play normally, so the cycle previews them
    cfg.testing = type(test) == "number" and type(prev_test) ~= "number"
    prev_test = test
    theme.draw(view, t, cfg, events)
end

-- Guarded draw: a failing HUD never breaks the frame. 0.2.5: three errors in a row switch it off for RETRY_S (before,
-- three in a whole session switched it off for good); logged once per session.
function M.draw(view, events, settings)
    if disabled then
        if off_t == math.huge then return end
        local t = now()
        if t >= off_t and t - off_t < M.RETRY_S then return end
        disabled, errors = false, 2        -- one more error switches it off again
    end
    local ok, err = pcall(draw, view, events, settings)
    if ok then errors = 0; return end
    errors = errors + 1
    if errors >= 3 then
        disabled, off_t = true, now()
        if not logged then
            logged = true
            log_error("HUD draw failed 3 times in a row, tried again every " .. M.RETRY_S .. " s: " .. tostring(err))
        end
    end
end

-- (0.2.5) for the menu: why the style rank isn't drawn, or nil
function M.problem()
    if not disabled then return nil end
    if off_t == math.huge then return "The style rank could not start (see the REFramework log)." end
    return "The style rank stopped after an error and is tried again every 30 seconds (see the REFramework log)."
end

-- Registers with the d2d plugin. provider() returns view, events, settings (called every draw, no allocation needed).
function M.register(provider)
    if not (d2d and d2d.register) then
        log_error("d2d plugin not available, HUD disabled")
        disabled, off_t = true, math.huge
        return false
    end
    d2d.register(M.init, function()
        if disabled then return end
        local view, events, settings = provider()
        M.draw(view, events, settings)
    end)
    return true
end

function M.reenable() disabled, errors, off_t, logged = false, 0, nil, false end
M.theme = theme
return M
