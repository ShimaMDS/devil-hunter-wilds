-- Devil Hunter - Wilds: all game access (hunter, hits, actions, reactions, quest, weapon type).
-- Every engine call used here is listed in docs\game-facts.md. Nothing else in the mod touches the engine except
-- turbo.lua (hunter speed) and announcer.lua (audio plugin). Failing calls are pcall'd; a feature that fails logs once.
--
-- M.init(cb) wires the hooks; cb = { hit = fn(rec), action = fn(id, name), cart = fn(), quest_start = fn(),
-- quest_end = fn(), counter = fn() }, all optional. cb.counter: the master's dodge-read counter landed
-- (app.cHunterSkill.damageMikiriSuccess: LS Foresight Slash and Iai Spirit Slash counters, 2026-12-13 in game; it
-- did not fire on a whiffed Foresight Slash, plain dodges or perfect guards). cb.offset(state): the master's offset
-- won (app.cHunterWeaponHandlingBase.onParrySuccess(HunterDef.PARRY_STATE): GS Offset Rising Slash 2026-12-13, with
-- the hit's parry 200 and cParrySlashHitL after; not on perfect guards or on rising slashes that missed the timing). M.poll(t) runs once per frame (t = game time in seconds).
-- After a poll: M.reaction (nil / "none" / "knockdown" / "caught"), M.alive, M.took_damage (set by evHit_Damage, cleared
-- by M.take_damage()).

local M = {}

M.t = 0.0
M.hunter, M.addr, M.base = nil, nil, nil
M.action, M.action_name = nil, nil
M.reaction, M.alive = nil, true
M.in_quest = false
M.active = true   -- 2026-12-16 (0.2.1): set every frame by the main script's frame() (false while the mod is disabled): the hit hooks return at once
M.damage_pending = false
M.stats = { hits = 0, taken = 0, ignored_not_master = 0, ignored_not_monster = 0 }
M.multihit = nil   -- set by the main script: function(hit, attack_data) (multihit.lua), nil = off
M.hooks_ok = false
M.rec = {  -- the one table handed to cb.hit; fields as in docs\spec-b2.md
    weapon = 0, action = 0, action_name = "", attack = 0, resource = 0, mv = 0.0, parry = 0.0, shell = false,
    shell_name = "",  -- the attack owner's GameObject name (bowgun ammo: "WpGunShell_ShotGun", ...); "" if none
    gauge = -1,       -- the weapon's own gauge level (CB: phial gauge SWORD_ENERGY_STATE 0..3; score.GAUGE); -1 = none
    damage = 0.0, large = false, t = 0.0,
}

local cb = {}
local warned = {}
local function warn_once(key, msg)
    if warned[key] then return end
    warned[key] = true
    if log and log.error then log.error("[DHW] " .. msg) end
end
M.warn_once = warn_once

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

-- ------------------------------------------------------------------ pure helpers (tested)

-- Hunter reaction from the action class name (without the "app." prefix):
-- "knockdown" / "caught" / "none" (a reaction that costs nothing by itself) / "cart" / false (not a reaction).
-- Any action set counts: with the weapon drawn the reactions are the weapon's own classes (Wp03Action.cDamageSmashLeft,
-- Wp03Action.cSmashSmallLandBack ...; seen in probe.log 2026-12-09), sheathed they are PlayerCommonAction's. The first
-- version matched PlayerCommonAction only, so drawn-weapon knockdowns never cost rank.
local function in_set(name, cls) return name:find("^%w+Action%." .. cls) ~= nil end
function M.classify(name)
    if type(name) ~= "string" then return false end
    if in_set(name, "cDie") then return "cart" end
    if in_set(name, "cDamageSmash") or in_set(name, "cLandSmash") or in_set(name, "cSmashSmallLand")
        or in_set(name, "cDamageBlow") or in_set(name, "cDamageFly") then
        return "knockdown"
    end
    if in_set(name, "cDamageCatch") then return "caught" end
    if in_set(name, "cDamage") or in_set(name, "cBattleRideDamage") or in_set(name, "cBattleRideEndureDamage") then
        return "none"
    end
    return false
end

-- Charging a big attack (the user, 2026-12-09, after a Great Sword hunt: "a slight grace period when charging and
-- getting hit"): a weapon action whose class ends in "Charge" (GS cCharge / cStrongCharge / cSpiritCharge /
-- cIdleToCharge / cParryCharge, seen in probe.log) or the GS shoulder tackle.
function M.is_charge(name)
    if type(name) ~= "string" then return false end
    return name:find("^Wp%d+Action%.c%w*Charge$") ~= nil or name:find("^Wp%d+Action%.cTackle") ~= nil
end
M.CHARGE_RECENT_S = 0.25
M.charge_t = -100.0
-- true while charging, or within CHARGE_RECENT_S of it (the hit may land as the action changes)
function M.charging()
    return M.t - M.charge_t <= M.CHARGE_RECENT_S
end

-- Enum name (app.WeaponDef.TYPE member) -> the short weapon key used by score.lua and the tuning.
-- Wilds' INTERNAL enum names (seen in game 2026-12-09) are not the English ones: LONG_SWORD is the Great Sword and
-- TACHI the Long Sword, WHISTLE the Hunting Horn, ROD the Insect Glaive. Exact internal names first.
local INTERNAL = {
    LONGSWORD = "GS", SHORTSWORD = "SnS", TWINSWORD = "DB", TACHI = "LS", HAMMER = "Hammer", WHISTLE = "HH",
    LANCE = "Lance", GUNLANCE = "GL", SLASHAXE = "SA", CHARGEAXE = "CB", ROD = "IG", BOW = "Bow",
    HEAVYBOWGUN = "HBG", LIGHTBOWGUN = "LBG",
}
local function key_of_name(n)
    n = tostring(n):upper():gsub("[^A-Z]", "")  -- letters only: drops "_", digits, spaces
    if INTERNAL[n] then return INTERNAL[n] end
    if n:find("LONGSWORD") or n == "LS" then return "LS" end
    if n:find("GREATSWORD") or n == "GS" then return "GS" end
    if n:find("SHORTSWORD") or n:find("SWORDANDSHIELD") or n == "SWORD" or n == "SNS" then return "SnS" end
    if n:find("DUAL") or n:find("TWIN") or n == "DB" then return "DB" end
    if n:find("HAMMER") then return "Hammer" end
    if n:find("HORN") or n == "HH" then return "HH" end
    if n:find("GUNLANCE") or n == "GL" then return "GL" end
    if n:find("LANCE") then return "Lance" end
    if n:find("SLASHAXE") or n:find("SWITCHAXE") or n == "SA" then return "SA" end
    if n:find("CHARGE") or n == "CB" then return "CB" end
    if n:find("ROD") or n:find("INSECT") or n:find("GLAIVE") or n == "IG" then return "IG" end
    if n:find("LIGHT") and n:find("BOW") then return "LBG" end
    if n:find("HEAVY") and n:find("BOW") then return "HBG" end
    if n:find("BOW") then return "Bow" end
    return nil
end
M.key_of_name = key_of_name

-- Expected order (spec): checked against the real enum at init, and used when the enum can't be read.
M.default_weapon_keys = { [0] = "GS", "SnS", "DB", "LS", "Hammer", "HH", "Lance", "GL", "SA", "CB", "IG", "Bow", "HBG", "LBG" }
M.weapon_keys = {}
for k, v in pairs(M.default_weapon_keys) do M.weapon_keys[k] = v end
M.weapon_enum_log = ""

function M.weapon_key(n)
    return M.weapon_keys[n] or "?"
end

-- ------------------------------------------------------------------ engine handles (set in init)

local ACTION_ID, HC_TD, UP_M, EC_TYPE
local mm_cache = nil
local last_resolve = -100.0
local cat_name = {}      -- action id -> class name (without "app."), cleared when the weapon changes
local cat_react = {}     -- action id -> classify() result
local cat_charge = {}    -- action id -> is_charge() result
local cur_wp = nil
local frame_n = 0
local q_play, q_end = false, false
local pm_cache

function M.now()
    if UP_M then
        local v = try(UP_M.call, UP_M, nil)
        if type(v) == "number" then return v end
    end
    return os.clock()
end

-- the hunter's HP manager (Sovereign_AVM's Condition_HP.lua: get_HunterHealth() -> get_HealthMgr() -> get_Health())
local function health_mgr_of(ch)
    local hh = ch:call("get_HunterHealth")
    return hh and hh:call("get_HealthMgr") or nil
end

local function resolve_master()
    local pm = sdk.get_managed_singleton("app.PlayerManager")
    local info = pm and pm:call("getMasterPlayer")
    local ch = info and info:call("get_Character")
    if not ch then return nil end
    M.base = ch:call("get_BaseActionController")
    M.addr = ch:get_address()
    M.hunter = ch
    M.health_mgr = try(health_mgr_of, ch)
    local w = ch:call("get_Weapon")
    local wp = w and try(w.get_field, w, "_WpType")
    if wp ~= cur_wp then
        cur_wp = wp
        cat_name, cat_react, cat_charge = {}, {}, {}  -- the same action id can name another class on another weapon
    end
    return ch
end

-- The master hunter (app.HunterCharacter), re-resolved every 2 s, or every 0.5 s while there is none.
function M.master()
    local age = M.t - last_resolve
    if M.hunter and age < 2.0 then return M.hunter end
    if not M.hunter and age < 0.5 then return nil end
    last_resolve = M.t
    local ok, ch = pcall(resolve_master)
    if not ok or not ch then
        M.hunter, M.addr, M.base = nil, nil, nil
        if not ok then warn_once("master", "master hunter lookup failed: " .. tostring(ch)) end
        return nil
    end
    return ch
end

local function is_master(h)
    if h == nil then return false end
    M.master()
    return M.addr ~= nil and h:get_address() == M.addr
end

-- id and class name of the base action (name cached per id)
local function read_action(base)
    local idobj = base:call("get_CurrentActionID")
    if idobj == nil then return nil, nil end
    local c = sdk.get_native_field(idobj, ACTION_ID, "_Category")
    local i = sdk.get_native_field(idobj, ACTION_ID, "_Index")
    if c == nil or i == nil then return nil, nil end
    local id = c * 100000 + i
    local name = cat_name[id]
    if name == nil then
        local act = base:call("get_CurrentAction")
        local full = act and try(function() return act:get_type_definition():get_full_name() end) or "?"
        name = full:gsub("^app%.", "")
        cat_name[id] = name
        cat_react[id] = M.classify(name)
    end
    return id, name
end

-- ------------------------------------------------------------------ hit hooks

local function owner_is_boss(hit)
    local owner = hit:call("get_DamageOwner")
    local comp = owner and owner:call("getComponent(System.Type)", EC_TYPE)
    local ctx = comp and comp:get_field("_Context")
    local em = ctx and ctx:get_field("_Em")
    if em ~= nil and em:call("get_IsBoss") == true then
        M.boss_hit, M.boss_hit_t = comp, M.t      -- the monster bar's "hit last" source (boss_game.note_hit)
        return true
    end
    return false
end

local function on_hit_hook(args)
    if not M.active then return end   -- 2026-12-16 (0.2.1): the mod is disabled: no work in the hook
    if not cb.hit then return end
    local ok, err = pcall(function()
        local hunter = sdk.to_managed_object(args[2])
        if not is_master(hunter) then M.stats.ignored_not_master = M.stats.ignored_not_master + 1; return end
        local hit = sdk.to_managed_object(args[3])
        local ad = hit:get_field("<AttackData>k__BackingField")
        if M.multihit then
            local okm, errm = pcall(M.multihit, hit, ad)
            if not okm then warn_once("multihit", "fair multi-hits failed: " .. tostring(errm)) end
        end
        local dd = hit:call("get_DamageData")
        if dd == nil or dd:get_type_definition():get_full_name() ~= "app.cDamageParamEm" then
            M.stats.ignored_not_monster = M.stats.ignored_not_monster + 1
            return
        end
        local r = M.rec
        local w = hunter:call("get_Weapon")
        r.weapon = w and w:get_field("_WpType") or -1
        r.gauge = -1
        if r.weapon == 9 then  -- Charge Blade phial gauge (app.cHunterWp09Handling, bridge 2026-12-13)
            local wh = hunter:call("get_WeaponHandling")
            r.gauge = wh and tonumber(try(function() return wh:call("get_SwordEnergyState") end)) or -1
        end
        local base = M.base
        local id, name = nil, nil
        if base then id, name = read_action(base) end
        r.action, r.action_name = id or -1, name or "?"
        local ai = hit:call("get_AttackIndex")
        r.attack = ai and ai._Index or -1
        r.resource = ai and ai._Resource or -1
        r.mv = ad and tonumber(ad:get_field("_Attack")) or 0.0
        r.parry = ad and tonumber(ad:get_field("_ParryDamage")) or 0.0
        local ao = hit:call("get_AttackOwner")
        local aname = ao and ao:call("get_Name")
        r.shell = ao ~= nil and aname ~= "MasterPlayer"
        r.shell_name = aname or ""
        r.damage = tonumber(dd:get_field("FinalDamage")) or 0.0
        r.large = try(owner_is_boss, hit) == true
        r.t = M.t
        M.stats.hits = M.stats.hits + 1
        M.bgm.hit = true   -- full combat for the music
        cb.hit(r)
    end)
    if not ok then warn_once("hit", "hit hook failed: " .. tostring(err)) end
end

-- A damaging hit taken = a contact (this hook) and an HP drop within DAMAGE_WINDOW_S of each other (poll_hp). The hook
-- alone isn't enough: it fires for contacts that do no damage too, and in Wilds get_DamageData() is nil on every hit
-- the hunter takes (255 of 255 in probe.log, carts included), so the first version never saw a damaging hit. An HP drop
-- with no contact (poison, fire, blight) is not a hit.
M.DAMAGE_WINDOW_S = 0.5
M.contact_t, M.hp_drop_t, M.last_hp = -100.0, -100.0, nil

local function on_taken_hook(args)
    if not M.active then return end   -- 2026-12-16 (0.2.1): the mod is disabled: no work in the hook
    local ok, err = pcall(function()
        local hunter = sdk.to_managed_object(args[2])
        if not is_master(hunter) then return end
        local hit = sdk.to_managed_object(args[3])
        M.contact_t = M.t
        M.bgm.hit = true
        if hit:call("get_DamageData") ~= nil then  -- if a build ever carries it: counts at once
            M.damage_pending = true
            M.stats.taken = M.stats.taken + 1
            M.contact_t, M.hp_drop_t = -100.0, -100.0
        end
    end)
    if not ok then warn_once("taken", "damage hook failed: " .. tostring(err)) end
end

-- per frame: HP fell? pair it with a contact (either order) into one damaging hit
local function poll_hp()
    local hm = M.health_mgr
    local hp = hm and try(hm.call, hm, "get_Health")
    if type(hp) ~= "number" then M.last_hp = nil; return end
    if M.last_hp and hp < M.last_hp - 0.01 then M.hp_drop_t = M.t end
    M.last_hp = hp
    if M.contact_t > -100.0 and M.hp_drop_t > -100.0 and math.abs(M.contact_t - M.hp_drop_t) <= M.DAMAGE_WINDOW_S then
        M.damage_pending = true
        M.stats.taken = M.stats.taken + 1
        M.contact_t, M.hp_drop_t = -100.0, -100.0   -- one hit, counted once
    elseif M.t - M.contact_t > M.DAMAGE_WINDOW_S and M.t - M.hp_drop_t > M.DAMAGE_WINDOW_S then
        M.contact_t, M.hp_drop_t = -100.0, -100.0   -- unpaired and stale
    end
end

-- true once per damaging hit taken (for the "every damaging hit" penalty option)
function M.take_damage()
    if M.damage_pending then M.damage_pending = false; return true end
    return false
end

-- damageMikiriSuccess(HunterCharacter, cAttackParamBase, bool, bool) on app.cHunterSkill: only the master's skill
-- object counts (its address from HunterCharacter.get_HunterSkill, refreshed when the master changes)
local skill_owner, skill_addr = nil, nil
local function master_skill_addr()
    local h = M.master()
    if not h then return nil end
    if skill_owner ~= M.addr then
        local sk = try(function() return h:call("get_HunterSkill") end)
        skill_owner, skill_addr = M.addr, sk and sk:get_address() or nil
    end
    return skill_addr
end
local function on_mikiri_hook(args)
    if not cb.counter then return end
    local ok, err = pcall(function()
        local a = master_skill_addr()
        if a and sdk.to_int64(args[2]) == a then cb.counter() end
    end)
    if not ok then warn_once("mikiri", "counter hook failed: " .. tostring(err)) end
end

local function on_parry_success_hook(args)
    if not cb.offset then return end
    local ok, err = pcall(function()
        local wh = sdk.to_managed_object(args[2])
        if wh and is_master(wh:call("get_Hunter")) then cb.offset(sdk.to_int64(args[3]) & 0xFFFFFFFF) end
    end)
    if not ok then warn_once("parry_success", "offset hook failed: " .. tostring(err)) end
end

local function hook(td, name, pre)
    local m = td and (td:get_method(name) or td:get_method(name:match("^[^(]+")))
    if not m then warn_once("hook:" .. name, "hook target missing: " .. name); return false end
    sdk.hook(m, pre, nil)
    return true
end

-- ------------------------------------------------------------------ weapon enum

local function read_weapon_enum()
    local td = sdk.find_type_definition("app.WeaponDef.TYPE")
    if not td then warn_once("wenum", "app.WeaponDef.TYPE not found, using the expected weapon order"); return end
    local keys, parts, n = {}, {}, 0
    for _, f in ipairs(td:get_fields() or {}) do
        if f:is_static() then
            local nm = f:get_name()
            local v = try(f.get_data, f, nil)
            if type(v) == "number" then
                local k = key_of_name(nm)
                parts[#parts + 1] = v .. "=" .. nm .. (k and ("(" .. k .. ")") or "")
                if k then keys[v] = k; n = n + 1 end
            end
        end
    end
    M.weapon_enum_log = table.concat(parts, " ")
    if n >= 10 then M.weapon_keys = keys end
    if log and log.info then log.info("[DHW] weapon enum: " .. M.weapon_enum_log) end
    for v, k in pairs(M.default_weapon_keys) do  -- say so when the real enum differs from the spec's expectation
        if M.weapon_keys[v] ~= k then warn_once("wenum_diff", "weapon enum differs from the expected order: " .. M.weapon_enum_log); break end
    end
end

-- ------------------------------------------------------------------ init, per-frame poll

function M.init(callbacks)
    cb = callbacks or {}
    ACTION_ID = sdk.find_type_definition("ace.ACTION_ID")
    HC_TD = sdk.find_type_definition("app.HunterCharacter")
    local app = sdk.find_type_definition("via.Application")
    UP_M = app and app:get_method("get_UpTimeSecond()")
    EC_TYPE = sdk.typeof("app.EnemyCharacter")
    pcall(read_weapon_enum)
    local a = hook(HC_TD, "evHit_AttackPostProcess(app.HitInfo)", on_hit_hook)
    local b = hook(HC_TD, "evHit_Damage(app.HitInfo)", on_taken_hook)
    M.hooks_ok = a and b
    hook(sdk.find_type_definition("app.cHunterSkill"), "damageMikiriSuccess", on_mikiri_hook)  -- optional: bonuses only
    hook(sdk.find_type_definition("app.cHunterWeaponHandlingBase"), "onParrySuccess", on_parry_success_hook)
    -- A weapon handler that declares its own onParrySuccess replaces the base one, so the base hook never sees it:
    -- the Heavy Bowgun's (cHunterWp12Handling) does, and its won Wyverncounter paid nothing (2026-12-14). Hook every
    -- override too; if an override also calls the base, the offset bonus window (1 s) pays once.
    M.parry_overrides = {}
    for i = 0, 13 do
        local ok, err = pcall(function()
            local td = sdk.find_type_definition(string.format("app.cHunterWp%02dHandling", i))
            if not (td and td.get_methods) then return end
            for _, m in ipairs(td:get_methods() or {}) do
                if m:get_name() == "onParrySuccess" and m:get_declaring_type() == td then
                    sdk.hook(m, on_parry_success_hook, nil)
                    M.parry_overrides[#M.parry_overrides + 1] = i
                end
            end
        end)
        if not ok then warn_once("parry_override", "onParrySuccess override hook failed: " .. tostring(err)) end
    end
    if log and log.info then log.info("[DHW] onParrySuccess overrides hooked: Wp" .. table.concat(M.parry_overrides, ", Wp")) end
end

local function poll_action()
    local h = M.master()
    if not h or not M.base then return end
    local id, name = read_action(M.base)
    if id ~= nil then
        local ch = cat_charge[id]
        if ch == nil then ch = M.is_charge(name); cat_charge[id] = ch end
        if ch then M.charge_t = M.t end
    end
    if id == nil or id == M.action then return end
    M.action, M.action_name = id, name
    local kind = cat_react[id]
    if kind == "cart" then
        if M.alive then
            M.alive = false
            if cb.cart then cb.cart() end
        end
        M.reaction = nil
    else
        M.alive = true
        M.reaction = kind or nil
    end
    if cb.action then cb.action(id, name) end
end

local function poll_quest()
    local mm = sdk.get_managed_singleton("app.MissionManager")
    if not mm then return end
    local play = try(mm.call, mm, "get_IsPlayingQuest") == true  -- a failing getter counts as false
    local fin = try(mm.call, mm, "get_IsQuestEndShowing") == true
    -- 2026-12-16 (0.2.1): a quest edge or IsPlayingQuest falling forces a re-resolve of the hunter (and its health manager):
    -- the cache was kept across loads (a stale hunter for up to 2 s, or longer on a failed lookup).
    local function drop_hunter()
        last_resolve = -100.0
        M.hunter, M.addr, M.base, M.health_mgr = nil, nil, nil, nil
    end
    if play and not q_play then drop_hunter(); M.in_quest = true; if cb.quest_start then cb.quest_start() end end
    if fin and not q_end then drop_hunter(); M.in_quest = false; if cb.quest_end then cb.quest_end() end end
    -- 2026-12-16 (0.2.1): a quest left without the end screen (abandon / return) never set in_quest false; no quest_end here
    if q_play and not play then drop_hunter(); M.in_quest = false end
    q_play, q_end = play, fin
    -- 0.2.4 (2026-12-22): look the hunter up again at once. The one frame without a hunter ended Devil Trigger when a
    -- field hunt became a quest mid-fight, and made Turbo take its own speed for the game's (x1.2 on x1.2 at every edge).
    if last_resolve == -100.0 then M.master() end
end

-- Other real people in the session (game-facts: their hunters' GameObjects are "Player_Replica_N"; isMultiplay is also
-- true with AI support hunters only, so it can't be used). Counted by name, so AI support hunters never count.
M.others = 0
M.PEOPLE_FULL_EVERY = 10   -- polls (of 60 frames): a full recount at least this often even if the count is unchanged
local people_n, people_polls = -1, 0
local function poll_people()
    local pm = sdk.get_managed_singleton("app.PlayerManager")
    if not pm then M.others, people_n = 0, -1; return end
    local n = tonumber(try(pm.call, pm, "get_InstancedPlayerNum")) or 0
    -- A full Grand Hub has many players and the walk below makes 4 calls each (a once-a-second spike; a player
    -- reported hub fps loss, 2026-12-16): walk only when the count changed, or every PEOPLE_FULL_EVERY polls.
    people_polls = people_polls + 1
    if n == people_n and people_polls < M.PEOPLE_FULL_EVERY then return end
    people_n, people_polls = n, 0
    local count = 0
    -- Only the slots the game reports: getInstancedPlayer(i) past InstancedPlayerNum is an access violation inside the
    -- game (REFramework catches it; 3 per second with the old max(n, 4), suspected in a stuck quest load 2026-12-09).
    for i = 0, n - 1 do
        local info = try(pm.call, pm, "getInstancedPlayer", i)
        local ch = info and try(info.call, info, "get_Character")
        local go = ch and try(ch.call, ch, "get_GameObject")
        local name = go and try(go.call, go, "get_Name")
        if type(name) == "string" and name:find("Player_Replica", 1, true) == 1 then count = count + 1 end
    end
    M.others = count
end

-- The current stage (0.2.3, 2026-12-16): app.MasterFieldManager:get_CurrentStageNumber(), measured in game 2026-12-16
-- 23:28: the Grand Hub = 502 (get_CurrentStage returned enum 14 = app.FieldDef.STAGE.ST502). Used only to tell the hub
-- (where the image manager stays lean) from everywhere else. A failing singleton / call (loading screens, title) keeps
-- the previous values: never flips to "not hub" on a failure. Until the first good read (or if a game update breaks
-- the call) in_hub is true: the lean side (0.2.2's VRAM behaviour plus the fight hold), never the 1.2 GB one.
M.HUB_STAGES = { [502] = true }
M.stage, M.in_hub = nil, true
M.STAGE_POLL_S = 1.0
local stage_t = -100.0
local function poll_stage(t)
    if t - stage_t < M.STAGE_POLL_S then return end
    stage_t = t
    local fm = sdk.get_managed_singleton("app.MasterFieldManager")
    if not fm then return end
    local n = try(fm.call, fm, "get_CurrentStageNumber")
    if type(n) ~= "number" then return end
    M.stage, M.in_hub = n, M.HUB_STAGES[n] == true
end

function M.poll(t)
    M.t = t
    frame_n = frame_n + 1
    local oks, errs = pcall(poll_stage, t)
    if not oks then warn_once("stage", "stage poll failed: " .. tostring(errs)) end
    local ok, err = pcall(poll_action)
    if not ok then warn_once("action", "action poll failed: " .. tostring(err)) end
    local okh, errh = pcall(poll_hp)
    if not okh then warn_once("hp", "hunter HP poll failed: " .. tostring(errh)) end
    if frame_n % 15 == 0 then
        local ok2, err2 = pcall(poll_quest)
        if not ok2 then warn_once("quest", "quest poll failed: " .. tostring(err2)) end
    end
    if frame_n % 60 == 0 then
        local ok3, err3 = pcall(poll_people)
        if not ok3 then M.others = 0; warn_once("people", "player count failed: " .. tostring(err3)) end
    end
    local okb, errb = pcall(M.track_battle)
    if not okb then warn_once("battle", "battle state poll failed: " .. tostring(errb)) end
end

-- ------------------------------------------------------------------ Wilds' battle music (B4 part 3)
-- Found in game 2026-12-09 (docs\b4-dmc5-music-research.md §6, hunts 1-2): app.SoundMusicManager:get_BattleMusic() =
-- app.BattleMusicManager; its executeBattleAction(BattleStatus) runs the MusicAction lists of _BattleActionListData
-- (START 0 at engage, END 1 when the fight is over; a Seikret chase runs START again). The battle music is the Wwise
-- state group 4012743689: "battle" at START, "silence" at END. To mute Wilds' battle music we run Wilds' own END action
-- for that group (no invented ids, nothing saved); to give it back, its own START action. The kill jingle and the
-- field / ride states are other groups and are left alone.
M.BGM_GROUP, M.BGM_BATTLE, M.BGM_SILENCE = 4012743689, 2937832959, 3041563226
M.BGM_START, M.BGM_END = 0, 1
M.COMBAT_AFTER_S = 4.0   -- pre-combat -> full combat after this long, or at the first hit landed / taken
M.BGM_POLL_FRAMES = 30   -- IsBattle safety poll (a missed START / END, or the feature switched on mid-fight)

local bgm = {
    battle = false, start_n = 0,       -- Wilds' battle flag (hooks + poll); START count (a new START re-engages)
    hit = false,                        -- a hit landed or taken since the engage
    silenced = false,                   -- our silence action ran since Wilds' last START
    reported = nil, seen_n = 0, engage_t = 0.0, last_frame = -10,
    bm = nil, act = {}, poll_n = 0, hooked = false,
}
M.bgm = bgm

-- Story fights (the user, 2026-12-16): the music went back to its intro again and again until the monster ran away,
-- then behaved. Likely Wilds ending and restarting the battle music during the scripted fight (END / START, or the
-- IsBattle flag dropping), each START a fresh engage. So a drop only becomes an outro after OUTRO_HOLD_S, and a fight
-- that comes back within RESUME_S of an outro carries on in combat instead of restarting the track.
M.OUTRO_HOLD_S = 2.0
M.RESUME_S = 15.0

-- Pure (tested): the music signal for this frame from the battle facts. st = { reported, seen_n, engage_t, drop_t,
-- out_t }, updated in place. Returns "pre" | "combat" | "outro" | nil (no change).
function M.battle_signal(st, battle, start_n, hit, t, combat_after, hold, resume)
    hold = hold or M.OUTRO_HOLD_S
    resume = resume or M.RESUME_S
    if battle then
        st.drop_t = nil   -- back within the hold: the drop never happened
        if st.reported == nil or st.reported == "outro" or start_n ~= st.seen_n then
            if st.reported == "pre" or st.reported == "combat" then  -- a new START mid-fight (Seikret chase): keep going
                st.seen_n = start_n
                return nil
            end
            st.seen_n = start_n
            -- no_resume: a monster was killed or captured in that fight, so this is a new one (the user's side note
            -- 2026-12-16: back-to-back fights must still start from the top with a new pick)
            if st.reported == "outro" and st.out_t and resume > 0 and t - st.out_t <= resume and not st.no_resume then
                st.reported = "combat"   -- the same fight resuming: no intro again
                return "combat"
            end
            st.reported, st.engage_t, st.no_resume = "pre", t, nil
            return "pre"
        end
        if st.reported == "pre" and (hit or t - st.engage_t >= combat_after) then
            st.reported = "combat"
            return "combat"
        end
        return nil
    end
    st.seen_n = start_n
    if st.reported == "pre" or st.reported == "combat" then
        st.drop_t = st.drop_t or t
        if t - st.drop_t < hold then return nil end
        st.reported, st.out_t, st.drop_t = "outro", t, nil
        return "outro"
    end
    return nil
end

-- The main script calls this while the selected monster is dead or captured: the fight it belonged to won't resume.
function M.music_no_resume()
    if not bgm.no_resume and (bgm.reported == "pre" or bgm.reported == "combat" or bgm.reported == "outro") then
        bgm.no_resume = true
        if log and log.info then log.info("[DHW] music signal: monster down, next fight starts fresh") end
    end
end

local function blog(msg)   -- battle-music diagnostics: a few lines per fight
    if log and log.info then log.info(("[DHW] music signal: %s (t %.1f)"):format(msg, M.t or 0)) end
end

local function battle_manager()
    if bgm.bm then return bgm.bm end
    local sm = sdk.get_managed_singleton("app.SoundMusicManager")
    bgm.bm = sm and sm:call("get_BattleMusic") or nil
    return bgm.bm
end

-- Wilds' own MusicAction that sets the battle group to `state`, from the action list of `status` (cached)
local function battle_action(status, state)
    local key = status * 10 + (state == M.BGM_BATTLE and 1 or 0)
    local a = bgm.act[key]
    if a then return a end
    local bm = battle_manager()
    local data = bm and bm:get_field("_BattleActionListData")
    local lists = data and data:get_field("_BattleActionList")
    local arr = lists and lists:get_elements()[status + 1]
    local acts = arr and arr:get_field("_ActionList")
    for _, x in ipairs(acts and acts:get_elements() or {}) do
        if x:get_field("_StateGroupId") == M.BGM_GROUP and x:get_field("_StateId") == state then
            bgm.act[key] = x
            return x
        end
    end
    return nil
end

local function run_battle_action(status, state, what)
    local ok, err = pcall(function()
        local a = battle_action(status, state)
        if not a then error("no " .. what .. " action in Wilds' battle music data") end
        a:call("execute")
    end)
    if not ok then
        bgm.act, bgm.bm = {}, nil   -- re-resolve next time
        warn_once("bgm_" .. what, "Wilds battle music " .. what .. " failed: " .. tostring(err))
    end
    return ok
end

local function on_battle_action(args)
    local st = sdk.to_int64(args[3]) & 0xFFFFFFFF
    if st == M.BGM_START then
        bgm.battle, bgm.start_n, bgm.silenced = true, bgm.start_n + 1, false
        blog("Wilds battle START #" .. bgm.start_n)
    elseif st == M.BGM_END then
        bgm.battle, bgm.silenced = false, false
        blog("Wilds battle END")
    end
end

local function hook_battle_music()
    if bgm.hooked then return true end
    local td = sdk.find_type_definition("app.BattleMusicManager")
    bgm.hooked = hook(td, "executeBattleAction", function(args)
        local ok, err = pcall(on_battle_action, args)
        if not ok then warn_once("bgm_hook", "battle music hook failed: " .. tostring(err)) end
    end)
    return bgm.hooked
end

local function poll_battle_flag()
    bgm.poll_n = bgm.poll_n + 1
    if bgm.poll_n % M.BGM_POLL_FRAMES ~= 1 then return end
    local okb, bm = pcall(battle_manager)
    if not okb or not bm then bgm.bm = nil; return end
    local ok, ib = pcall(bm.call, bm, "get_IsBattle")
    if not ok then bgm.bm = nil; return end
    if ib == true and not bgm.battle then bgm.battle, bgm.start_n = true, bgm.start_n + 1; blog("IsBattle poll -> true")
    elseif ib == false and bgm.battle then bgm.battle, bgm.silenced = false, false; blog("IsBattle poll -> false") end
end

-- Once per poll: Wilds' battle flag (bgm.battle), whether our music is on or not. Until 0.2.4 it was only followed with the
-- music on (off by default), so without it a field hunt that became a quest mid-fight still reset the rank, and the image
-- preload took the start of a fight for calm. A missing hook target is tried again once a second at 60 fps.
M.HOOK_RETRY_FRAMES = 60
function M.track_battle()
    if not bgm.hooked then
        if frame_n < (bgm.hook_next or 0) then return end
        bgm.hook_next = frame_n + M.HOOK_RETRY_FRAMES
        if not hook_battle_music() then return end
    end
    poll_battle_flag()
end

-- Forget what our music was told: the next music_battle() starts from Wilds' current state (a fight that is on engages
-- again). The main script calls it every frame while the music is off, the mod is disabled or the Music test plays.
function M.music_resync()
    bgm.reported, bgm.drop_t, bgm.out_t, bgm.no_resume = nil, nil, nil, nil
end

-- Called every frame by the main script. want_silence: our music is on and can play. Mutes Wilds' battle music while
-- a fight runs (again after each START), and gives it back if the feature is turned off mid-fight.
function M.battle_music_silence(want_silence)
    if not bgm.hooked then return end
    if want_silence and bgm.battle and not bgm.silenced then
        if run_battle_action(M.BGM_END, M.BGM_SILENCE, "silence") then bgm.silenced = true end
    elseif not want_silence and bgm.silenced and bgm.battle then
        run_battle_action(M.BGM_START, M.BGM_BATTLE, "restore")
        bgm.silenced = false
    end
end

-- The battle state for our music, as "pre" | "combat" | "outro", or nil = no change. Call every frame while the music
-- feature is on; a gap of more than one frame (feature was off) starts over from Wilds' current state.
function M.music_battle()
    if not bgm.hooked then return nil end
    if frame_n - bgm.last_frame > 1 then
        if bgm.reported then blog("frame gap of " .. (frame_n - bgm.last_frame) .. ": re-sync") end
        M.music_resync()
    end
    bgm.last_frame = frame_n
    if bgm.reported == nil and not bgm.battle then return nil end
    local was = bgm.reported
    local r = M.battle_signal(bgm, bgm.battle, bgm.start_n, bgm.hit, M.t, M.COMBAT_AFTER_S)
    if r == "pre" then bgm.hit = false end
    if r then blog(r .. (r == "combat" and was == "outro" and " (resumed)" or "")) end
    return r
end

-- ------------------------------------------------------------------ input (Devil Trigger button)

-- The pad held button bits (ace.PadManager -> get_MainPad() -> get_KeyOn(), as tools/bridge/radial_watch.lua reads them).
-- The manager is resolved once and looked up again once per second while it is missing; nil = no pad / no read.
local pad_mgr, pad_try = nil, -100.0
local function find_pad_manager()
    return sdk.get_managed_singleton("ace.PadManager") or sdk.get_managed_singleton("app.PadManager")
end
local function read_pad(mgr)
    local pad = mgr:call("get_MainPad")
    if not pad then pad = mgr:get_field("_MainPad") end
    if not pad then return nil end
    local n = tonumber(pad:call("get_KeyOn"))
    return n and math.floor(n) or nil
end
-- Blocking the DT combo from the game (2026-12-15, the user: "make it so any bindings by the mod block that input
-- in-game"; X alone uses an item, so RB+X for DT also used one). A post-hook on ace.cPadInfo.updateInputFromDevice
-- (the pad's per-frame device read; ~600 calls/s over every pad object) takes the main pad's raw held bits for DHW,
-- then, while every bit of the combo is held, clears the combo bits from the pad's KEY_INFO (_On / _Trigger / _Release /
-- _Repeat, 32-bit words) and keeps clearing them until all of the combo's buttons are let go. Pressing the other
-- button first still reaches the game (it has already seen it alone). Confirmed in game with a bridge test: RB held,
-- X pressed, no item used. Offsets come from the type database at install; if they can't be read, nothing is hooked.
local PB = { combo = 0, installed = false, this = nil, main = nil, main_t = -10.0, masking = false,
             raw = nil, raw_t = -10.0, masked = 0, key = nil, words = nil }
M.pad_block = PB   -- the glue sets PB.combo every frame (0 = don't block)

function M.install_pad_block()
    if PB.installed then return true end
    if not (sdk and sdk.hook and sdk.find_type_definition) then return false end   -- no game (stub tests): quietly off
    local td = sdk.find_type_definition("ace.cPadInfo")
    if not (td and td.get_field and td.get_method) then return false end
    local m = td and td:get_method("updateInputFromDevice")
    local kf = td and td:get_field("_Key")
    local kt = sdk.find_type_definition("ace.cPadInfo.KEY_INFO")
    if not (m and kf and kt) then return false, "ace.cPadInfo.updateInputFromDevice / _Key not found" end
    local words = {}
    for _, n in ipairs({ "_On", "_Trigger", "_Release", "_Repeat" }) do
        local f = kt:get_field(n)
        if not f then return false, "KEY_INFO." .. n .. " not found" end
        words[#words + 1] = f:get_offset_from_fieldptr()
    end
    PB.key, PB.words = kf:get_offset_from_base(), words
    local on_off = PB.key + words[1]
    sdk.hook(m, function(args)
        PB.this = args[2]
    end, function(retval)
        local this = PB.this
        if not this then return retval end
        PB.this = nil
        local t = os.clock()
        if t - PB.main_t > 1.0 then          -- the main pad object, looked up once a second
            PB.main_t = t
            local ok, mgr = pcall(find_pad_manager)
            local pad = ok and mgr and mgr:call("get_MainPad") or nil
            PB.main = pad and pad:get_address() or nil
        end
        if sdk.to_int64(this) ~= PB.main then return retval end
        local pad = sdk.to_managed_object(this)
        if not pad then return retval end
        local on = pad:read_dword(on_off) & 0xffffffff
        PB.raw, PB.raw_t = on, t
        local combo = PB.combo
        if combo == 0 then PB.masking = false; return retval end
        local held = on & combo
        if held == combo then PB.masking = true elseif held == 0 then PB.masking = false end
        if PB.masking then
            for i = 1, #words do
                local o = PB.key + words[i]
                local v = pad:read_dword(o) & 0xffffffff
                if v & combo ~= 0 then pad:write_dword(o, v & ~combo) end
            end
            PB.masked = PB.masked + 1
        end
        return retval
    end)
    PB.installed = true
    return true
end

-- The keyboard key, the same way (2026-12-15; a side agent: the keyboard DT key still reached the game). The game keeps
-- key states in ace.MouseKeyboardManager:get_MainMouseKeyboard() (ace.cMouseKeyboardInfo) ._Keys, a KEY_INFO[] of 106
-- 4-byte records (_On / _Trigger / _Release / _Repeat bools); its static KEYBOARD_KEY_MAP pairs Windows key codes
-- (via.hid.KeyboardKey) with record indices. A post-hook on ace.MouseKeyboardManager.update clears the DT key's record
-- while the key is held and for 2 frames after (so a release doesn't reach the game either). Array data at +0x20 (the
-- count at +0x1C is checked before every write). DHW's own read (reframework:is_key_down) is not affected.
local KB = { vk = 0, installed = false, idx = nil, idx_vk = -1, arr = nil, info = nil, arr_t = -10.0, tail = 0,
             masked = 0, map = nil, mouse = false, mouse_frames = 0 }
M.key_block = KB   -- the glue sets KB.vk every frame (0 = don't block) and KB.mouse (our window is open)
-- The mouse, while our window (F2) is open (2026-12-15, the user: the camera moved and clicks outside the window
-- registered as moves): the same hook clears the mouse button records (KEY_INFO 0-6, MOUSE_KEY_MAP) and zeroes the
-- movement the game reads from cMouseKeyboardInfo: _MouseMovePos (+40), _MouseDeltaPos (+48), _MouseRawDeltaPos (+56)
-- (via.Point = 2 floats) and _MouseWheelDelta (+68). Offsets from the type database at install.
local MOUSE_RECORDS = 7
local MOUSE_ZERO = {}   -- { offset, bytes } filled at install
local SIDES = { [16] = { 160, 161 }, [17] = { 162, 163 }, [18] = { 164, 165 } }   -- Shift / Ctrl / Alt: both sides

local function key_indices(vk)
    if vk == KB.idx_vk then return KB.idx end
    local list = {}
    for _, code in ipairs(SIDES[vk] or { vk }) do
        local i = KB.map[code]
        if i then list[#list + 1] = i end
    end
    KB.idx, KB.idx_vk = (#list > 0) and list or nil, vk
    return KB.idx
end

function M.install_key_block()
    if KB.installed then return true end
    if not (sdk and sdk.hook and sdk.find_type_definition) then return false end
    local mt = sdk.find_type_definition("ace.MouseKeyboardManager")
    local it = sdk.find_type_definition("ace.cMouseKeyboardInfo")
    if not (mt and it and mt.get_method and it.get_field) then return false end
    local m = mt:get_method("update")
    local mf = it:get_field("KEYBOARD_KEY_MAP")
    if not (m and mf) then return false, "MouseKeyboardManager.update / KEYBOARD_KEY_MAP not found" end
    local map = mf:get_data(nil)
    if not map then return false, "KEYBOARD_KEY_MAP is empty" end
    KB.map = {}
    for i = 0, map:get_size() - 1 do
        local e = map:get_element(i)
        local code, idx = e and e:get_field("m_Item1"), e and e:get_field("m_Item2")
        if code and idx then KB.map[tonumber(code)] = tonumber(idx) end
    end
    for _, spec in ipairs({ { "_MouseMovePos", 8 }, { "_MouseDeltaPos", 8 }, { "_MouseRawDeltaPos", 8 },
                            { "_MouseWheelDelta", 4 } }) do
        local f = it:get_field(spec[1])
        if f then MOUSE_ZERO[#MOUSE_ZERO + 1] = { f:get_offset_from_base(), spec[2] } end
    end
    sdk.hook(m, nil, function(retval)
        local vk = KB.vk
        if vk == 0 then KB.tail = 0 end
        if vk == 0 and not KB.mouse then return retval end
        local t = os.clock()
        if t - KB.arr_t > 1.0 then          -- the main keyboard's info and key array, looked up once a second
            KB.arr_t = t
            local ok, info = pcall(function()
                local mgr = sdk.get_managed_singleton("ace.MouseKeyboardManager")
                return mgr and mgr:call("get_MainMouseKeyboard")
            end)
            KB.info = ok and info or nil
            KB.arr = KB.info and KB.info:get_field("_Keys") or nil
        end
        local arr = KB.arr
        if not arr then return retval end
        local n = arr:read_dword(0x1C)
        if KB.mouse and KB.info then        -- our window is open: no clicks, no camera movement, no wheel for the game
            for i = 0, MOUSE_RECORDS - 1 do
                if i < n then arr:write_dword(0x20 + i * 4, 0) end
            end
            for i = 1, #MOUSE_ZERO do
                local z = MOUSE_ZERO[i]
                if z[2] == 8 then KB.info:write_qword(z[1], 0) else KB.info:write_dword(z[1], 0) end
            end
            KB.mouse_frames = KB.mouse_frames + 1
        end
        local idx = vk ~= 0 and key_indices(vk) or nil
        if not idx then return retval end
        local held = false
        for i = 1, #idx do
            if idx[i] < n and arr:read_byte(0x20 + idx[i] * 4) ~= 0 then held = true end
        end
        if held then KB.tail = 2 elseif KB.tail > 0 then KB.tail = KB.tail - 1 end
        if held or KB.tail > 0 then
            for i = 1, #idx do
                if idx[i] < n then arr:write_dword(0x20 + idx[i] * 4, 0) end
            end
            KB.masked = KB.masked + 1
        end
        return retval
    end)
    KB.installed = true
    return true
end

function M.pad_bits(now)
    -- with the blocker installed, the raw bits it took before clearing (the game's own KeyOn no longer has the combo)
    if PB.installed and PB.raw and os.clock() - PB.raw_t < 0.5 then return PB.raw end
    if not pad_mgr then
        if now - pad_try < 1.0 then return nil end
        pad_try = now
        local ok, mgr = pcall(find_pad_manager)
        if not ok or not mgr then
            if not ok then warn_once("pad", "pad manager lookup failed: " .. tostring(mgr)) end
            return nil
        end
        pad_mgr = mgr
    end
    local ok, bits = pcall(read_pad, pad_mgr)
    if not ok then
        warn_once("pad_read", "pad read failed: " .. tostring(bits))
        pad_mgr = nil
        return nil
    end
    return bits
end

-- is the key with this VK code held (reframework:is_key_down); false without the API
function M.key_down(vk)
    local r = reframework
    if not r then return false end
    local ok, d = pcall(r.is_key_down, r, vk)
    if not ok then warn_once("key", "key read failed: " .. tostring(d)); return false end
    return d == true
end

-- is the REFramework menu open (it has focus: no game input)
function M.ui_open()
    local r = reframework
    if not r then return false end
    local ok, d = pcall(r.is_drawing_ui, r)
    return ok and d == true
end

-- Turbo's multiplayer gate (pure, tested): Turbo runs unless it is switched off for multiplayer and other people are in.
function M.turbo_allowed(others, off_in_mp)
    return not (off_in_mp and (others or 0) > 0)
end

return M
