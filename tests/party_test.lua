-- Tests of the party health bars (docs\spec-b3-party.md section 6): party_game.lua against a fake GUI020011 (member rows,
-- control tree), the party drawing in hud_bars.lua against a fake d2d, and the shared draw_cells split. The glue cases
-- (watchdog, setting off, a hunter swapped in a row) are in glue_test.lua, which has the main script's stub engine.
-- Run from .claude\dhw:  lua54 tests\party_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end end
local function near(a, b, what, eps)
    if math.abs(a - b) > (eps or 1e-6) then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function eq(a, b, what)
    if a ~= b then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end

local logs = {}
log = { error = function(m) logs[#logs + 1] = m end }

-- ---------------------------------------------------------------- a fake control tree and member list
local addr_n = 0
local function ctrl(name, children, visible)
    addr_n = addr_n + 1
    local c = { name = name, vis = visible ~= false, force = false, kids = children or {}, sets = {}, addr = 1000 + addr_n,
        gx = 0, gy = 0, vis_reads = 0 }
    for i, k in ipairs(c.kids) do k.parent = c; k.nextc = c.kids[i + 1] end
    c.get_address = function(self) return self.addr end
    c.call = function(self, m, ...)
        if m == "get_Name" then return self.name
        elseif m == "get_Child" then return self.kids[1]
        elseif m == "get_Next" then return self.nextc
        elseif m == "get_Visible" then self.vis_reads = self.vis_reads + 1; return self.vis
        elseif m == "set_Visible" then self.sets[#self.sets + 1] = "Visible"; self.vis = (...)
        elseif m == "get_ForceInvisible" then return self.force
        elseif m == "set_ForceInvisible" then
            if self.broken then error("stale control") end
            self.sets[#self.sets + 1] = "ForceInvisible"; self.force = (...)
        elseif m == "get_GlobalPosition" then return { x = self.gx, y = self.gy }
        elseif m == "get_RootWindow" then return self.root
        else error("no method " .. m) end
    end
    return c
end

local function fbox(v)       -- a DahliaFloatBox-like value: only :call("read")
    return { call = function(_, m) if m == "read" then return v end error("no method " .. m) end }
end

-- one row of the party list: the panels (row -> set -> hp00 gauge, icons, name) and the member info object
local function make_row(i, opts)
    opts = opts or {}
    local gauge = { ctrl("PNL_backEffect00"), ctrl("PNL_gaugeMode01"), ctrl("PNL_gaugeMode00") }
    local hp00 = ctrl("PNL_hp00", gauge)
    local icons, wp, name = ctrl("PNL_StateIcons00"), ctrl("PNL_iconPlayer00"), ctrl("txt_name00")
    local link = ctrl("PNL_LinkParty00")
    local set = ctrl("PNL_playerSet00", { hp00, icons, wp, name, link }, opts.set_visible ~= false)
    local parent = ctrl("PNL_player" .. (i * 10 + 10), { set }, opts.parent_visible ~= false)
    hp00.gx, hp00.gy = 97, 246.2 + 36 * (i - 1)
    local hunter = { addr = 5000 + i, get_address = function(self) return self.addr end }
    local hh = { call = function(_, m) if m == "get_RedHealth" then return opts.red or opts.hp or 100.0 end error("no " .. m) end,
        get_field = function(_, n) if n == "_BadCondMaxHealthReduce" then return opts.lost or 0.0 end end }
    local status = { get_field = function(_, n) if n == "_Health" then return hh end end }
    local hm = { call = function(_, m)
        if m == "get_Health" then return opts.hp_box and fbox(opts.hp or 100.0) or (opts.hp or 100.0)
        elseif m == "get_MaxHealth" then return opts.max or 100.0 end
        error("no " .. m) end }
    local fields = { _ParentPanel = parent, _HPSetPanel = set, _HealthManager = hm, HunterStatus = status, _HunterCharacter = hunter,
        ["<_MemberType>k__BackingField"] = 3, State = 2 }
    if opts.empty then fields._HealthManager, fields._HunterCharacter = nil, nil end
    addr_n = addr_n + 1
    local e = { addr = 9000 + addr_n, get_address = function(self) return self.addr end,
        get_field = function(_, n) return fields[n] end }
    return { e = e, parent = parent, set = set, hp00 = hp00, gauge = gauge, icons = icons, wp = wp, name = name, link = link,
        hunter = hunter, fields = fields, hm = hm, hh = hh }
end

local GUI = {}     -- the current fake GUI020011
local function make_gui(row_opts)
    local rows = {}
    for i = 1, 4 do rows[i] = make_row(i, row_opts[i] or { empty = true }) end
    local list = { get_size = function() return 4 end, get_element = function(_, i) return rows[i + 1].e end }
    local comp = { get_field = function(_, n)
        if n == "_MemberInfoGUIList" then return list end
        error("party_game must only read _MemberInfoGUIList (touched " .. tostring(n) .. ": the Palico row is not ours)")
    end }
    local all = ctrl("PNL_All", {})
    local root = ctrl("RootWindow", { all })
    local view = ctrl("view", {}); view.root = root
    local gui = { call = function(_, m) if m == "get_View" then return view end error("no " .. m) end }
    local go = { drawself = true, valid = true, call = function(self, m, t)
        if m == "get_Valid" then return self.valid end   -- 2026-12-16: false once an area load destroyed it
        if not self.valid then error("access violation: a destroyed GUI was called") end
        if m == "get_DrawSelf" then return self.drawself
        elseif m == "getComponent(System.Type)" then
            if t == "app.GUI020011" then return comp elseif t == "via.gui.GUI" then return gui end
        end
    end }
    return { rows = rows, list = list, comp = comp, all = all, go = go, view = view }
end

local scene_id = "scene1"
local scene = { get_address = function() return scene_id end,
    call = function(_, m, name) if m == "findGameObject(System.String)" and name == "GUI020011" then return GUI.go end end }
sdk = {
    get_native_singleton = function() return {} end, find_type_definition = function() return {} end, typeof = function(n) return n end,
    call_native_func = function() return scene end,
}

local PG = require("DevilHunterWilds.party_game")
local function new_rows()
    local r = {}
    for i = 1, 4 do r[i] = { ok = false, on = true, game_shows = true, shown = false, hp = 0, red = 0, max = 100, max_nom = 100, st = 100, st_max = 100, tough = 0, tough_max = 0, heat = false, cold = false, danger = false, low_pct = 25, x = 0, y = 0, key = nil } end
    return r
end
local function reset_gui(opts)
    PG.restore(); PG.retry()
    GUI = make_gui(opts)
    scene_id = scene_id .. "x"      -- a new scene: party_game notices within 10 frames and looks the GUI up again
    local r = new_rows()
    for _ = 1, 11 do PG.read(r) end
    return r
end
local function forced_names(row)
    local t = {}
    for _, g in ipairs(row.gauge) do if g.force then t[#t + 1] = g.name end end
    return t
end

local THREE = {
    { hp = 100.0, max = 100.0 },
    { hp = 62.5, red = 80.0, max = 150.0, lost = 10.0, hp_box = true },
    { hp = 30.0, red = 30.0, max = 100.0 },
}

-- ---------------------------------------------------------------- party_game.read
case("read: three support hunters and an empty row: ok, values, red, max, max without the debuff, position, key", function()
    local rows = reset_gui(THREE)
    check(PG.read(rows), "read ok")
    eq(PG.rows, 3, "three rows readable")
    eq(rows[1].ok, true, "row 1"); eq(rows[2].ok, true, "row 2"); eq(rows[3].ok, true, "row 3"); eq(rows[4].ok, false, "row 4 empty")
    near(rows[1].hp, 100, "hp 1"); near(rows[1].max, 100, "max 1"); near(rows[1].red, 100, "red defaults to the health's own value")
    -- one row of 10 cells (the user's ask 2026-12-14): values scaled so the full max (with the debuff) = 100
    local f = 100 / 160
    near(rows[2].hp, 62.5 * f, "hp 2 through a float box, scaled"); near(rows[2].red, 80 * f, "red 2 scaled")
    near(rows[2].max, 150 * f, "max 2 scaled: the debuff shows as dim cells"); near(rows[2].max_nom, 100, "max with the debuff = 100")
    near(rows[3].hp, 30, "hp 3 (max 100: unchanged)")
    near(rows[1].x, 97, "x"); near(rows[1].y, 246.2, "y 1"); near(rows[2].y, 282.2, "y 2 (36 below)"); near(rows[3].y, 318.2, "y 3")
    eq(rows[1].key, 5001, "key = the hunter character's address"); eq(rows[3].key, 5003, "key 3")
end)

case("read: Palico / empty rows are skipped (no health manager, no max, no gauge panel) and nothing but the list is touched", function()
    local rows = reset_gui({ THREE[1], { empty = true }, { hp = 50.0, max = 0.0 }, THREE[3] })
    PG.read(rows)
    eq(rows[1].ok, true, "row 1"); eq(rows[2].ok, false, "no _HealthManager"); eq(rows[3].ok, false, "max 0"); eq(rows[4].ok, true, "row 4")
    eq(PG.rows, 2, "two readable")
    -- a row without PNL_hp00 has no position to draw at
    PG.restore(); PG.retry()
    GUI = make_gui(THREE)
    GUI.rows[1].set.kids = {}
    scene_id = scene_id .. "y"
    local rows2 = new_rows()
    for _ = 1, 12 do PG.read(rows2) end
    eq(rows2[1].ok, false, "no PNL_hp00: not ok"); eq(rows2[2].ok, true, "the others still read")
    -- the comp's get_field raises for anything but the list: the Palico field (_MyOtomoMemberInfoGUI) was never asked for
    check(#logs == 0, "no errors logged")
end)

case("read: shown follows PNL_All, the row's panel, its HP set panel and the GUI's DrawSelf (never the forced gauge children)", function()
    local rows = reset_gui(THREE)
    PG.read(rows)
    eq(rows[1].shown, true, "all visible")
    GUI.all.vis = false; PG.read(rows); eq(rows[1].shown, false, "PNL_All hidden"); GUI.all.vis = true
    GUI.rows[1].parent.vis = false; PG.read(rows); eq(rows[1].shown, false, "row panel hidden"); eq(rows[2].shown, true, "other rows unaffected")
    GUI.rows[1].parent.vis = true
    GUI.rows[2].set.vis = false; PG.read(rows); eq(rows[2].shown, false, "HP set panel hidden (the row is unused)"); GUI.rows[2].set.vis = true
    GUI.go.drawself = false; PG.read(rows); eq(rows[3].shown, false, "DrawSelf off"); GUI.go.drawself = true
    PG.read(rows); eq(rows[1].shown, true, "back")
    -- hidden gauges don't change what we read: force them and read again, counting reads of their Visible flag
    PG.hide(true)
    local reads = 0
    for _, r in ipairs(GUI.rows) do for _, g in ipairs(r.gauge) do reads = reads + g.vis_reads end end
    PG.read(rows)
    local after = 0
    for _, r in ipairs(GUI.rows) do for _, g in ipairs(r.gauge) do after = after + g.vis_reads end end
    eq(after, reads, "the gauge children's Visible is never read")
    eq(rows[1].shown, true, "still shown while Wilds' gauges are hidden")
    PG.restore()
end)

case("read: shown only while Wilds' gauge is open (_GaugeOpenManager: _IsOpenGauge or _IsOpenGaugeEx; none = open)", function()
    local rows = reset_gui(THREE)
    local gom = { f = { _IsOpenGauge = false, _IsOpenGaugeEx = false } }
    gom.get_field = function(self, n) return self.f[n] end
    GUI.rows[1].fields._GaugeOpenManager = gom
    PG.read(rows); eq(rows[1].shown, false, "collapsed (the hub)"); eq(rows[1].ok, true, "still read")
    eq(rows[2].shown, true, "a row without the manager counts as open")
    gom.f._IsOpenGaugeEx = true; PG.read(rows); eq(rows[1].shown, true, "Ex open (in a quest)")
    gom.f._IsOpenGaugeEx, gom.f._IsOpenGauge = false, true; PG.read(rows); eq(rows[1].shown, true, "open")
    GUI.rows[1].fields._GaugeOpenManager = nil
end)

case("read: the GUI is cached, found again after a scene change, and a missing GUI reads as no rows", function()
    local rows = reset_gui(THREE)
    PG.read(rows); eq(PG.rows, 3, "found")
    local old_go = GUI.go
    GUI = make_gui({ THREE[3] })            -- a new scene brings a new GUI020011 with one member
    scene_id = "scene-new"
    for _ = 1, 12 do PG.read(rows) end
    eq(PG.rows, 1, "the new GUI is read"); check(GUI.go ~= old_go, "(a different object)")
    GUI.go = nil; scene_id = "scene-none"
    for _ = 1, 12 do PG.read(rows) end
    eq(PG.rows, 0, "no GUI: no rows"); eq(rows[1].ok, false, "ok false")
    check(not PG.failed, "not a failure")
    -- 2026-12-16: an area load destroys the panel while the scene stays the same: no call into it, no failure, and the
    -- next panel is found on the retry (the stub GameObject errors on any call once invalid)
    rows = reset_gui(THREE)
    PG.read(rows); eq(PG.rows, 3, "found again")
    GUI.go.valid = false
    for _ = 1, 5 do PG.read(rows) end
    eq(PG.rows, 0, "destroyed: no rows"); check(not PG.failed, "destroyed: not a failure")
    GUI = make_gui(THREE)
    for _ = 1, 70 do PG.read(rows) end
    eq(PG.rows, 3, "a new panel is found on the retry")
end)

case("read: repeated exceptions disable the feature once, log once, and retry re-enables", function()
    local rows = reset_gui(THREE)
    GUI.rows[1].hm.call = function() error("engine says no") end
    for _ = 1, 59 do check(not PG.read(rows), "fails soft") end
    check(not PG.failed, "not yet disabled")
    PG.read(rows); check(PG.failed, "disabled after 60 failures in a row")
    eq(#logs, 1, "logged once"); PG.read(rows); eq(#logs, 1, "still once")
    eq(rows[2].ok, false, "failed: nothing ok")
    PG.retry(); check(not PG.failed, "retry re-enables")
    GUI.rows[1].hm.call = function(_, m) if m == "get_Health" then return 100.0 else return 100.0 end end
    check(PG.read(rows), "reads again"); eq(rows[1].ok, true, "row ok again")
    logs = {}
end)

-- ---------------------------------------------------------------- hide / restore
case("hide: forces only the three gauge panels of each readable row, never Visible, never names or icons", function()
    local rows = reset_gui(THREE)
    PG.read(rows)
    PG.hide(true)
    check(PG.hidden, "hidden flag")
    for i = 1, 3 do
        local r = GUI.rows[i]
        eq(#forced_names(r), 3, "row " .. i .. ": the three gauge panels forced")
        for _, c in ipairs({ r.hp00, r.icons, r.wp, r.name, r.link, r.set, r.parent }) do
            check(not c.force, "row " .. i .. ": " .. c.name .. " not forced")
        end
        for _, g in ipairs(r.gauge) do check(g.vis, g.name .. ": Visible flag untouched") end
    end
    -- nothing anywhere had Visible written, and the empty row stayed alone
    for i = 1, 4 do
        for _, c in ipairs({ GUI.rows[i].hp00, GUI.rows[i].icons, GUI.rows[i].wp, GUI.rows[i].name, GUI.rows[i].set, GUI.rows[i].parent,
                GUI.rows[i].gauge[1], GUI.rows[i].gauge[2], GUI.rows[i].gauge[3] }) do
            for _, s in ipairs(c.sets) do check(s ~= "Visible", c.name .. ": set_Visible was called") end
        end
    end
    eq(#forced_names(GUI.rows[4]), 0, "the empty row is not touched")
    eq(forced_names(GUI.rows[1])[1], "PNL_backEffect00", "names")
    PG.restore()
end)

case("hide: a row that fills later is hidden at once, a row that empties gets its gauge back, the rest keep re-applying", function()
    local rows = reset_gui({ THREE[1] })
    PG.read(rows); PG.hide(true)
    eq(#forced_names(GUI.rows[1]), 3, "row 1 hidden"); eq(#forced_names(GUI.rows[2]), 0, "row 2 empty: untouched")
    -- a hunter joins row 2: its fields appear
    local r2 = make_row(2, THREE[2])
    GUI.rows[2].fields._HealthManager, GUI.rows[2].fields._HunterCharacter = r2.fields._HealthManager, r2.fields._HunterCharacter
    PG.read(rows); eq(rows[2].ok, true, "row 2 now readable")
    PG.hide(true)
    eq(#forced_names(GUI.rows[2]), 3, "row 2 hidden on the very next hide, no 60-frame wait")
    -- the first hunter leaves: its gauge is Wilds' again
    GUI.rows[1].fields._HealthManager = nil
    PG.read(rows); PG.hide(true)
    eq(#forced_names(GUI.rows[1]), 0, "row 1 gauge back"); eq(#forced_names(GUI.rows[2]), 3, "row 2 still hidden")
    check(PG.hidden, "still holding row 2")
    -- the game un-forces something behind our back: re-applied within 60 frames
    GUI.rows[2].gauge[2].force = false
    for _ = 1, 61 do PG.read(rows); PG.hide(true) end
    check(GUI.rows[2].gauge[2].force, "re-applied")
    PG.restore()
end)

case("restore: clears exactly what was forced (the game's Visible flags as they are), including controls from an older lookup", function()
    local rows = reset_gui(THREE)
    PG.read(rows); PG.hide(true)
    GUI.rows[1].gauge[1].vis = false                 -- the game hides its own back effect meanwhile
    local old = GUI
    GUI = make_gui(THREE); scene_id = "scene-again"  -- the game rebuilds the GUI; the old controls are still forced
    for _ = 1, 12 do PG.read(rows) end
    PG.hide(true)
    check(GUI.rows[1].gauge[1].force, "the new instance is hidden")
    PG.restore()
    check(not PG.hidden, "flag cleared")
    for _, G in ipairs({ old, GUI }) do
        for i = 1, 4 do for _, g in ipairs(G.rows[i].gauge) do check(not g.force, g.name .. " cleared") end end
    end
    check(not old.rows[1].gauge[1].vis, "game-hidden stays hidden: no stale snapshot")
    check(old.rows[2].gauge[1].vis, "game-shown stays shown")
    local before = #old.rows[1].gauge[2].sets
    PG.restore()
    eq(#old.rows[1].gauge[2].sets, before, "a second restore touches nothing")
end)

case("hide(false) is a restore; one stale control cannot stop the others", function()
    local rows = reset_gui(THREE)
    GUI.rows[1].gauge[1].broken = true
    PG.read(rows); PG.hide(true)
    check(GUI.rows[1].gauge[2].force and GUI.rows[1].gauge[3].force, "the controls after a failing one are hidden")
    GUI.rows[1].gauge[1].broken = nil
    PG.hide(false)
    check(not PG.hidden, "hide(false) restored")
    for i = 1, 3 do eq(#forced_names(GUI.rows[i]), 0, "row " .. i .. " back") end
end)

-- ---------------------------------------------------------------- drawing against a fake d2d
local SW, SH = 2560, 1440
local N, last, rects = 0, {}, {}
d2d = {
    Image = { new = function(path) return { path = path } end },
    surface_size = function() return SW, SH end,
    image = function(im, x, y, w, h, a)
        if a ~= nil and (a > 1 or a < 0) then error("alpha out of range: " .. tostring(a)) end
        if x ~= x or y ~= y or w ~= w or h ~= h or w <= 0 or h <= 0 then error("bad rect for " .. im.path) end
        N = N + 1
        last[N] = im.path
        rects[N] = rects[N] or {}
        local r = rects[N]
        r[1], r[2], r[3], r[4] = x, y, w, h
    end,
}
local BM = require("DevilHunterWilds.bars_model")
local HB = require("DevilHunterWilds.hud_bars")
-- 0.2.2: images load through images.lua: no index (every path as itself), every set loaded now
local IM = require("DevilHunterWilds.images")
IM.set_index(nil)
HB.init()
IM.preload()
local function party_models(vals)
    local sts, inps = {}, {}
    for i = 1, 4 do
        sts[i] = BM.new()
        local v = vals[i]
        inps[i] = { ok = v ~= nil, on = true, game_shows = true, hp = v and v.hp or 100, red = v and (v.red or v.hp) or 100,
            max = v and v.max or 100, max_nom = v and v.max or 100, st = 100, st_max = 100, tough = 0, tough_max = 0,
            heat = false, cold = false, danger = false, low_pct = 25, x = 97, y = 246.2 + 36 * (i - 1) }
    end
    local t = 0
    for _ = 1, 60 do t = t + 1 / 60; for i = 1, 4 do BM.update(sts[i], inps[i], t) end end
    return sts, inps
end
local function draw_party(sts, inps, cfg)
    N = 0
    for i = #last, 1, -1 do last[i] = nil end
    HB.draw_party(sts, inps, 4, cfg)
    return N
end
local function count(pat) local n = 0 for i = 1, N do if last[i]:find(pat) then n = n + 1 end end return n end
local PCFG = { party_bars_scale = 0.3, party_bars_dx = 0, party_bars_dy = 0 }

case("draw: one mini bar per shown row, health cells only (no glass, no stamina); an unshown row draws nothing", function()
    local sts, inps = party_models({ { hp = 100 }, { hp = 100 }, { hp = 50 } })
    draw_party(sts, inps, PCFG)
    eq(count("cell/health_s32"), 10 + 10 + 5, "full cells of the three bars")
    eq(count("stamina"), 0, "no stamina"); eq(count("glass"), 0, "no glass"); eq(HB.party_draws, N, "party draw counter")
    -- the same row's output equals the player's cells at the same place and size (the split changed nothing)
    inps[1].ok = false
    for _ = 1, 40 do for i = 1, 4 do BM.update(sts[i], inps[i], 2.0 + _ / 60) end end
    draw_party(sts, inps, PCFG)
    eq(count("cell/health_s32"), 10 + 5, "the row that went away faded out and draws nothing")
end)

case("draw: GUI position mapped at 2560 x 1440 (16:9) and at 3440 x 1440 (21:9), plus the dx / dy offsets", function()
    local sts, inps = party_models({ { hp = 0 } })     -- an empty bar: every cell's empty image draws
    local function first_empty(cfg)
        draw_party(sts, inps, cfg)
        for i = 1, N do if last[i]:find("cell_empty") then return rects[i][1], rects[i][2], rects[i][3], rects[i][4] end end
    end
    local x, y, w, h = first_empty(PCFG)
    local s = 1440 / 1080
    near(x, 97 * s, "16:9: x = 97 GUI units * 1.3333 (no side margin)", 1e-6); near(y, 246.2 * s, "y")
    near(w, 72 * 0.3 * s, "cell width = 72 u * party_bars_scale"); near(h, 56 * 0.28125 * 0.3 * s, "cell height")
    SW = 3440
    x, y = first_empty(PCFG)
    near(x, (3440 - 1920 * s) / 2 + 97 * s, "21:9: the 1920 x 1080 view is centred across the width"); near(y, 246.2 * s, "y unchanged")
    -- (0.2.4) the view's own size decides: 16:10 with a 1920 x 1200 view, and with a letterboxed 1920 x 1080 one
    local sw0, sh0 = SW, SH
    SW, SH = 1280, 800
    inps[1].vw, inps[1].vh = 1920, 1200
    x, y = first_empty(PCFG)
    near(x, 97 * 1280 / 1920, "16:10, tall view: x"); near(y, 246.2 * 1280 / 1920, "16:10, tall view: y")
    inps[1].vw, inps[1].vh = 1920, 1080
    x, y = first_empty(PCFG)
    near(x, 97 * 1280 / 1920, "16:10, letterboxed: x"); near(y, 40 + 246.2 * 1280 / 1920, "16:10, letterboxed: 40 px lower")
    inps[1].vw, inps[1].vh = nil, nil
    SW, SH = sw0, sh0
    SW = 2560
    x, y = first_empty({ party_bars_scale = 0.3, party_bars_dx = 10, party_bars_dy = -20 })
    near(x, 107 * s, "dx moves by GUI units"); near(y, (246.2 - 20) * s, "dy moves by GUI units")
    -- scale 0.5 doubles... 0.3 -> 0.6 doubles the cell width
    local _, _, w2 = first_empty({ party_bars_scale = 0.6, party_bars_dx = 0, party_bars_dy = 0 })
    near(w2, 2 * w, "size follows party_bars_scale")
    -- rows sit 36 GUI units apart
    draw_party(party_models({ { hp = 0 }, { hp = 0 } }), inps, PCFG)
    local ys = {}
    sts, inps = party_models({ { hp = 0 }, { hp = 0 } })
    draw_party(sts, inps, PCFG)
    for i = 1, N do if last[i]:find("cell_empty") then ys[#ys + 1] = rects[i][2] end end
    near(ys[11] - ys[1], 36 * s, "second row 36 GUI units below the first")
end)

case("draw: a 150-max member is one row of 10 cells (a tenth of the max each), the player's 150 keeps two rows", function()
    local rows = reset_gui({ { hp = 75.0, max = 150.0 } })
    PG.read(rows)
    local sts, inps = party_models({ { hp = rows[1].hp, max = rows[1].max } })
    draw_party(sts, inps, PCFG)
    local ys, full = {}, 0
    for i = 1, N do
        -- a full opaque cell skips its empty image: count a cell slot by its empty or its full fill
        if last[i]:find("cell_empty") or last[i]:find("cell/health_s32") then ys[#ys + 1] = rects[i][2] end
        if last[i]:find("cell/health_s32") then full = full + 1 end
    end
    eq(#ys, 10, "10 cells"); for i = 2, #ys do near(ys[i], ys[1], "one row " .. i) end
    eq(full, 5, "half health = 5 full cells")
    local pst = BM.new()
    local pin = { ok = true, on = true, game_shows = true, hp = 150, red = 150, max = 150, max_nom = 150, st = 100, st_max = 100,
        tough = 0, tough_max = 0, heat = false, cold = false, danger = false, low_pct = 25 }
    BM.update(pst, pin, 1.0)
    N = 0; HB.draw_cells(pst.view, 0, 0, 1, 1)
    local row2 = 0
    for i = 1, N do if last[i]:find("cell/health_s32") and rects[i][2] > 0 then row2 = row2 + 1 end end
    eq(row2, 10, "the player's 150 HP still fills a second row")
end)

case("draw: the player's bar is draw-for-draw the same as before the split (draw_cells = the old cell loop)", function()
    local st = BM.new()
    local inp = { ok = true, on = true, game_shows = true, hp = 40, red = 70, max = 150, max_nom = 150, st = 100, st_max = 100, tough = 0,
        tough_max = 0, heat = true, cold = false, danger = false, low_pct = 25 }
    local t = 0
    for _ = 1, 60 do t = t + 1 / 60; BM.update(st, inp, t) end
    inp.hp = 30; t = t + 1 / 60; BM.update(st, inp, t)
    N = 0; HB.draw(st.view, { bars_x = 4, bars_y = 5, bars_scale = 0.7, bars_glass = false })
    local total = N
    local cells = 0
    local saved_rects = {}
    for i = 1, N do saved_rects[i] = { last[i], rects[i][1], rects[i][2], rects[i][3], rects[i][4] }; if last[i]:find("cell") then cells = cells + 1 end end
    N = 0; HB.draw_cells(st.view, 4 / 100 * 2560, 5 / 100 * 1440, 0.7 * 1440 / 1080, st.view.ga)
    eq(N, cells, "draw_cells makes exactly the player's cell draws")
    for i = 1, N do eq(last[i], saved_rects[i][1], "image " .. i); near(rects[i][1], saved_rects[i][2], "x " .. i); near(rects[i][2], saved_rects[i][3], "y " .. i) end
    check(total > cells, "(the player's draw also has the stamina)")
end)

case("draw: no allocation per party draw", function()
    local sts, inps = party_models({ { hp = 100 }, { hp = 40, red = 70 }, { hp = 10 } })
    for _ = 1, 50 do draw_party(sts, inps, PCFG) end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 3000 do N = 0; HB.draw_party(sts, inps, 4, PCFG) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 50, ("3000 party draws allocated %.1f KB"):format(grown))
    print(("        (3000 party draws: %.1f KB)"):format(grown))
end)

case("read + hide + update stay bounded per frame once the rows are cached", function()
    local rows = reset_gui(THREE)
    local sts = {}
    for i = 1, 4 do sts[i] = BM.new(); rows[i].on, rows[i].game_shows = true, true; rows[i].low_pct = 25 end
    local t = 0
    local function step()
        t = t + 1 / 60
        PG.read(rows)
        for i = 1, 4 do rows[i].on, rows[i].game_shows = true, rows[i].shown; BM.update(sts[i], rows[i], t) end
        PG.hide(true)
    end
    for _ = 1, 100 do step() end
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 1000 do step() end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    -- the fakes allocate their float-box and position tables; ours must stay small
    print(("        (1000 frames incl. the fakes' own tables: %.1f KB)"):format(grown))
    check(grown < 2000, "bounded")
    PG.restore()
end)

print(("party_test: %d cases ok"):format(cases))
