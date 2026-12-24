-- DMC5-style party health bars: all engine access (docs\spec-b3-party.md; the calls come from the bridge probes
-- tools\bridge\party_rows.lua / party_members.lua / party_tree.lua, 2026-12-14). Keep this file small: the model is
-- bars_model.lua and the drawing hud_bars.lua. Every call is pcall'd; repeated failure disables the feature (M.failed).
--
--   M.read(rows)    fills rows[1..4] = { ok, shown, hp, red, max, max_nom, x, y, key } from app.GUI020011's member list
--   M.hide(on)      force-hides the three gauge panels of every readable row (on = false: same as restore)
--   M.restore()     gives Wilds' party gauges back (setting off, script reset, error, ours not drawing)
--   M.retry()       the user turned the feature off and on again: try again after a failure
-- Wilds' names, weapon icons, status icons and the Palico row are never touched.
local M = {}

M.failed = false
M.hidden = false          -- we hold at least one forced control
M.err = ""
M.rows = 0                -- rows readable in the last M.read (the menu shows it)

local MAX_ROWS = 4
local FAIL_MAX = 60
local HIDE_EVERY, SCENE_EVERY, RESOLVE_EVERY, RETRY_EVERY = 60, 10, 300, 60
local GAUGE_NAMES = { "PNL_backEffect00", "PNL_gaugeMode01", "PNL_gaugeMode00" }   -- the health gauge inside PNL_hp00

local function elog(msg) if log and log.error then log.error("[DHW] " .. msg) end end
local warned = {}
local function warn_once(key, msg)
    if warned[key] then return end
    warned[key] = true
    M.err = msg
    elog(msg)
end

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

-- a number, or a DahliaFloatBox-like object with :read()
local function num(v)
    if type(v) == "number" then return v end
    if v == nil then return nil end
    local ok, x = pcall(v.call, v, "read")
    if ok and type(x) == "number" then return x end
    return tonumber(v)
end

local function child_named(ctrl, name)
    local c = ctrl and ctrl:call("get_Child")
    while c do
        if c:call("get_Name") == name then return c end
        c = c:call("get_Next")
    end
    return nil
end

local function visible(c)       -- nil (unreadable) counts as visible; an explicit false does not
    if not c then return true end
    return try(c.call, c, "get_Visible") ~= false
end

local function addr_of(o)
    if o == nil then return nil end
    local ok, a = pcall(o.get_address, o)
    if ok then return a end
    return nil
end

-- ---------------------------------------------------------------- the GUI and its rows
local SM, SMT, GUI_T
local frame_n = 0
local scene_addr = nil
local next_resolve = 0
local G = { go = nil, comp = nil, all = nil, vw = 1920, vh = 1080 }   -- GUI020011's GameObject, behaviour, PNL_All, view size
local rowc = {}                                        -- per row: cached controls (rebuilt when the row's object changes)
for i = 1, MAX_ROWS do rowc[i] = { addr = nil, parent = nil, set = nil, hp = nil, kids = {}, nk = 0, built = -1000, is_forced = false } end
local row_ok = { false, false, false, false }

local function find_scene()
    SM = SM or sdk.get_native_singleton("via.SceneManager")
    SMT = SMT or sdk.find_type_definition("via.SceneManager")
    return sdk.call_native_func(SM, SMT, "get_CurrentScene()")
end

local function resolve()
    G.go, G.comp, G.all = nil, nil, nil
    local scene = find_scene()
    if not scene then return false end
    scene_addr = scene:get_address()
    GUI_T = GUI_T or sdk.typeof("via.gui.GUI")
    local go = scene:call("findGameObject(System.String)", "GUI020011")
    local comp = go and go:call("getComponent(System.Type)", sdk.typeof("app.GUI020011"))
    if not comp then return false end
    G.go, G.comp = go, comp
    local gui = go:call("getComponent(System.Type)", GUI_T)
    local view = gui and gui:call("get_View")
    local root = view and (try(view.call, view, "get_RootWindow") or child_named(view, "RootWindow") or view)
    G.all = root and child_named(root, "PNL_All") or nil
    -- (0.2.4) the units the row positions are in: 1920 x 1080 on 16:9 screens, other shapes can differ
    local size = view and try(view.call, view, "get_ScreenSize")
    local vw, vh = size and num(try(function() return size.w end)), size and num(try(function() return size.h end))
    if vw and vh and vw > 0 and vh > 0 then G.vw, G.vh = vw, vh else G.vw, G.vh = 1920, 1080 end
    return true
end

-- forced controls by address: the game never clears ForceInvisible, so whatever we lose track of would stay hidden
local forced, n_forced = {}, 0
local checked = false

local function build_row(rc, e, addr)
    rc.addr, rc.built = addr, frame_n
    rc.parent, rc.set = e:get_field("_ParentPanel"), e:get_field("_HPSetPanel")
    rc.hp = child_named(rc.set, "PNL_hp00")
    local n = 0
    for i = 1, #GAUGE_NAMES do
        local c = rc.hp and child_named(rc.hp, GAUGE_NAMES[i])
        if c then n = n + 1; rc.kids[n] = c end
    end
    for i = n + 1, #rc.kids do rc.kids[i] = nil end
    rc.nk = n
    rc.is_forced = false
end

local function read_row(row, e, rc, i, drawself)
    row.ok = false
    local addr = addr_of(e)
    if rc.addr ~= addr or (rc.nk < #GAUGE_NAMES and frame_n - rc.built >= RETRY_EVERY) then build_row(rc, e, addr) end
    local hm = e:get_field("_HealthManager")
    if not hm or not rc.hp then return end
    local hp, mx = num(hm:call("get_Health")), num(hm:call("get_MaxHealth"))
    if not (hp and mx) or mx <= 0 then return end
    local status = e:get_field("HunterStatus")
    local hh = status and status:get_field("_Health")
    local red = hh and num(hh:call("get_RedHealth"))
    local lost = hh and num(hh:get_field("_BadCondMaxHealthReduce")) or 0.0
    local p = rc.hp:call("get_GlobalPosition")
    local x, y = p and num(p.x), p and num(p.y)
    if not (x and y) then return end
    -- one row of 10 cells whatever the member's max (the user's ask 2026-12-14: 150 HP drew two rows): health is scaled so
    -- the full max (with any max-health loss) = 100, i.e. a cell is a tenth of it; a max-health loss shows as dim cells
    local f = 100 / (mx + lost)
    row.hp, row.red, row.max, row.max_nom = hp * f, (red or hp) * f, mx * f, 100.0
    row.x, row.y, row.vw, row.vh = x, y, G.vw, G.vh
    row.key = addr_of(e:get_field("_HunterCharacter")) or 0
    -- Wilds collapses a member's gauge to a small dot unless it's "open" (always in the hub, and when nothing happens;
    -- seen 2026-12-14: hub palico both false, quest support hunter _IsOpenGaugeEx true): ours shows only while open
    local gom = e:get_field("_GaugeOpenManager")
    local open = not gom or gom:get_field("_IsOpenGauge") == true or gom:get_field("_IsOpenGaugeEx") == true
    row.shown = open and drawself and visible(G.all) and visible(rc.parent) and visible(rc.set)
    row.ok = true
end

local function read_inner(rows)
    frame_n = frame_n + 1
    -- No `or not G.comp` here (until 2026-12-16 it was): with the party panel absent (hub) that searched the scene
    -- every frame and bypassed RETRY_EVERY; a missing panel is retried on next_resolve like anything else.
    if frame_n % SCENE_EVERY == 1 or frame_n >= next_resolve then
        local scene = find_scene()
        local addr = scene and scene:get_address()
        if frame_n >= next_resolve or addr ~= scene_addr then
            local found = resolve()
            next_resolve = frame_n + (found and RESOLVE_EVERY or RETRY_EVERY)
        end
    end
    for i = 1, MAX_ROWS do rows[i].ok, row_ok[i] = false, false end
    M.rows = 0
    if not G.comp then return end
    -- 2026-12-16: an area load can destroy GUI020011 between two resolves; calling into it then faults inside the engine
    -- (the log at 13:43:49: get_DrawSelf, right before an endless loading screen). One get_Valid on its GameObject first.
    local okv, gv = pcall(G.go.call, G.go, "get_Valid")
    if not (okv and gv == true) then
        G.go, G.comp, G.all = nil, nil, nil
        next_resolve = frame_n + RETRY_EVERY
        return
    end
    local list = G.comp:get_field("_MemberInfoGUIList")
    local n = list and list:get_size() or 0
    if n > MAX_ROWS then n = MAX_ROWS end
    local drawself = G.go:call("get_DrawSelf") ~= false
    for i = 1, n do
        local e = list:get_element(i - 1)
        if e then
            read_row(rows[i], e, rowc[i], i, drawself)
            if rows[i].ok then row_ok[i] = true; M.rows = M.rows + 1 end
        end
    end
end

local fails = 0
function M.read(rows)
    if M.failed then
        for i = 1, MAX_ROWS do rows[i].ok = false; row_ok[i] = false end
        return false
    end
    local ok, err = pcall(read_inner, rows)
    if ok then fails = 0; return true end
    for i = 1, MAX_ROWS do rows[i].ok = false; row_ok[i] = false end
    G.comp = nil            -- look the GUI up again next frame (an error only: a merely absent panel waits RETRY_EVERY)
    next_resolve = 0
    fails = fails + 1
    if fails >= FAIL_MAX then
        M.failed = true
        warn_once("read", "party bars: reading the party list failed " .. FAIL_MAX .. " frames in a row, party bars off: " .. tostring(err))
    end
    return false
end

-- ---------------------------------------------------------------- hiding Wilds' gauges
local function key_of(c)
    local a = addr_of(c)
    if a then return a end
    return c
end

local function set_row(rc, hide)
    for i = 1, rc.nk do
        local c = rc.kids[i]
        if pcall(c.call, c, "set_ForceInvisible", hide) then
            local k = key_of(c)
            if hide then
                if not forced[k] then forced[k] = c; n_forced = n_forced + 1 end
            elseif forced[k] then
                forced[k] = nil; n_forced = n_forced - 1
            end
        end
    end
    rc.is_forced = hide and rc.nk > 0
    if hide and not checked and rc.nk > 0 then
        checked = true
        local ok, v = pcall(rc.kids[1].call, rc.kids[1], "get_ForceInvisible")
        if not (ok and v == true) then warn_once("force", "party bars: set_ForceInvisible did not take (read back " .. tostring(v) .. "): Wilds' gauges may show under ours") end
    end
    M.hidden = n_forced > 0
end

local hide_n = 0
local function hide_inner()
    hide_n = hide_n + 1
    local periodic = hide_n % HIDE_EVERY == 1
    for i = 1, MAX_ROWS do
        local rc = rowc[i]
        if row_ok[i] then
            if not rc.is_forced or periodic then set_row(rc, true) end
        elseif rc.is_forced then
            set_row(rc, false)        -- the row emptied: its gauge is Wilds' again
        end
    end
end

function M.hide(on)
    if not on then M.restore(); return end
    if M.failed then return end
    local ok, err = pcall(hide_inner)
    if not ok then warn_once("hide", "party bars: hiding Wilds' gauges failed: " .. tostring(err)) end
end

-- Gives Wilds' gauges back: clears our ForceInvisible on everything we ever forced.
function M.restore()
    if n_forced == 0 and not M.hidden then return end
    for k, c in pairs(forced) do
        pcall(c.call, c, "set_ForceInvisible", false)
        forced[k] = nil
    end
    n_forced = 0
    M.hidden = false
    for i = 1, MAX_ROWS do rowc[i].is_forced = false end
end

function M.retry()
    M.failed, fails = false, 0
    warned = {}
end

return M
