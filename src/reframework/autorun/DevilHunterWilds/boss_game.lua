-- DMC5 boss bar for the monster: all engine access (docs\spec-b3-boss.md section 6). Every call is pcall'd; repeated failure
-- disables the feature (M.failed) and logs once. The reads are WildsHUD's own (MonsterHealth.lua / MonsterStamina.lua),
-- confirmed through the bridge on 2026-12-13.
--
--   M.read(inp, now)    once per frame: picks the monster (every 10 frames), fills inp. Returns true when a monster is read.
--   M.note_hit(enemy, t) the master hunter hit this large monster (game.lua's hit hook records it)
--   M.select(now)       the selection order, from the three sources in M.src (tests swap them for stubs)
--   M.wildshud_on()     read-only check of WildsHUD's config: is its monster health / stamina bar on?
--   M.reset()           forget everything (scene change, script reset, the user turned the bar back on)
--
-- Object notes (bridge 2026-12-13): the lock-on browser (CameraManager._MasterPlCamera:get_LockTarget()) has get_IsDie /
-- get_IsCapture / get_EmContext; an app.EnemyCharacter (from get_LockTargetInfo():get_Character(), from the combat list, or
-- from our hit hook) has get_HealthMgr, and its field _Context's field _Em IS the EmContext: get_IsBoss, get_EmID /
-- get_RoleID / get_LegendaryID and the field Conditions are on it directly. (get_EmContext() is the browser's only.)
local M = {}

M.failed = false
M.err = ""
M.status_text = "none"   -- a fixed state ("none", "read failed", "failed"); nil while a monster is read (see M.status)
-- the selected monster's parts, kept per frame without building a string (no allocation per frame); M.status() formats
local st_src, st_name, st_hp, st_mx = "", "", 0.0, 0.0

-- Ailment buildup (the user, 2026-12-13: WildsHUD shows it only with its own HP bar on). WildsHUD's MonsterStates.lua
-- reads: Conditions:getCondition(app.EnemyDef.CONDITION)(id), get_IsActive / get_Value / get_LimitValue, and while
-- active get_ActivateTime / get_CurrentTimer; the higher of each pair of ids wins. Exhaust shows buildup only, and none
-- while the monster is tired (the stamina bar shows that). Order = WildsHUD's. One table per ailment, made once per
-- monster and refilled every SELECT_EVERY frames: { key, on (active), f (buildup 0..1), left / len (s, while on) }.
M.AILMENTS = {
    { key = "paralyse", ids = { 5, 6 } }, { key = "sleep", ids = { 7, 8 } }, { key = "blast", ids = { 9, 11 }, instant = true },
    { key = "stun", ids = { 15, 16 } }, { key = "poison", ids = { 3, 4 } }, { key = "tired", ids = { 14 }, buildup_only = true },
    -- tranquilizer (the user, 2026-12-13: "you forgot a bar for tranq"): CAPTURE 17, app.cEnemyBadConditionCapture,
    -- 75 of 150 after one tranq on Nerscylla at full HP (the buildup counts even while the monster can't be captured)
    { key = "capture", ids = { 17 } },
}

-- Blast has no duration: in game (bridge blast_watch.lua, 2026-12-13) BLAST is active for one frame with ActivateTime 0,
-- then its value drops to 0 and its LimitValue rises (70 -> 100 -> 190 -> 220). The refresh runs every SELECT_EVERY
-- frames and nearly always misses that frame. An `instant` ailment is therefore never `on`: its gauge shows only the
-- buildup, which drops to 0 when it goes off, and hud_boss hides an ailment at 0 (the user, 2026-12-13: "reset the gauge
-- back to empty when blast triggers", "make the gauges disappear when empty"; a 1.5 s draining "active" display was
-- tried first and dropped).
-- The capture threshold (the user, 2026-12-13: "mark the capture threshold when the monster's health is low enough").
-- Wilds has no readable threshold value; the truth is cEnemyBrowser:get_IsEnableCapture(), true once the monster is
-- capturable (false for monsters that can't be captured). When it turns true the threshold lies between the HP share
-- of the last refresh that was still above it and the current one. M.capture_mark picks the CAPTURE_STEP multiple in
-- that range, or else the middle. Kept per monster. Measured 2026-12-13 (the "[DHW] capturable:" log line): Chatacabra
-- 25.2 -> 23.9 %, Rathalos 25.3 -> 24.9 %, so 25 % in game (the wiki's infoboxes say 20 %).
local CAPTURE_STEP = 0.05
local CAPTURE_DEFAULT = 0.25
function M.capture_mark(now_f, prev_f)
    if not prev_f then
        -- first seen already capturable: the usual 25 % if that fits, else the next step up
        if now_f <= CAPTURE_DEFAULT then return CAPTURE_DEFAULT end
        return math.ceil(now_f / CAPTURE_STEP - 1e-9) * CAPTURE_STEP
    end
    local s = math.floor(prev_f / CAPTURE_STEP) * CAPTURE_STEP
    if s >= prev_f - 1e-9 then s = s - CAPTURE_STEP end      -- strictly below the last share that wasn't capturable
    if s >= now_f - 1e-9 then return s end
    return (now_f + prev_f) * 0.5
end

local FAIL_MAX = 60
local SELECT_EVERY = 10
local HIT_KEEP_S = 15.0        -- the monster the master hunter hit last counts for this long
-- a dead / captured monster stays selected (the bar drains and fades) for this long. 0.2.4: 6.0 before, but the bar is
-- gone after 4.27 s, so with a second monster there no bar showed for the rest
local DEAD_KEEP_S = 4.3

local function elog(msg) if log and log.error then log.error("[DHW] " .. msg) end end
local warned = {}
local function warn_once(key, msg)
    if warned[key] then return end
    warned[key] = true
    M.err = msg
    elog(msg)
end

local function num(x)
    x = tonumber(x)
    if x == nil or x ~= x or x == math.huge or x == -math.huge then return nil end
    return x
end

-- ---------------------------------------------------------------- per-monster cache
-- cache[id] = { id, enemy, hm, em, cond, browser, name, st, st_max, tired, tl, tl_at, tlen, dead, used }; cleared on a scene
-- change, and an entry not selected for FORGET_S is dropped (Wilds' field is seamless: no scene change between quests)
local cache = {}
local cur = nil                -- the selected monster's entry
local cur_dead_t = nil
local frame_n, next_sel = 0, 0
local scene_addr = nil
local hit_enemy, hit_t = nil, -100.0
local hit_go = nil             -- the last-hit monster's GameObject (validity check, see valid())
local name_method, SM, SMT, PM_T
local FORGET_S = 60.0

local function addr_of(obj)
    local a = obj and obj:get_address()
    return a
end

-- 2026-12-16: a GameObject an area load destroyed answers get_Valid = false; calling into its components instead
-- (get_IsDie, get_HealthMgr, ...) is an access violation inside the engine (seen in the log 13:43:49, right before an
-- endless loading screen). Every cached monster keeps its GameObject from when it was valid and is checked first.
local function valid(go)
    if go == nil then return false end
    local ok, v = pcall(go.call, go, "get_Valid")
    return ok and v == true
end
local function go_of(comp)
    local ok, go = pcall(comp.call, comp, "get_GameObject")
    return ok and go or nil
end

-- the EmContext of an EnemyCharacter
local function em_of(enemy)
    local ctx = enemy:get_field("_Context")
    return ctx and ctx:get_field("_Em")
end

-- every monster's browser (get_IsDie / get_IsCapture), not only the lock-on target's: cEnemyContext:get_Browser()
-- (bridge 2026-12-13)
local function browser_of(enemy)
    local em = em_of(enemy)
    return em and em:call("get_Browser")
end

local function is_boss(enemy)
    local em = em_of(enemy)
    return em ~= nil and em:call("get_IsBoss") == true
end

local function read_name(c, browser)
    local em = c.em
    if not (name_method) then
        local td = sdk.find_type_definition("app.EnemyDef")
        name_method = td and (td:get_method("NameString(app.EnemyDef.ID, app.EnemyDef.ROLE_ID, app.EnemyDef.LEGENDARY_ID)") or td:get_method("NameString"))
    end
    if not name_method then return "" end
    local src = em
    local ok, n = pcall(function()
        return name_method:call(nil, src:call("get_EmID"), src:call("get_RoleID"), src:call("get_LegendaryID"))
    end)
    if (not ok or n == nil) and browser then      -- the lock-on browser carries the same three getters (WildsHUD)
        ok, n = pcall(function()
            return name_method:call(nil, browser:call("get_EmID"), browser:call("get_RoleID"), browser:call("get_LegendaryID"))
        end)
    end
    return (ok and type(n) == "string") and n or ""
end

local function entry_for(enemy, browser)
    local id = addr_of(enemy)
    if id == nil then return nil end
    local c = cache[id]
    if c ~= nil and not valid(c.go) then cache[id], c = nil, nil end   -- a stale entry (the object was destroyed): fresh one
    if c == nil then
        local go = go_of(enemy)
        if not valid(go) then return nil end
        local hm = enemy:call("get_HealthMgr")
        if hm == nil then return nil end
        local em = em_of(enemy)
        c = { id = id, enemy = enemy, go = go, hm = hm, em = em, cond = nil, browser = browser or (em and em:call("get_Browser")), name = nil,
            st = 0.0, st_max = 0.0, tired = false, angry = false, anger = nil, tl = 0.0, tl_at = 0.0, tlen = 0.0, dead = false, has_st = false, used = 0.0 }
        local conds = c.em and c.em:get_field("Conditions")
        c.cond = conds and conds:call("get_Tired")
        -- enrage = condition 0 (app.EnemyDef.CONDITION, as WildsHUD's MonsterStates reads it): for Silver Bullet's phases
        local okA, ang = pcall(function() return conds and conds:call("getCondition(app.EnemyDef.CONDITION)", 0) end)
        c.anger = okA and ang or nil
        c.ail_obj, c.ail = {}, {}
        for i, def in ipairs(M.AILMENTS) do
            local objs = {}
            for _, cid in ipairs(def.ids) do
                local okc, o = pcall(function() return conds and conds:call("getCondition(app.EnemyDef.CONDITION)", cid) end)
                if okc and o then objs[#objs + 1] = o end
            end
            c.ail_obj[i] = objs
            c.ail[i] = { key = def.key, on = false, f = 0.0, left = 0.0, len = 0.0, at = 0.0 }
        end
        cache[id] = c
    elseif browser and not c.browser then
        c.browser = browser
    end
    return c
end

-- stamina / tired / dead flag: every SELECT_EVERY frames (the tired timer is extrapolated in between)
local function refresh(c, now)
    if not valid(c.go) then c.dead, c.gone = true, true; return end   -- destroyed (area load): no call into it
    local cond = c.cond
    if cond then
        local st, mx = num(cond:call("get_Stamina")), num(cond:call("get_DefaultStamina"))
        if st and mx and mx > 0 then
            c.st, c.st_max, c.has_st = st, mx, true
            if cond:call("get_IsActive") == true then
                local len, el = num(cond:call("get_ActivateTime")), num(cond:call("get_CurrentTimer"))
                if len and len > 0 and el and el >= 0 then
                    c.tired, c.tlen, c.tl, c.tl_at = true, len, len - el, now
                else
                    c.tired = false
                end
            else
                c.tired = false
            end
        end
    end
    local ang = c.anger
    c.angry = ang ~= nil and ang:call("get_IsActive") == true
    for i, def in ipairs(M.AILMENTS) do
        local a, objs = c.ail[i], c.ail_obj[i]
        local on, f, left, len = false, 0.0, 0.0, 0.0
        if not (def.buildup_only and c.tired) then
            for j = 1, #objs do
                local o = objs[j]
                if o:call("get_IsActive") == true then
                    if not (def.buildup_only or def.instant) then
                        local d, el = num(o:call("get_ActivateTime")), num(o:call("get_CurrentTimer"))
                        local l = (d and d > 0 and el and el >= 0) and math.max(0.0, d - el) or 0.0
                        if not on or l > left then on, left, len = true, l, d or 0.0 end
                    end
                elseif not on then
                    local v, lim = num(o:call("get_Value")), num(o:call("get_LimitValue"))
                    if v and lim and lim > 0 and v > 0 then
                        local x = v / lim
                        if x > 1.0 then x = 1.0 end
                        if x > f then f = x end
                    end
                end
            end
        end
        a.on, a.f, a.left, a.len, a.at = on, on and 1.0 or f, left, len, now
    end
    if c.name == nil then c.name = read_name(c, c.browser) end
    local b = c.browser
    c.dead = false
    if b then
        -- the browser's own validity first (as src_lock does): get_IsDie on a browser whose character is gone faults
        if b:call("get_IsCharacterValid") ~= true then c.dead = true; return end
        if b:call("get_IsDie") == true or b:call("get_IsCapture") == true then c.dead = true end
    end
    -- capture threshold (see M.capture_mark)
    local en = b ~= nil and b:call("get_IsEnableCapture") == true
    local hm = c.hm
    local hp, mx = num(hm:call("get_Health")), num(hm:call("get_MaxHealth"))
    if hp and mx and mx > 0 then
        local hpf = hp / mx
        if en then
            if not c.cap_t then
                c.cap_t = M.capture_mark(hpf, c.cap_prev)
                -- once per monster: the readings around the flip, to compare with the wiki's thresholds (Nerscylla
                -- 2026-12-13: marked at 30 %, the wiki says 20 %)
                if log and log.info then
                    log.info(("[DHW] capturable: %s at %.1f %% HP (last not capturable: %s), mark at %.0f %%"):format(
                        c.name or "?", hpf * 100, c.cap_prev and ("%.1f %%"):format(c.cap_prev * 100) or "not seen",
                        c.cap_t * 100))
                end
            end
        else
            c.cap_prev = hpf
        end
    end
    c.cap_on = en and c.cap_t ~= nil
end

-- ---------------------------------------------------------------- the three sources of a selection
-- each returns (enemy, browser) or nil; a source never returns a dead / captured / invalid monster
local function src_lock(now)
    local mgr = sdk.get_managed_singleton("app.CameraManager")
    local camera = mgr and mgr:get_field("_MasterPlCamera")
    local b = camera and camera:call("get_LockTarget")
    if not b or b:call("get_IsCharacterValid") ~= true or b:call("get_IsDie") == true or b:call("get_IsCapture") == true then return nil end
    local ctx = b:call("get_EmContext")
    if not ctx or ctx:call("get_IsBoss") ~= true then return nil end
    local info = camera:call("get_LockTargetInfo")
    if not info or info:call("get_CharacterValid") ~= true then return nil end
    local enemy = info:call("get_Character")
    if not enemy then return nil end
    return enemy, b
end

-- alive = HP left and neither dead nor captured (a captured monster keeps its HP)
local function alive(enemy)
    local hm = enemy:call("get_HealthMgr")
    local hp = hm and num(hm:call("get_Health"))
    if hp == nil or hp <= 0 then return false end
    local b = browser_of(enemy)
    return not (b and (b:call("get_IsDie") == true or b:call("get_IsCapture") == true))
end

local function src_hit(now)
    if hit_enemy ~= nil and now - hit_t > HIT_KEEP_S then hit_enemy = nil end     -- don't keep the object referenced
    if hit_enemy == nil then return nil end
    if not valid(hit_go) then hit_enemy, hit_go = nil, nil; return nil end   -- destroyed since the hit
    if not alive(hit_enemy) then return nil end
    return hit_enemy, nil
end

local function src_combat(now)
    local pm = sdk.get_managed_singleton("app.PlayerManager")
    local info = pm and pm:call("getMasterPlayer")
    local ch = info and info:call("get_Character")
    local list = ch and ch:call("get_CombatEnemyList")
    local n = list and num(list:call("get_Count")) or 0
    if n <= 0 then return nil end
    PM_T = PM_T or sdk.find_type_definition("app.TargetAccessKeyUtil")
    local m = PM_T and (PM_T:get_method("getEnemyCharacter(app.TARGET_ACCESS_KEY, System.Boolean)"))
    if not m then return nil end
    for i = 0, n - 1 do
        local key = list:call("get_Item(System.Int32)", i)
        local enemy = key and m:call(nil, key, false)
        if enemy and is_boss(enemy) and alive(enemy) then return enemy, nil end
    end
    return nil
end

M.src = { lock = src_lock, hit = src_hit, combat = src_combat }

-- lock-on > the monster hit last (within 15 s) > the first large monster of the combat list > none
-- A source that raises counts as "nothing" (the next one is tried) and is logged once.
local function try_src(name, fn, now)
    local ok, e, b = pcall(fn, now)
    if ok then return e, b end
    warn_once("src_" .. name, "monster bar: the " .. name .. " read failed: " .. tostring(e))
    return nil, nil
end

function M.select(now)
    local src = M.src
    local e, b = try_src("lock-on", src.lock, now)
    if e then return e, b, "lock-on" end
    e = try_src("last-hit", src.hit, now)
    if e then return e, nil, "last hit" end
    e = try_src("combat-list", src.combat, now)
    if e then return e, nil, "combat list" end
    return nil, nil, "none"
end

function M.cache_size()      -- tests
    local n = 0
    for _ in pairs(cache) do n = n + 1 end
    return n
end

function M.note_hit(enemy, t)
    hit_enemy, hit_t = enemy, t
    hit_go = enemy and go_of(enemy) or nil   -- valid at hit time
end

function M.reset()
    cache, cur, cur_dead_t = {}, nil, nil
    hit_enemy, hit_t, hit_go = nil, -100.0, nil
    next_sel = 0
    M.status_text = "none"
end

function M.retry()
    M.failed, M.fails = false, 0
    warned = {}
end

local function scene_changed()
    SM = SM or sdk.get_native_singleton("via.SceneManager")
    SMT = SMT or sdk.find_type_definition("via.SceneManager")
    local scene = sdk.call_native_func(SM, SMT, "get_CurrentScene()")
    local a = scene and scene:get_address()
    if a ~= scene_addr then
        local was = scene_addr
        scene_addr = a
        return was ~= nil
    end
    return false
end

local source_of = "none"
local function reselect(now)
    if scene_changed() then M.reset() end
    -- 2026-12-16 (0.2.1): the 60 s cache prune runs before the early returns below (it was skipped with no monster selected
    -- or while a dying one stayed up, so entries of earlier monsters kept their objects alive)
    for k, e in pairs(cache) do
        if e ~= cur and now - e.used > FORGET_S then cache[k] = nil end
    end
    local enemy, browser, why = M.select(now)
    if cur and cur_dead_t and now - cur_dead_t < DEAD_KEEP_S then return end   -- the dying monster stays up
    if not enemy then
        cur, cur_dead_t, source_of = nil, nil, "none"
        return
    end
    local id = addr_of(enemy)
    if cur == nil or cur.id ~= id then
        cur = entry_for(enemy, browser)
        cur_dead_t = nil
        if cur then refresh(cur, now) end
    elseif browser and not cur.browser then
        cur.browser = browser
    end
    if cur then cur.used = now end
    source_of = why
end

M.fails = 0            -- failed reads in a row (M.retry starts it over)

local function read_inner(inp, now)
    frame_n = frame_n + 1
    if frame_n >= next_sel then
        next_sel = frame_n + SELECT_EVERY
        -- refresh first: a capture is only seen here (HP stays up), and the sources skip a captured monster, so a
        -- reselect before it would drop the bar at once instead of draining it
        if cur then
            refresh(cur, now)
            if cur.dead and not cur_dead_t then cur_dead_t = now end
        end
        reselect(now)      -- refreshes a newly selected monster itself
    end
    local c = cur
    if not c then return false end
    -- every frame, before touching the monster: one get_Valid on its GameObject (an area load destroys it mid-selection)
    if not valid(c.go) then
        cache[c.id] = nil
        cur, cur_dead_t = nil, nil
        return false
    end
    local hm = c.hm
    local hp, mx = num(hm:call("get_Health")), num(hm:call("get_MaxHealth"))
    if not (hp and mx) or mx <= 0 then return false end
    local dead = c.dead or hp <= 0
    if dead and not cur_dead_t then cur_dead_t = now end
    inp.id, inp.hp, inp.hp_max, inp.dead = c.id, hp, mx, dead
    inp.has_st, inp.st, inp.st_max = c.has_st, c.st, c.st_max
    inp.tired, inp.tired_len = c.tired, c.tlen
    inp.angry = c.angry
    inp.tired_left = c.tired and math.max(0.0, c.tl - (now - c.tl_at)) or 0.0
    inp.name = c.name or ""
    inp.ail = c.ail   -- the entry's own tables (no copy); hud_boss extrapolates the timers from .at
    inp.cap_on, inp.cap_t = c.cap_on == true, c.cap_t or 0.0
    M.status_text = nil
    st_src, st_name, st_hp, st_mx = source_of, inp.name, hp, mx
    return true
end

-- the menu's status line (formatted only when asked: the menu is open)
function M.status()
    if M.status_text then return M.status_text end
    return string.format("%s: %s (%.0f / %.0f)", st_src, st_name ~= "" and st_name or "?", st_hp, st_mx)
end

function M.read(inp, now)
    if M.failed then inp.ok = false; return false end
    local ok, res = pcall(read_inner, inp, now)
    if ok then
        M.fails = 0
        inp.ok = res
        if not res and not cur then M.status_text = "none" end
        return res
    end
    inp.ok = false
    cur, cur_dead_t = nil, nil
    cache = {}
    next_sel = 0
    M.fails = M.fails + 1
    M.status_text = "read failed"
    if M.fails >= FAIL_MAX then
        M.failed = true
        M.status_text = "failed"
        warn_once("read", "monster bar: reading the monster failed " .. FAIL_MAX .. " frames in a row, bar off: " .. tostring(res))
    end
    return false
end

-- ---------------------------------------------------------------- WildsHUD's own monster bars (read-only)
local CONFIG = "WildsHUD/config.json"
function M.wildshud_on()
    if not (json and json.load_file) then return false end
    local ok, t = pcall(json.load_file, CONFIG)
    if not ok or type(t) ~= "table" then return false end
    return t.monster_hp_enabled == true or t.monster_stamina_enabled == true
end

return M
