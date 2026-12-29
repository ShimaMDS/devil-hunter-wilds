-- Devil Hunter - Wilds: Devil Trigger's look on the hunter (B5.4, DMC5 first; docs\dmc5-doppelganger-effects.md).
-- DMC5's Doppelganger flame aura rebuilt as Wilds effects by tools\build_dt_aura.py, shipped as loose files under
-- natives\STM\Art\VFX\EffectEditor\DHW\. One effect on the hunter's root object (MasterPlayer): 22 emitters, each named
-- after a main joint of the skeleton (ParentOptions jointName), small blue flames rising (Joints v3, the user's pick on
-- 2026-12-15 after v1 = 12 joints, too sparse, and v2 = bigger flames, hid the hunter).
-- DMC5 emits its aura from the body's mesh (MeshEmitter). Tried and dropped on 2026-12-15: the first build crashed the
-- game (blank MeshEmitter values, divide by zero); built from Wilds' own working parts, and even untouched monster mesh
-- effects, it drew nothing on the hunter, whether placed under each armour piece or on MasterPlayer aimed at one by
-- name (docs\dmc5-doppelganger-effects.md, "Mesh route").
-- Effect objects are pooled for the session: made on the first use, parented while DT is on, killed and detached on any
-- end, reused next time, destroyed on script reset. Safety rules from docs\research-dt-effects.md (Armor VFX Manager /
-- Henshin): never re-created per frame, a failed spawn switches the look off until the setting is cycled, get_Valid
-- checked before reuse (a map load deletes objects), detached when stopped.
-- Gear changes: those mods detach their effects before an armour swap (an attached one could crash). Ours are detached
-- while the hunter's equipment is rebuilt: HunterCharacter.isEquipBuildEnd() false (read every frame while playing) or
-- a changeParts() call on our hunter (pre-hook, before the rebuild starts); they re-attach once the build has ended,
-- (joints are looked up by the effect itself, so new armour needs nothing more).
-- Called once per frame; nothing is allocated unless the effect starts or stops.

local M = {}

-- no version suffix (the resource loader adds .5571972)
-- The Joints v3 flames (`dhw_dt_aura_dmc5_joint3.efx`, the first shipped look) were dropped on 2026-12-15 ~23:1x, the
-- user: "remove the old blue placeholder flames" (they hid #9016's lingering lightning). The file stays in the game for
-- the Effect Lab's "DHW flames (v3)" box; it no longer ships.
M.PATH = nil
-- The look: the user's pick in the Effect Lab, 2026-12-15 evening ("9016 looks perfect with 9007 blue"), shipped in
-- every colour (then: "a blue version for vergil, and a red version for dante ... versions based on every normal/dark
-- color"): <base>_<colour>.efx, written by tools\build_dt_layers.py ship().
--   layers: played while DT lasts. #9007 = #62 `npc_aura_000` with the player's rim glow.
--   start:  played once when DT turns on (not again after a gear change or a map load mid-DT). #9016 = #203
--           `pl_skill_019` as an upright ring of rising flames around the body, plus a lingering lightning crackle.
-- (#62 / #227 in blue were in the look 15:1x-16:3x without being judged, then taken out after a side-agent note.)
M.DIR = "Art/VFX/EffectEditor/DHW/"
--   finish: played once when DT ends (2026-12-15, the user's pick: "use 11_hit_elem_expl for what plays when DT is
--           turned off"; #5, a burst of sparks), in its own pool, killed after END_SECONDS
M.LOOK = { layers = { "dhw_dt_layer_aura62" }, start = { "dhw_dt_start_burst203" }, finish = { "dhw_dt_end_burst005" } }
M.END_SECONDS = 3.0
-- in step with tools\build_dt_layers.py COLOURS and settings.lua (tests\dt_aura_test.lua checks both and the files)
M.COLOURS = { "blue", "red", "purple", "green", "gold", "cyan", "white",
              "dark_blue", "dark_red", "dark_purple", "dark_green", "dark_gold", "dark_cyan" }
M.DEFAULT_COLOUR = "blue"
-- dev overrides (nil = the look above): the Effect Lab's "Use as DT look" sets M.PATH / M.LAYERS from a saved
-- combination; Reset scripts restores the shipped look. M.LAYERS / M.START replace the colour's lists when set.
M.LAYERS, M.START, M.FINISH = nil, nil, nil

local KNOWN = {}
for _, c in ipairs(M.COLOURS) do KNOWN[c] = true end
local files_cache = {}

-- the colour's effect paths (cached; nothing is allocated per frame): { layers = {...}, start = {...} }, colour
function M.files(colour)
    if not KNOWN[colour] then colour = M.DEFAULT_COLOUR end
    local f = files_cache[colour]
    if not f then
        f = { layers = {}, start = {}, finish = {} }
        for _, b in ipairs(M.LOOK.layers) do f.layers[#f.layers + 1] = M.DIR .. b .. "_" .. colour .. ".efx" end
        for _, b in ipairs(M.LOOK.start) do f.start[#f.start + 1] = M.DIR .. b .. "_" .. colour .. ".efx" end
        for _, b in ipairs(M.LOOK.finish) do f.finish[#f.finish + 1] = M.DIR .. b .. "_" .. colour .. ".efx" end
        files_cache[colour] = f
    end
    return f, colour
end

M.CHECK_EVERY = 0.5        -- seconds between get_Valid checks while playing
M.PLAY, M.KILL = 1, 2      -- via.effect.PlayerAction

function M.new()
    return {
        pool = {},                     -- { go, player } pooled effect objects
        active = 0,                    -- how many of the pool are attached and playing
        playing = false, hunter_addr = nil,
        colour = nil, path = nil, layers_ovr = nil, start_ovr = nil,   -- what the playing effects were started with
        check_next = 0.0,
        failed = false, fails = 0, err = "",   -- (0.2.5) failed: until Devil Trigger ends; after MAX_FAILS: until the setting is cycled
        spawns = 0, stops = 0,         -- counters (tests, the menu)
        equip_hold = false,            -- detached for a gear rebuild: wait for isEquipBuildEnd before re-attaching
        equip_holds = 0,
        was_on = false,                -- DT was on last frame (the start burst plays on the off -> on edge)
        burst_due = false,             -- M.START still to play with the next start()
        end_pool = {}, end_active = 0, end_until = 0.0, ends = 0,   -- the end burst (on the on -> off edge)
    }
end

M.MAX_FAILS = 3
local function fail(a, err)
    a.failed = true
    a.fails = a.fails + 1
    a.err = tostring(err)
    if log and log.error then log.error("[DHW] Devil Trigger look disabled: " .. a.err) end
end

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(o.call, o, "get_Valid")
    return ok and v == true
end

-- kill the first n effects of a pool, hide the objects, detach them (an armour swap or map change must not take them
-- along)
local function kill_slots(pool, n)
    for i = 1, n do
        local s = pool[i]
        -- 2026-12-16 (0.2.1): a slot whose GameObject is gone (a map load deleted it) is skipped: no call on a dead object
        if s and not valid(s.go) then s = nil end
        if s and s.player then
            pcall(s.player.call, s.player, "set_Action(via.effect.PlayerAction)", M.KILL)
            pcall(s.player.call, s.player, "set_AutoStart", false)
        end
        if s and s.go then
            pcall(s.go.call, s.go, "set_DrawSelf", false)
            pcall(s.go.call, s.go, "set_UpdateSelf", false)
            local ok, tf = pcall(s.go.call, s.go, "get_Transform")
            if ok and tf then pcall(tf.call, tf, "set_Parent(via.Transform)", nil) end
        end
    end
end

local function stop(a)
    kill_slots(a.pool, a.active)
    if a.playing then a.stops = a.stops + 1 end
    a.active, a.playing, a.hunter_addr = 0, false, nil
end

-- the end burst (M.LOOK.finish): its own pool, so stopping the DT effects doesn't cut it short; killed after
-- M.END_SECONDS or when DT starts again
local function end_stop(a)
    if a.end_active > 0 then kill_slots(a.end_pool, a.end_active) end
    a.end_active, a.end_addr = 0, nil
end

-- false only while the hunter's equipment is being rebuilt; true (or unreadable) otherwise
local function build_ended(hunter)
    local ok, v = pcall(hunter.call, hunter, "isEquipBuildEnd")
    return not ok or v ~= false
end

local function hold(a)
    if a.playing then stop(a) end
    if not a.equip_hold then a.equip_hold, a.equip_holds = true, a.equip_holds + 1 end
end

local function slot(pool, i, name)
    local s = pool[i]
    if s and valid(s.go) and valid(s.player) then return s end
    local td = sdk.find_type_definition("via.GameObject")
    local go = sdk.call_native_func(nil, td, "create(System.String)", name .. i)
    if not go then error("GameObject.create failed") end
    go = go:add_ref()
    local pl = go:call("createComponent(System.Type)", sdk.typeof("via.effect.EffectPlayer"))
    if not pl then error("no EffectPlayer") end
    s = { go = go, player = pl:add_ref() }
    pool[i] = s
    return s
end

local function play_in(s, ptf, path)
    -- a fresh resource + holder per start (Henshin: reusing one holder on a reused object showed only the first spawn)
    local res = sdk.create_resource("via.effect.EffectResource", path)
    if not res then error("effect not found: " .. path) end
    res = res:add_ref()
    local holder = res:create_holder("via.effect.EffectResourceHolder")
    if not holder then error("no effect holder: " .. path) end
    holder = holder:add_ref()
    local tf = s.go:call("get_Transform")
    tf:call("set_Parent(via.Transform)", ptf)
    tf:call("set_LocalPosition", Vector3f.new(0, 0, 0))
    tf:call("set_LocalRotation", Quaternion.new(1, 0, 0, 0))
    s.go:call("set_DrawSelf", true)
    s.go:call("set_UpdateSelf", true)
    s.player:call("set_AutoStart", false)
    s.player:call("set_Resource", holder)
    s.player:call("set_Action(via.effect.PlayerAction)", M.PLAY)
    s.player:call("set_AutoStart", true)
end

local function attach(a, i, ptf, path)
    play_in(slot(a.pool, i, "DHW_DT_Aura"), ptf, path)
    a.active = i
end

-- DT just ended: the end burst, once, on the hunter
local function play_end(a, hunter, colour, t)
    end_stop(a)
    if not build_ended(hunter) then return end   -- (0.2.4) gear is being swapped: nothing gets attached now
    local hgo = hunter:call("get_GameObject")
    local htf = hgo and hgo:call("get_Transform")
    if not htf then return end
    local f = M.files(colour)
    for i, p in ipairs(M.FINISH or f.finish) do
        play_in(slot(a.end_pool, i, "DHW_DT_End"), htf, p)
        a.end_active = i
    end
    a.end_until, a.end_addr = t + M.END_SECONDS, hunter:get_address()
    a.ends = a.ends + 1
end

local function start(a, hunter, colour)
    local hgo = hunter:call("get_GameObject")
    local htf = hgo and hgo:call("get_Transform")
    if not htf then return false end    -- no hunter transform yet (loading): try again next frame
    local f, c = M.files(colour)
    local n = 0
    if M.PATH then n = n + 1; attach(a, n, htf, M.PATH) end
    for _, p in ipairs(M.LAYERS or f.layers) do n = n + 1; attach(a, n, htf, p) end
    if a.burst_due then
        for _, p in ipairs(M.START or f.start) do n = n + 1; attach(a, n, htf, p) end
        a.burst_due = false
    end
    if n == 0 then return false end
    a.playing, a.hunter_addr = true, hunter:get_address()
    a.colour, a.path, a.layers_ovr, a.start_ovr = c, M.PATH, M.LAYERS, M.START
    a.spawns = a.spawns + 1
    return true
end

local function all_valid(a)
    for i = 1, a.active do
        local s = a.pool[i]
        if not (valid(s.go) and valid(s.player)) then return false end
    end
    return true
end

-- hunter: the master character or nil. feature: the look setting is on (false clears a failure). on: Devil Trigger is on.
-- t: seconds. colour: one of M.COLOURS (settings `dt_colour`; anything else = M.DEFAULT_COLOUR). A new colour, or
-- M.PATH / M.LAYERS / M.START changed live (the lab, the bridge), restarts the effects without replaying the burst.
function M.update(a, hunter, feature, on, t, colour)
    if not feature then a.failed, a.fails = false, 0 end
    if a.failed then
        if not on and a.fails < M.MAX_FAILS then a.failed, a.was_on, a.burst_due = false, false, false end   -- next time again
        return
    end
    if not (feature and on and hunter) then
        if a.playing then stop(a) end
        if not on then
            -- DT just ended (not a look switched off, nor a hunter gone): the end burst
            if a.was_on and feature and hunter then
                local ok, err = pcall(play_end, a, hunter, colour, t)
                if not ok then pcall(end_stop, a); fail(a, err) end
            end
            a.was_on, a.burst_due = false, false
        end
        -- over, or (0.2.4) a gear swap began: the burst lets go of the hunter like the aura does
        if a.end_active > 0 and (t >= a.end_until or (hunter and not build_ended(hunter))) then end_stop(a) end
        return
    end
    if a.end_active > 0 then end_stop(a) end                       -- DT again before the end burst finished
    if not a.was_on then a.was_on, a.burst_due = true, true end   -- DT just turned on: the start burst is due
    if a.playing or a.equip_hold then
        if not build_ended(hunter) then hold(a); return end   -- gear rebuild: stay detached until it ends
        a.equip_hold = false
    end
    if a.playing then
        local c = KNOWN[colour] and colour or M.DEFAULT_COLOUR
        local changed = a.colour ~= c or a.path ~= M.PATH or a.layers_ovr ~= M.LAYERS or a.start_ovr ~= M.START
            or a.hunter_addr ~= hunter:get_address()
        if not changed and t >= a.check_next then
            a.check_next = t + M.CHECK_EVERY
            changed = not all_valid(a)   -- deleted by a map load
        end
        if not changed then return end
        stop(a)
    end
    local ok, err = pcall(start, a, hunter, colour)
    if not ok then
        pcall(stop, a)
        fail(a, err)
    end
    a.check_next = t + M.CHECK_EVERY
end

-- pre-hook on HunterCharacter.changeParts: detach before our hunter's parts are swapped. Installed once by the glue;
-- returns true when installed.
function M.install_equip_hook(a)
    if not (sdk and sdk.hook and sdk.find_type_definition) then return false end
    local td = sdk.find_type_definition("app.HunterCharacter")
    local m = td and td:get_method("changeParts")
    if not m then return false end
    sdk.hook(m, function(args)
        if not (a.playing and a.hunter_addr) and a.end_active == 0 then return end
        local ok, addr = pcall(function()
            local h = sdk.to_managed_object(args[2])
            return h ~= nil and h:get_address() or nil
        end)
        if not ok or addr == nil then return end
        if a.playing and addr == a.hunter_addr then pcall(hold, a) end
        if a.end_active > 0 and addr == a.end_addr then pcall(end_stop, a) end
    end, nil)
    return true
end

-- script reset / shutdown: stop and free the objects
function M.shutdown(a)
    if a.playing then pcall(stop, a) end
    pcall(end_stop, a)
    local gom = sdk.get_native_singleton("via.GameObjectManager")
    local td = sdk.find_type_definition("via.GameObjectManager")
    for _, pool in ipairs({ a.pool, a.end_pool }) do
        for i = 1, #pool do
            local s = pool[i]
            if gom and td and valid(s.go) then pcall(sdk.call_native_func, gom, td, "destroy(via.GameObject)", s.go) end
        end
    end
    a.pool, a.end_pool = {}, {}
end

return M
