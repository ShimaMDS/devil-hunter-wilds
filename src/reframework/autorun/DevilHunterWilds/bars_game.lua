-- DMC5-style bars: all engine access (docs\spec-b3-bars.md section 6; every call is in docs\game-facts.md, "Health,
-- stamina and their HUD"). Keep this file small: the logic is in bars_model.lua, which is tested; this one can only be
-- checked in game. Every call is pcall'd; repeated failure disables the feature (M.failed) and logs once.
--
--   M.read(inp, hunter, addr)      fills inp.ok / hp / red / max / max_nom / st / st_max / tough / tough_max
--   M.panels(inp, hide)            once per frame: fills inp.heat / cold / danger / game_shows from Wilds' own HUD panels;
--                                  with hide = true also hides Wilds' health and stamina bars (the buff icons stay)
--   M.restore()                    puts Wilds' bars back (setting off, script reset, error)
local M = {}

M.failed = false
M.hidden = false          -- we have hidden Wilds' bars and not yet restored them
M.err = ""

local FAIL_MAX = 60       -- consecutive read exceptions before the feature disables itself
-- 2026-12-16 (0.2.1): the scene check / re-resolve / retry intervals are in seconds (they were counted in M.panels calls,
-- which come from several callers at different rates: bars_frame every frame, boss_frame, dt_game_shows every 0.2 s).
-- 1/6 s, 5 s and 1 s are the old 10, 300 and 60 calls at 60 fps. HIDE_EVERY stays a call count (hide logic unchanged).
local HIDE_EVERY, SCENE_EVERY_S, RESOLVE_EVERY_S, RETRY_EVERY_S = 60, 1.0 / 6.0, 5.0, 1.0
M.clock = os.clock   -- seconds; replaceable (tests)
local KEEP = "PNL_StateIcons"      -- the buff icons: never hidden

local function elog(msg) if log and log.error then log.error("[DHW] " .. msg) end end
local warned = {}
local function warn_once(key, msg)
    if warned[key] then return end
    warned[key] = true
    M.err = msg
    elog(msg)
end

-- ---------------------------------------------------------------- hunter values
local fails = 0
local hc = { addr = nil, hh = nil, hm = nil, hs = nil }

local function num(x) return tonumber(x) end

local function read_inner(inp, hunter, addr)
    if hc.addr ~= addr or not hc.hh then
        local hh = hunter:call("get_HunterHealth")
        local hm = hh and hh:call("get_HealthMgr")
        local hs = hunter:call("get_HunterStamina")
        if not (hh and hm and hs) then hc.addr = nil; return false end
        hc.addr, hc.hh, hc.hm, hc.hs = addr, hh, hm, hs
    end
    local hh, hm, hs = hc.hh, hc.hm, hc.hs
    local hp, mx = num(hm:call("get_Health")), num(hm:call("get_MaxHealth"))
    local red = num(hh:call("get_RedHealth"))
    local lost = num(hh:get_field("_BadCondMaxHealthReduce")) or 0.0
    local st, smax = num(hs:call("get_Stamina")), num(hs:call("get_MaxStamina"))
    local tough, tmax = num(hs:call("get_StaminaTough")), num(hs:call("get_MaxStaminaTough"))
    if not (hp and mx and st and smax) or mx <= 0 or smax <= 0 then return false end
    inp.hp, inp.red, inp.max, inp.max_nom = hp, red or hp, mx, mx + lost
    inp.st, inp.st_max, inp.tough, inp.tough_max = st, smax, tough or 0.0, tmax or 0.0
    return true
end

function M.read(inp, hunter, addr)
    if M.failed or hunter == nil then inp.ok = false; return false end
    local ok, res = pcall(read_inner, inp, hunter, addr)
    if ok and res then fails = 0; inp.ok = true; return true end
    inp.ok = false
    if not ok then
        hc.addr = nil
        fails = fails + 1
        if fails >= FAIL_MAX then
            M.failed = true
            warn_once("read", "bars: reading health / stamina failed " .. FAIL_MAX .. " frames in a row, bars off: " .. tostring(res))
        end
    else
        hc.addr = nil   -- values missing (a cart, a loading screen): look the objects up again next frame
    end
    return false
end

-- ---------------------------------------------------------------- Wilds' own panels
local SM, SMT, GUI_T
local frame_n = 0
local scene_addr = nil
local next_resolve, next_check = -math.huge, -math.huge   -- seconds (M.clock)
-- per bar: root / all / scale / pat (controls), hide = { the PNL_Pat00 children we force invisible }, n
local P = { h = nil, s = nil, heat = nil, cold = nil, danger = nil, hgauge = nil }

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function child_named(ctrl, name)
    local c = ctrl and ctrl:call("get_Child")
    while c do
        if c:call("get_Name") == name then return c end
        c = c:call("get_Next")
    end
    return nil
end

-- follows a list of names down from a control; nil if any is missing
local function descend(ctrl, ...)
    for i = 1, select("#", ...) do
        if not ctrl then return nil end
        ctrl = child_named(ctrl, (select(i, ...)))
    end
    return ctrl
end

local function find_bar(scene, go_name)
    local go = scene:call("findGameObject(System.String)", go_name)
    local gui = go and go:call("getComponent(System.Type)", GUI_T)
    local view = gui and gui:call("get_View")
    if not view then return nil end
    local root = try(view.call, view, "get_RootWindow") or child_named(view, "RootWindow") or view
    local all = child_named(root, "PNL_All")
    local scale = child_named(all, "PNL_Scale")
    local pat = child_named(scale, "PNL_Pat00")
    if not pat then return nil end
    local hide, n = {}, 0
    local c = pat:call("get_Child")
    while c do
        if c:call("get_Name") ~= KEEP then n = n + 1; hide[n] = c end
        c = c:call("get_Next")
    end
    return { view = view, root = root, all = all, scale = scale, pat = pat, hide = hide, n = n }
end

local function resolve()
    SM = SM or sdk.get_native_singleton("via.SceneManager")
    SMT = SMT or sdk.find_type_definition("via.SceneManager")
    GUI_T = GUI_T or sdk.typeof("via.gui.GUI")
    local scene = sdk.call_native_func(SM, SMT, "get_CurrentScene()")
    if not scene then P.h, P.s = nil, nil; return false end
    scene_addr = scene:get_address()
    P.h = find_bar(scene, "GUI020003")
    P.s = find_bar(scene, "GUI020004")
    local h, s = P.h, P.s
    local mode = h and child_named(h.pat, "PNL_gaugeMode00")
    P.heat = descend(mode, "PNL_debuffHeat", "PNL_gaugeDebuffHeat")
    P.danger = { descend(mode, "PNL_dangerAttack", "PNL_gaugeDAttack"), descend(mode, "PNL_dangerAttack", "PNL_dangerLine0"), descend(mode, "PNL_dangerAttack", "PNL_dangerLine1") }
    local smode = s and child_named(s.pat, "PNL_gaugeMode00")
    P.cold = descend(smode, "PNL_debuffCold", "PNL_gaugeDebuffCold")
    -- the gauge itself: Wilds hides it (and PNL_gaugeBase00) inside a still visible panel where it shows no bars, e.g. in
    -- the hub (bridge 2026-12-13: PNL_gauge00 off on both panels there, the frame on). DHW's hider never touches it.
    P.hgauge = descend(mode, "PNL_gauge00")
    return P.h ~= nil or P.s ~= nil
end

local function visible(c)       -- nil (unreadable) counts as visible
    if not c then return true end
    local v = try(c.call, c, "get_Visible")
    return v ~= false
end
local function on(c)            -- the control exists and its own flag is true
    if not c then return false end
    return try(c.call, c, "get_Visible") == true
end

-- The one rule for "Wilds is showing its health HUD now". Section 9 of the spec confirms in game which of these the game
-- toggles for menus, cutscenes, photo mode and the HUD-off option; change only this function.
local function shows()
    local h = P.h
    if not h then return true end
    return visible(h.root) and visible(h.all) and visible(h.scale) and visible(P.hgauge)
end

-- Hides with the engine's separate ForceInvisible flag, never Visible: the game keeps full ownership of Visible (healing
-- overlay, gauge mode, its own hub hiding) and restoring is just clearing our flag, with no snapshot to go stale. The
-- game doesn't use ForceInvisible on these panels (bridge 2026-12-13: false on every child). One call per child, each
-- pcall'd, so a stale control can't stop the others.
--
-- The game never clears ForceInvisible, so a control we lose track of (re-resolved to another instance, a scene change)
-- would stay hidden for the session: every control we force is kept in `forced` (by address) and restore clears them all.
local forced, n_forced = {}, 0
local checked = false
local function key_of(c)
    local ok, a = pcall(c.get_address, c)
    if ok and a then return a end
    return c
end
local function set_hidden(bar, hide)
    if not bar then return end
    for i = 1, bar.n do
        local c = bar.hide[i]
        if pcall(c.call, c, "set_ForceInvisible", hide) and hide then
            local k = key_of(c)
            if not forced[k] then forced[k] = c; n_forced = n_forced + 1 end
        end
    end
    -- once: read the flag back (a renamed method returns nil without an error: double bars, nothing logged)
    if hide and not checked and bar.n > 0 then
        checked = true
        local c = bar.hide[1]
        local ok, v = pcall(c.call, c, "get_ForceInvisible")
        if not (ok and v == true) then warn_once("force", "bars: set_ForceInvisible did not take (read back " .. tostring(v) .. "): Wilds' bars may show under ours") end
    end
end

local function panels_inner(inp, hide)
    frame_n = frame_n + 1
    local now = M.clock()
    if now >= next_check or now >= next_resolve then
        next_check = now + SCENE_EVERY_S
        local scene = sdk.call_native_func(SM or sdk.get_native_singleton("via.SceneManager"),
            SMT or sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
        local addr = scene and scene:get_address()
        if now >= next_resolve or addr ~= scene_addr then
            local found = resolve()
            next_resolve = now + (found and RESOLVE_EVERY_S or RETRY_EVERY_S)
            if found then hide = hide and "now" end
        end
        inp.game_shows = shows()
        inp.heat = on(P.heat)
        inp.cold = on(P.cold)
        local d = false
        if P.danger then d = on(P.danger[1]) or on(P.danger[2]) or on(P.danger[3]) end
        inp.danger = d
    end
    if hide then
        if hide == "now" or not M.hidden or frame_n % HIDE_EVERY == 1 then     -- at once after a restore
            set_hidden(P.h, true)
            set_hidden(P.s, true)
            M.hidden = true
        end
    end
end

local panel_fails = 0
function M.panels(inp, hide)
    if panel_fails >= FAIL_MAX then      -- panels unreadable: our bars stay up, Wilds' bars stay as they are
        inp.game_shows, inp.heat, inp.cold, inp.danger = true, false, false, false
        return
    end
    local ok, err = pcall(panels_inner, inp, hide)
    if ok then panel_fails = 0 return end
    panel_fails = panel_fails + 1
    if panel_fails >= FAIL_MAX then warn_once("panels", "bars: Wilds' HUD panels unreadable, warnings and HUD following off: " .. tostring(err)) end
end

-- Gives Wilds' bars back: clears our ForceInvisible; the game's own Visible flags were never touched.
function M.restore()
    if not M.hidden and n_forced == 0 then return end
    M.hidden = false
    for k, c in pairs(forced) do
        pcall(c.call, c, "set_ForceInvisible", false)
        forced[k] = nil
    end
    n_forced = 0
end

-- the user turned the feature off and on again: try again after a failure
function M.retry()
    M.failed, fails, panel_fails = false, 0, 0
    warned = {}
end

return M
