-- Tests of the image manager (images.lua, 0.2.2, 2026-12-16; docs\spec-0.2.2-vram.md): a stub d2d.Image.new that counts
-- creates and a fake clock. Budget per step, wanted / unwanted / grace, dedupe shares one handle, empty images never
-- created, optional chains, a device reset reloads, nothing created outside IM.step; then the generated index against the
-- disk and the real modules' sets.
-- Run from .claude\dhw:  lua54 tests\images_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function check(cond, what) if not cond then error("FAIL: " .. what, 2) end end
local function eq(a, b, what) if a ~= b then error(("FAIL: %s: got %s, want %s"):format(what, tostring(a), tostring(b)), 2) end end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end

-- ---------------------------------------------------------------- fakes
local now_ms = 0.0                -- the fake wall clock (ms); each create costs COST_MS
local COST_MS = 1.0
local created, missing_pat = 0, nil
local in_step = false             -- creates are only allowed inside IM.step
local outside = 0
d2d = {
    Image = { new = function(path)
        if not in_step then outside = outside + 1 end
        now_ms = now_ms + COST_MS
        if missing_pat and path:find(missing_pat) then return nil end
        created = created + 1
        return { path = path }
    end },
}
local logs = {}
log = { error = function(m) logs[#logs + 1] = m end }

local IM = require("DevilHunterWilds.images")
local REAL_INDEX = IM.index()
IM.clock = function() return now_ms / 1000 end
local function step(t)
    in_step = true
    IM.step(t)
    in_step = false
end
local function fresh(ix)
    for _, n in ipairs({ "a", "b", "fx", "p", "q", "u", "v" }) do IM.want(n, false) end   -- the cases' sets stay registered: none wanted
    IM.reset()
    IM.set_index(ix)
    created, outside, missing_pat = 0, 0, nil
    for i = #logs, 1, -1 do logs[i] = nil end
end
local function paths(n, fmt)
    local p = {}
    for i = 1, n do p[i] = fmt:format(i) end
    return p
end
local function count_non_nil(t, n) local c = 0 for i = 1, n do if t[i] ~= nil then c = c + 1 end end return c end

-- ---------------------------------------------------------------- the manager
case("budget: at most BUDGET_MS of creates per step, but at least one; nothing loads while unwanted", function()
    fresh(nil)
    local slot = {}
    IM.set("a", function() return paths(10, "a/%02d.png") end, function(i, im) slot[i] = im end)
    step(0.0)
    eq(created, 0, "unwanted: nothing created")
    IM.want("a", true)
    step(0.0)
    eq(created, 3, "1 ms creates, 3 ms budget: 3 per step")
    check(not IM.ready("a"), "not ready yet")
    COST_MS = 10.0
    step(0.1)
    eq(created, 4, "a create over budget: still one per step")
    COST_MS = 1.0
    step(0.2); step(0.3)
    eq(created, 10, "all loaded")
    check(IM.ready("a"), "ready")
    eq(count_non_nil(slot, 10), 10, "put gave every handle to the module")
    eq(count_non_nil(IM.get("a"), 10), 10, "IM.get holds them too")
    local l, m, e = IM.counts("a")
    eq(l, 10, "loaded"); eq(m, 0, "missing"); eq(e, 0, "empty")
    step(0.4)
    eq(created, 10, "a loaded set costs nothing more")
end)

case("grace: unwanted for FREE_AFTER_S frees the set (one full GC); wanted again sooner, it is kept", function()
    fresh(nil)
    local slot = {}
    IM.set("a", function() return paths(4, "a/%02d.png") end, function(i, im) slot[i] = im end)
    IM.want("a", true); step(100.0)
    eq(created, 4, "loaded")
    IM.want("a", false); step(101.0); step(130.0)
    eq(count_non_nil(slot, 4), 4, "29 s unwanted: kept")
    IM.want("a", true); step(130.5)
    IM.want("a", false); step(131.0); step(160.0)
    eq(count_non_nil(slot, 4), 4, "wanted again before the grace ended: the timer restarted")
    eq(created, 4, "no reload churn")
    local frees = IM.frees
    step(161.0)
    eq(count_non_nil(slot, 4), 0, "30 s unwanted: freed in the module's tables")
    eq(count_non_nil(IM.get("a"), 4), 0, "and in IM's")
    eq(IM.frees, frees + 1, "one free batch")
    check(not IM.ready("a"), "not ready after a free")
    IM.want("a", true); step(162.0)
    eq(created, 8, "wanted again after the free: loaded again (the GC took the old handles)")
end)

-- 0.2.3 (2026-12-16): hold = nothing is freed (a quest or a fight)
case("hold: nothing is freed however long; the free delay counts from the step after hold ends; reset still drops", function()
    fresh(nil)
    local clock0 = now_ms                       -- (the later cases' budget counts depend on the fake clock: leave it as found)
    local slot = {}
    IM.set("a", function() return paths(3, "a/%02d.png") end, function(i, im) slot[i] = im end)
    IM.want("a", true); step(200.0)
    eq(created, 3, "loaded")
    IM.want("a", false)
    IM.set_hold(true)
    eq(IM.hold, true, "hold is on")
    local frees = IM.frees
    step(201.0); step(400.0); step(10000.0)
    eq(count_non_nil(slot, 3), 3, "held: kept however long")
    eq(IM.frees, frees, "no free batch (no full GC)")
    IM.want("a", true); step(10001.0); IM.want("a", false)    -- loading is unchanged: a wanted set still loads
    IM.set_hold(false)
    eq(IM.hold, false, "hold is off")
    step(10002.0); step(10002.0 + IM.FREE_AFTER_S - 1)
    eq(count_non_nil(slot, 3), 3, "counted from the hold-off step, not from when it became unwanted")
    eq(IM.frees, frees, "still no free")
    step(10002.0 + IM.FREE_AFTER_S)
    eq(count_non_nil(slot, 3), 0, "freed after its delay from the hold-off step")
    eq(IM.frees, frees + 1, "one free batch")
    -- reset drops everything even while held
    IM.want("a", true); step(20000.0)
    eq(count_non_nil(slot, 3), 3, "loaded again")
    IM.set_hold(true)
    IM.reset()
    eq(count_non_nil(slot, 3), 0, "reset drops while held")
    check(not IM.ready("a"), "not ready after the reset")
    IM.set_hold(false)
    IM.want("a", false)
    now_ms = clock0
end)

-- 0.2.2 step 3 (2026-12-16): a per-set free delay (the per-rank and per-bar-count sets: FREE_SHORT_S)
case("free delay per set: given with want, kept until changed; the others keep FREE_AFTER_S", function()
    fresh(nil)
    -- (the later cases' budget counts depend on the fake clock's value through ms -> s rounding: leave it as found)
    local clock0 = now_ms
    local A, B = {}, {}
    IM.set("a", function() return paths(2, "a/%02d.png") end, function(i, im) A[i] = im end)
    IM.set("b", function() return paths(2, "b/%02d.png") end, function(i, im) B[i] = im end)
    eq(IM.free_after("a"), IM.FREE_AFTER_S, "never given: FREE_AFTER_S")
    eq(IM.FREE_SHORT_S, 10.0, "the short delay is 10 s")
    IM.want("a", true, false, nil, IM.FREE_SHORT_S); IM.want("b", true); step(200.0)
    eq(IM.free_after("a"), 10.0, "a: 10 s"); eq(IM.free_after("b"), 30.0, "b: 30 s")
    IM.want("a", false); IM.want("b", false)                    -- no delay given: a keeps its 10 s
    eq(IM.free_after("a"), 10.0, "kept when not given")
    step(201.0); step(210.5)
    eq(count_non_nil(A, 2), 2, "a: 9.5 s unwanted: kept")
    IM.want("a", true); step(210.6); IM.want("a", false); step(211.0)
    step(220.9)
    eq(count_non_nil(A, 2), 2, "wanted again within its 10 s: the timer restarted, kept")
    eq(created, 4, "no reload churn")
    step(221.0)
    eq(count_non_nil(A, 2), 0, "a: 10 s unwanted: freed")
    eq(count_non_nil(B, 2), 2, "b: 20 s unwanted: still held (30 s)")
    step(230.9)
    eq(count_non_nil(B, 2), 2, "b: 30 s minus a frame: held")
    step(231.0)
    eq(count_non_nil(B, 2), 0, "b: freed after 30 s")
    IM.want("a", false, false, nil, IM.FREE_AFTER_S)
    eq(IM.free_after("a"), 30.0, "a delay can be changed back")
    now_ms = clock0
end)

case("free: dropped handles are collected (weak cache), a held one is not", function()
    fresh(nil)
    local slot = {}
    IM.set("a", function() return paths(2, "a/%02d.png") end, function(i, im) slot[i] = im end)
    IM.want("a", true); step(0.0)
    local weak = setmetatable({ slot[1], slot[2] }, { __mode = "v" })
    local held = slot[2]
    IM.want("a", false); step(1.0); step(40.0)
    check(weak[1] == nil, "an image no one holds is gone after the free's GC")
    check(weak[2] == held, "an image still held elsewhere survives")
end)

case("dedupe: a duplicate path shares its canonical path's handle (one create), across sets too", function()
    fresh({ dup = { ["b/dup.png"] = "a/01.png", ["b/dup2.png"] = "a/01.png" }, empty = {} })
    local A, B = {}, {}
    IM.set("a", function() return { "a/01.png", "a/02.png" } end, function(i, im) A[i] = im end)
    IM.set("b", function() return { "b/dup.png", "b/dup2.png", "b/own.png" } end, function(i, im) B[i] = im end)
    IM.want("a", true); IM.want("b", true); step(0.0)
    eq(created, 3, "a/01, a/02, b/own: three creates for five slots")
    check(A[1] ~= nil and B[1] == A[1] and B[2] == A[1], "one handle shared by three slots")
    eq(B[1].path, "a/01.png", "loaded from the canonical path")
    IM.want("a", false); step(1.0); step(40.0)
    check(A[1] == nil and B[1] ~= nil, "set a freed, b keeps the shared handle")
    IM.want("a", true); step(41.0)
    eq(created, 4, "a again: its shared image comes from b's handle, only a/02 is created")
    check(A[1] == B[1], "shared again")
end)

case("empty images: never created, nil handle, counted as empty (not missing, no log)", function()
    fresh({ dup = {}, empty = { ["a/02.png"] = true } })
    local slot, present = {}, {}
    IM.set("a", function() return paths(3, "a/%02d.png") end, function(i, im, p) slot[i] = im; present[i] = p end)
    IM.want("a", true); step(0.0)
    eq(created, 2, "two creates")
    check(slot[2] == nil and present[2] == true, "empty: nil handle, but it exists")
    local l, m, e = IM.counts("a")
    eq(l, 2, "loaded"); eq(m, 0, "missing"); eq(e, 1, "empty")
    eq(#logs, 0, "no log")
    check(IM.ready("a"), "ready")
end)

case("missing images: counted, logged once per set; optional chains end at the first missing frame silently", function()
    fresh(nil)
    missing_pat = "gone"
    local slot = {}
    IM.set("a", function() return { "a/ok.png", "a/gone1.png", "a/gone2.png" } end, function(i, im) slot[i] = im end)
    IM.want("a", true); step(0.0)
    local l, m = IM.counts("a")
    eq(l, 1, "loaded"); eq(m, 2, "missing")
    eq(#logs, 1, "one log line for the set")
    check(logs[1]:find("2 missing", 1, true) and logs[1]:find("gone1", 1, true), "names the count and the first: " .. logs[1])
    -- a flipbook: frames 00..02 exist, 03 is missing; 04.. must not even be tried
    fresh(nil)
    missing_pat = "_0[3-9]"
    local fl, n, tries = {}, 0, 0
    local real = d2d.Image.new
    d2d.Image.new = function(p) tries = tries + 1; return real(p) end
    IM.set_slots("fx", function(add)
        add(fl, "single", "fx/single.png")
        for i = 0, 9 do add(fl, i + 1, ("fx/rank_%02d.png"):format(i), "chain") end
    end, function(tbl, key, im, present)
        if type(key) == "number" and present and key > n then n = key end
    end)
    IM.want("fx", true)
    for k = 1, 4 do step(k * 0.01) end                         -- (3 creates per step)
    d2d.Image.new = real
    eq(n, 3, "the flipbook has 3 frames")
    eq(tries, 1 + 4, "the single + frames 00..03: nothing tried after the first missing one")
    local l2, m2 = IM.counts("fx")
    eq(l2, 4, "loaded"); eq(m2, 0, "the chain's end is not missing")
    eq(#logs, 0, "no log")
    check(fl.single ~= nil and fl[3] ~= nil and fl[4] == nil, "slots filled through set_slots")
end)

-- 0.2.2 step 2 (2026-12-16): priorities and the urgent budget
local function record()
    local seen, real = {}, d2d.Image.new
    d2d.Image.new = function(p) seen[#seen + 1] = p; return real(p) end
    return seen, function() d2d.Image.new = real end
end

case("priority: lower first, equal priority in registration order; urgent sets before all others", function()
    fresh(nil)
    local seen, restore = record()
    IM.set("p", function() return paths(2, "p/%02d.png") end, function() end)
    IM.set("q", function() return paths(2, "q/%02d.png") end, function() end)
    IM.set("u", function() return paths(2, "u/%02d.png") end, function() end)
    IM.set("v", function() return paths(2, "v/%02d.png") end, function() end)
    IM.want("p", true, false, 5); IM.want("q", true, false, 1); IM.want("v", true, false, 5)
    IM.want("u", true, true, 9)                                 -- urgent, though its priority is the lowest
    for k = 1, 4 do step(k * 0.01) end
    restore()
    eq(table.concat(seen, " "), "u/01.png u/02.png q/01.png q/02.png p/01.png p/02.png v/01.png v/02.png",
        "urgent u, then q (1), then p and v (5, registration order)")
    eq(IM.prio("q"), 1, "the priority is kept")
    IM.want("q", true)                                          -- no priority given: unchanged
    eq(IM.prio("q"), 1, "kept when not given")
    check(not IM.urgent("u") or IM.wanted("u"), "(urgent only while wanted)")
    IM.want("u", false, true)
    check(not IM.urgent("u"), "an unwanted set is never urgent")
end)

case("urgent budget: urgent sets load within URGENT_MS a step, the others within BUDGET_MS, both from the step's start", function()
    fresh(nil)
    local seen, restore = record()
    IM.set("p", function() return paths(20, "p/%02d.png") end, function() end)
    IM.set("u", function() return paths(20, "u/%02d.png") end, function() end)
    IM.want("p", true, false, 1); IM.want("u", true, true, 9)
    step(0.0)
    eq(#seen, 8, "1 ms creates, urgent 8 ms: 8 urgent images, and the others' 3 ms are used up: none of p")
    eq(seen[8], "u/08.png", "all of them u")
    step(0.1)
    eq(#seen, 16, "8 more")
    step(0.2)
    eq(#seen, 20, "u's last 4 (4 ms): over the 3 ms of the others, so p waits")
    check(IM.ready("u") and not IM.ready("p"), "u ready, p not started")
    step(0.3)
    eq(#seen, 23, "nothing urgent left: p at 3 ms a step")
    eq(seen[21], "p/01.png", "p")
    COST_MS = 20.0
    IM.want("u", false); IM.want("p", false); fresh(nil)
    IM.set("u", function() return paths(20, "u/%02d.png") end, function() end)
    IM.want("u", true, true, 9)
    local n0 = #seen
    step(1.0)
    eq(#seen - n0, 1, "a create over the urgent budget: still one per step")
    COST_MS = 1.0
    restore()
end)

case("device reset: every handle dropped and the cache cleared; wanted sets load again", function()
    fresh({ dup = { ["a/02.png"] = "a/01.png" }, empty = {} })
    local slot = {}
    IM.set("a", function() return paths(3, "a/%02d.png") end, function(i, im) slot[i] = im end)
    IM.want("a", true); step(0.0)
    eq(created, 2, "loaded (one shared)")
    local old = slot[1]
    IM.reset()
    eq(count_non_nil(slot, 3), 0, "reset: the module's tables let go")
    check(not IM.ready("a"), "not ready")
    step(1.0)
    eq(created, 4, "loaded again: new handles from the new device")
    check(slot[1] ~= old and slot[2] == slot[1], "new handle, still shared")
end)

case("re-registering a set (the module's init again) drops its handles; it reloads while wanted", function()
    fresh(nil)
    local slot = {}
    local function reg() IM.set("a", function() return paths(2, "a/%02d.png") end, function(i, im) slot[i] = im end) end
    reg(); IM.want("a", true); step(0.0)
    eq(count_non_nil(slot, 2), 2, "loaded")
    reg()
    eq(count_non_nil(slot, 2), 0, "dropped")
    check(IM.wanted("a"), "still wanted")
    step(1.0)
    eq(count_non_nil(slot, 2), 2, "reloaded")
end)

case("nothing is created outside IM.step (set, set_slots, want, get, ready, counts, reset)", function()
    fresh(nil)
    local slot = {}
    IM.set("a", function() return paths(5, "a/%02d.png") end, function(i, im) slot[i] = im end)
    IM.set_slots("b", function(add) add(slot, "x", "b/x.png") end)
    IM.want("a", true); IM.want("b", true)
    IM.get("a"); IM.ready("a"); IM.counts("a"); IM.wanted("b")
    eq(created + outside, 0, "nothing created yet")
    step(0.0); step(0.1)
    IM.reset()
    eq(outside, 0, "every create happened inside IM.step")
    check(created > 0, "(and step did create)")
end)

case("no d2d image API (stub engines): step does nothing and does not fail", function()
    fresh(nil)
    IM.set("a", function() return paths(2, "a/%02d.png") end, function() end)
    IM.want("a", true)
    local saved = d2d
    d2d = nil
    IM.step(0.0)
    d2d = saved
    eq(created, 0, "nothing")
end)

case("no allocation per step once loaded (it runs in every d2d draw)", function()
    fresh(nil)
    IM.set("a", function() return paths(20, "a/%02d.png") end, function() end)
    IM.set("b", function() return paths(20, "b/%02d.png") end, function() end)
    IM.want("a", true); IM.want("b", false)
    for k = 1, 10 do step(k * 0.01) end                         -- (3 creates per step: all 20 loaded)
    check(IM.ready("a"), "loaded")
    collectgarbage("collect"); collectgarbage("stop")
    local before = collectgarbage("count")
    for k = 1, 5000 do IM.want("a", true); IM.want("b", false); step(1.0 + k * 0.001) end
    local grown = collectgarbage("count") - before
    collectgarbage("restart")
    check(grown < 1.0, ("5000 steps allocated %.2f KB"):format(grown))
end)

-- ---------------------------------------------------------------- the generated index and the real modules
local IMG = "src/reframework/images/"
local function exists(p) local f = io.open(IMG .. p, "rb"); if f then f:close() return true end return false end

case("img_index.lua matches the art on disk (re-run tools\\gen_img_index.py after any art change)", function()
    check(type(REAL_INDEX) == "table", "img_index.lua loads")
    local n = 0
    local p = io.popen('dir /s /b "src\\reframework\\images\\DevilHunterWilds\\*.png"')
    for _ in p:lines() do n = n + 1 end
    p:close()
    eq(REAL_INDEX.files, n, "PNG count on disk (a stale index otherwise)")
    local dups, empties = 0, 0
    for from, to in pairs(REAL_INDEX.dup) do
        dups = dups + 1
        check(exists(from) and exists(to), "dup entry on disk: " .. from .. " -> " .. to)
        check(REAL_INDEX.dup[to] == nil, "a canonical path is not itself a duplicate: " .. to)
        check(not REAL_INDEX.empty[to], "a canonical path is not empty: " .. to)
    end
    for e in pairs(REAL_INDEX.empty) do empties = empties + 1; check(exists(e), "empty entry on disk: " .. e) end
    print(("        (%d files, %d duplicates, %d empty)"):format(n, dups, empties))
end)

case("the real modules' sets with the real index: every non-optional path exists; creates vs slots", function()
    fresh(REAL_INDEX)
    local hud_dmc5 = require("DevilHunterWilds.hud_dmc5")
    local HB = require("DevilHunterWilds.hud_bars")
    local KH = require("DevilHunterWilds.hud_boss")
    local HD = require("DevilHunterWilds.hud_dt")
    local tried = {}
    local real = d2d.Image.new
    d2d.Image.new = function(p)
        if not exists(p) then return nil end                    -- the real art decides what exists
        tried[#tried + 1] = p
        return real(p)
    end
    hud_dmc5.init(); HB.init(); KH.init(); HD.init()
    eq(created + outside, 0, "the inits create nothing")
    local SETS = { "style_fx", "style_halo_pink", "bars", "bars_glass", "boss", "dt_gauge", "dt_ready_break" }
    for r = 1, 7 do                             -- (0.2.2 step 2) the rank art: one set per rank
        SETS[#SETS + 1] = "style_r" .. r
        SETS[#SETS + 1] = "style_dis_r" .. r
        SETS[#SETS + 1] = "style_rankup_r" .. r
    end
    -- (step 3, 2026-12-16) the DT outline and lightning: one set per bar count
    for n = 3, 10 do SETS[#SETS + 1] = ("dt_possible_n%02d"):format(n) end
    for b = 1, 10 do SETS[#SETS + 1] = ("dt_lightning_n%02d"):format(b) end
    for _, name in ipairs(HD.SETS) do
        local listed = false
        for _, s in ipairs(SETS) do if s == name then listed = true end end
        check(listed, "hud_dt's set is counted here: " .. name)
    end
    IM.preload(table.unpack(SETS))
    d2d.Image.new = real
    eq(#logs, 0, "no missing image in any set: " .. table.concat(logs, "; "))
    local slots, empty = 0, 0
    for _, name in ipairs(SETS) do
        check(IM.ready(name), "set loaded: " .. name)
        local l, _, e = IM.counts(name)
        if name:find("^style_rankup_r[123]$") then
            eq(l, 0, "D, C and B have no landing art: " .. name)
        else
            check(l > 0, "set has images: " .. name)
        end
        slots, empty = slots + l, empty + e
    end
    -- (+ 4: the word streaks are one slot per rank since step 2, 7 slots for the 3 files)
    eq(slots + empty, REAL_INDEX.files - 2 + 4, "every PNG is drawn by some set but dt_glow.png and dt_fill_s32.png")
    eq(empty, 23, "the 23 empty images are skipped")
    for n = 3, 10 do                            -- (step 3) each outline set: its base + 113 glint frames
        local l, _, e = IM.counts(("dt_possible_n%02d"):format(n))
        eq(l + e, 1 + 113, "outline " .. n .. ": base + glints")
    end
    for b = 1, 10 do
        local l, _, e = IM.counts(("dt_lightning_n%02d"):format(b))
        eq(l + e, 32, "strip " .. b .. ": 32 frames")
    end
    print(("        (%d slots filled by %d creates, %d empty skipped)"):format(slots, created, empty))
    check(created < slots - 400, "the duplicates are loaded once")
end)

case("0.2.5: bar images missing: the bars are not ready (Wilds' own stay), and the total is known for the menu", function()
    local HB = require("DevilHunterWilds.hud_bars")
    local function load(pat)
        IM.reset(); missing_pat = pat
        HB.init(); IM.want("bars", true)
        for i = 1, 2000 do step(500 + i) end
        missing_pat = nil
    end
    load("bars/")
    check(IM.ready("bars"), "the set is finished"); check(HB.broken() and not HB.ready(), "every image missing: broken, not ready")
    local n, first = IM.missing_total()
    check(n > 400 and first:find("bars", 1, true), "counted: " .. n .. ", first " .. tostring(first))
    load("cell_empty"); check(HB.broken() and not HB.ready(), "one missing: not ready either")
    load(nil); check(HB.ready() and not HB.broken(), "all there: ready"); eq((IM.missing_total()), 0, "none missing")
    IM.want("bars", false)
end)

print(("images_test: %d cases ok"):format(cases))
