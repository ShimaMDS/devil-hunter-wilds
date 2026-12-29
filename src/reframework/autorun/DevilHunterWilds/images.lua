-- The image manager ("IM", 0.2.2, 2026-12-16; docs\spec-0.2.2-vram.md). Measured in game: DHW's ~3,200 HUD images cost
-- ~1.9 GB of VRAM when all of them were loaded at startup and never freed, which ran 8 GB cards out of memory in the busy
-- Grand Hub. Now each module registers its images as named sets, the main script says every frame which sets are wanted,
-- and this module loads wanted sets a few images per draw and frees sets nobody has wanted for FREE_AFTER_S.
--
-- d2d facts (cursey/reframework-d2d 1.4.1): d2d.Image.new decodes the PNG into an uncompressed GPU bitmap; a D2D device
-- context isn't thread-safe, so images are created ONLY in M.step, which the main script calls from its d2d draw callback
-- (never from re.on_frame or a hook). A bitmap is freed when every Lua reference to its handle is gone and the GC runs.
--
--   M.set(name, paths_fn, put)  registers a set: paths_fn() -> ordered list of paths (as d2d takes them, under
--                               reframework\images\) and optionally opt (index -> chain key, see below); put(i, im, present)
--                               is told every handle change (im = nil when freed, empty or missing). Re-registering a set
--                               drops its handles. Returns the set's handle table.
--   M.set_slots(name, build, on_put)  the same, for a module's own nested tables: build(add) runs now and calls
--                               add(tbl, key, path[, chain]) per image; the handle goes to tbl[key] (nil until loaded).
--   M.want(name, on[, urgent[, prio[, free_s]]])   wanted or not (the main script, every frame: cheap); urgent = the HUD
--                               needs it now; prio = load order (lower first; kept until changed; DEFAULT_PRIO at
--                               registration); free_s = this set's free delay (kept until changed; FREE_AFTER_S if never given).
--   M.step(now)                 frees sets unwanted for their free delay, then loads wanted ones: urgent sets first within
--                               URGENT_MS, then the others within BUDGET_MS (both counted from the step's start), each
--                               group in priority order (equal priority: registration order).
--   M.get(name) / M.ready(name) / M.counts(name) / M.wanted(name)    handle table / every image loaded / loaded,
--                               missing, empty / wanted now. M.urgent(name) / M.prio(name): as last wanted.
--   M.set_hold(on)              (0.2.3) while on, M.step frees nothing (no drop, no GC) and every set's free delay is
--                               restarted, so it counts from the step after hold ends. Loading is unchanged.
--   M.reset()                   a d2d device reset (d2d re-runs the init callbacks): every handle dropped, sets reload.
--
-- Optional chains (a flipbook whose length is "as many frames as exist", e.g. the rank-up art): entries with the same
-- chain key are tried in order and the first missing one ends the chain without counting as missing.
-- The generated index (img_index.lua, tools\gen_img_index.py) maps duplicate images to one canonical path (loaded once,
-- the handle shared between paths and sets) and lists the fully transparent ones (never loaded: a nil handle). Every
-- draw path skips a nil image.
--
-- Cropped images (0.2.2 step 4, 2026-12-16): tools\crop_images.py stores many PNGs cut to their visible pixels + 2
-- transparent px, and writes img_crop.lua (per path: the crop's place in the original canvas). A handle loaded from a
-- cropped file is tagged (M.crop_of[handle]); M.place(im, x, y, w, h) turns a draw of the ORIGINAL canvas at (x, y, w, h)
-- into the cropped image's rectangle, so every visible pixel lands where it was, at the same size (a linear map: any
-- position, scale, squash or alpha). The draw helpers (hud_dmc5's image, glassbar.image) call it on every image draw. A
-- file whose loaded size is not the crop's (e.g. a full-size file left by an older install) is not tagged: drawn as is.
local M = {}

M.BUDGET_MS = 3.0          -- load time per step (wall clock); at least one image per step
-- 0.2.2 step 2 (2026-12-16): measured, one 512 px decode is more than 3 ms, so a set loaded about one image a frame and
-- rank D showed ~5 s late at a fight start. What the HUD needs now (the current rank, bars, DT gauge, monster bar, the
-- current rank's dissolve) loads first and with this larger budget.
M.URGENT_MS = 8.0
M.DEFAULT_PRIO = 10
M.FREE_AFTER_S = 30.0      -- a set unwanted this long is freed; wanted again sooner, it is kept (no reload churn)
-- 0.2.2 step 3 (2026-12-16): measured, ranks left behind (after a climb to SSS and a drop) stayed held for their 30 s and
-- made the worst fight moment. The per-rank and per-bar-count sets pass this shorter delay to M.want (its free_s).
M.FREE_SHORT_S = 10.0
M.FREE_STRIP_S = 4.0       -- (step 3) the DT lightning strips: DT drains a bar every 2 s, so 10 s held up to 7 strips
-- 0.2.3 (2026-12-16, measured: a fight moving up and down the ranks freed and decoded sets again and again, 13 % of the
-- main thread's samples in WIC): while M.hold is true, M.step frees nothing. The main script holds in a quest or a fight.
M.hold = false
function M.set_hold(on) M.hold = on and true or false end
M.clock = os.clock        -- (tests swap in a fake clock; os.clock is wall time on Windows)
M.created = 0              -- d2d.Image.new calls so far (tests, diagnostics)
M.frees = 0                -- free batches so far (each = one full GC)

local IX = nil
do
    local ok, ix = pcall(require, "DevilHunterWilds.img_index")
    if ok and type(ix) == "table" then IX = ix end
end
-- (tests) replace the index; nil = none (every path loaded as itself)
function M.set_index(ix) IX = ix end
function M.index() return IX end

-- (step 4) the crop table: path -> { ox / W, oy / H, cw / W, ch / H, cw, ch } (fractions of the original canvas, made
-- once here: nothing per draw). Handles are tagged when created; weak keys: a freed image's tag goes with it.
local CR = {}
local RAW_CROP = nil
local function build_crop(t)
    CR, RAW_CROP = {}, t
    if type(t) ~= "table" then return end
    for p, c in pairs(t) do
        local ox, oy, cw, ch, W, H = c[1], c[2], c[3], c[4], c[5], c[6]
        if W and H and W > 0 and H > 0 then CR[p] = { ox / W, oy / H, cw / W, ch / H, cw, ch } end
    end
end
do
    local ok, t = pcall(require, "DevilHunterWilds.img_crop")
    if ok then build_crop(t) end
end
-- (tests) replace the crop table; nil = none (every image drawn as a full canvas). Applies to handles created after.
function M.set_crop(t) build_crop(t) end
function M.crop() return RAW_CROP end
local crop_of = setmetatable({}, { __mode = "k" })
M.crop_of = crop_of

-- Maps a draw of the original canvas at (x, y, w, h) onto the image actually loaded (cropped or not). No allocation.
function M.place(im, x, y, w, h)
    local c = crop_of[im]
    if c then return x + w * c[1], y + h * c[2], w * c[3], h * c[4] end
    return x, y, w, h
end

-- Tags a new handle with its path's crop when the loaded bitmap has the crop's size (d2d's Image:size() = pixels). A
-- stub without size() (tests) is trusted to be the file the table describes.
local function size_fn(im) return im.size end
local function tag(im, path)
    local c = CR[path]
    if not c then return end
    local okz, sz = pcall(size_fn, im)
    if okz and sz then
        local ok, w, h = pcall(sz, im)
        if not ok or w ~= c[5] or h ~= c[6] then
            if log and log.error then
                log.error(("[DHW] images: %s is %sx%s, not its crop %dx%d: drawn uncropped (re-install the images)")
                    :format(path, tostring(w), tostring(h), c[5], c[6]))
            end
            return
        end
    end
    crop_of[im] = c
end

-- canonical path -> handle, shared by every set; weak, so a handle no set holds any more goes with the GC
local cache = setmetatable({}, { __mode = "v" })
local sets, order = {}, {}
local NO_OPT = {}
-- (step 2) order is kept sorted by (prio, registration); re-sorted in step only after a priority changed
local resort = false
local function by_prio(a, b)
    if a.prio ~= b.prio then return a.prio < b.prio end
    return a.reg < b.reg
end

local function log_error(msg) if log and log.error then log.error("[DHW] " .. msg) end end

-- Drops every handle of a set (put(i, nil, false) for each, so the module's tables let go too).
local function drop(S)
    local paths = S.paths
    if paths then
        local h, put = S.h, S.put
        for i = 1, #paths do
            h[i] = nil
            if put then put(i, nil, false) end
        end
    end
    S.next, S.done, S.dead = 1, false, {}
    S.loaded, S.missing, S.empty, S.first_missing = 0, 0, 0, nil
end

function M.set(name, paths_fn, put)
    local S = sets[name]
    if S then
        drop(S)
    else
        S = { name = name, h = {}, want = false, off_t = nil, urgent = false, prio = M.DEFAULT_PRIO, reg = #order + 1 }
        sets[name] = S
        order[#order + 1] = S
        resort = true
        drop(S)
    end
    S.paths_fn, S.put, S.paths, S.opt, S.logged = paths_fn, put, nil, nil, false
    return S.h
end

function M.set_slots(name, build, on_put)
    local paths, opt, T, K = {}, {}, {}, {}
    build(function(tbl, key, path, chain)
        local i = #paths + 1
        paths[i], T[i], K[i] = path, tbl, key
        if chain ~= nil then opt[i] = chain end
    end)
    return M.set(name, function() return paths, opt end, function(i, im, present)
        T[i][K[i]] = im
        if on_put then on_put(T[i], K[i], im, present) end
    end)
end

function M.want(name, on, urgent, prio, free_s)
    local S = sets[name]
    if not S then return end
    S.want = on and true or false
    S.urgent = (on and urgent) and true or false
    if prio ~= nil and prio ~= S.prio then S.prio = prio; resort = true end
    if free_s ~= nil then S.free_s = free_s end   -- (step 3, 2026-12-16) nil = keep; never given = FREE_AFTER_S
end

function M.wanted(name) local S = sets[name]; return S ~= nil and S.want end
function M.urgent(name) local S = sets[name]; return S ~= nil and S.urgent end
function M.prio(name) local S = sets[name]; return S and S.prio end
-- (step 3) the set's free delay in seconds
function M.free_after(name) local S = sets[name]; return S and (S.free_s or M.FREE_AFTER_S) end
function M.get(name) local S = sets[name]; return S and S.h end
function M.ready(name) local S = sets[name]; return S ~= nil and S.done end
function M.counts(name)
    local S = sets[name]
    if not S then return 0, 0, 0 end
    return S.loaded, S.missing, S.empty
end

-- (0.2.5) every set together: how many images are missing, and the first one's path (for the menu)
function M.missing_total()
    local n, first = 0, nil
    for i = 1, #order do
        local S = order[i]
        n = n + S.missing
        first = first or S.first_missing
    end
    return n, first
end

-- Loads image i of set S. Returns true when it cost a d2d.Image.new call.
local function load_one(S, i, new)
    local path = S.paths[i]
    local chain = S.opt[i]
    if chain ~= nil and S.dead[chain] then S.put(i, nil, false) return false end
    if IX and IX.empty and IX.empty[path] then
        S.empty = S.empty + 1
        S.put(i, nil, true)
        return false
    end
    local src = IX and IX.dup and IX.dup[path] or path
    local im = cache[src]
    local made = false
    if im == nil then
        made = true
        M.created = M.created + 1
        local ok, r = pcall(new, src)
        if ok and r then im = r; cache[src] = r; tag(r, src) end
    end
    if im ~= nil then
        S.h[i] = im
        S.loaded = S.loaded + 1
        S.put(i, im, true)
    elseif chain ~= nil then
        S.dead[chain] = true                     -- the end of an optional flipbook: not an error
        S.put(i, nil, false)
    else
        S.missing = S.missing + 1
        S.first_missing = S.first_missing or src
        S.put(i, nil, false)
    end
    return made
end

function M.step(now)
    local freed = false
    local hold = M.hold
    for k = 1, #order do
        local S = order[k]
        if S.want or hold then                   -- (0.2.3) hold: nothing is freed, the free delay starts when hold ends
            S.off_t = nil
        elseif S.next > 1 then                   -- holds (or held) something
            if S.off_t == nil then
                S.off_t = now
            elseif now - S.off_t >= (S.free_s or M.FREE_AFTER_S) then   -- (step 3) the set's own delay if it has one
                drop(S)
                S.off_t = nil
                freed = true
            end
        end
    end
    if freed then
        M.frees = M.frees + 1
        collectgarbage("collect")                -- frees the GPU bitmaps now (rare: hub / state transitions)
    end
    local new = d2d and d2d.Image and d2d.Image.new
    if not new then return end                   -- no image API (stub engines): nothing to load
    if resort then table.sort(order, by_prio); resort = false end
    local clock = M.clock
    local t0, made = clock(), 0
    -- (step 2) two passes: the urgent sets within URGENT_MS, then the others within BUDGET_MS. Both limits count from
    -- t0, so the others get nothing in a step where the urgent ones already used BUDGET_MS.
    for pass = 1, 2 do
        local urgent = pass == 1
        local lim = (urgent and M.URGENT_MS or M.BUDGET_MS) / 1000
        for k = 1, #order do
            local S = order[k]
            if S.want and not S.done and S.urgent == urgent then
                if not S.paths then
                    local p, o = S.paths_fn()
                    S.paths, S.opt = p or {}, o or NO_OPT
                end
                local n = #S.paths
                while S.next <= n do
                    if made > 0 and clock() - t0 >= lim then return end
                    local i = S.next
                    S.next = i + 1
                    if load_one(S, i, new) then made = made + 1 end
                end
                S.done = true
                if S.missing > 0 and not S.logged then
                    S.logged = true
                    log_error(("images: %d missing in set '%s' (first: reframework\\images\\%s)"):format(S.missing, S.name,
                        tostring(S.first_missing)))
                end
            end
        end
    end
end

-- d2d device reset: the old handles belong to the old device. Drops everything; wanted sets load again.
function M.reset()
    local any = false
    for k = 1, #order do
        local S = order[k]
        if S.next > 1 then any = true end
        drop(S)
        S.off_t = nil
    end
    cache = setmetatable({}, { __mode = "v" })
    if any then collectgarbage("collect") end
end

-- (tests) wants the named sets (none named: every set) and loads them now, without a time budget.
function M.preload(...)
    local n = select("#", ...)
    for k = 1, #order do
        local S = order[k]
        if n == 0 then S.want = true end
    end
    for i = 1, n do
        local S = sets[(select(i, ...))]
        if S then S.want = true end
    end
    local b, u = M.BUDGET_MS, M.URGENT_MS
    M.BUDGET_MS, M.URGENT_MS = math.huge, math.huge
    M.step(0)
    M.BUDGET_MS, M.URGENT_MS = b, u
end

return M
