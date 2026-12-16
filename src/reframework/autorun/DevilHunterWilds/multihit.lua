-- Devil Hunter - Wilds: fair multi-hits (HANDOVER item 4). In Wilds a multi-hit attack (CB saw and Double Rend spin,
-- pierce shots, Bow arrows ...) ticks on the target every _MultiHitTimer (in 60 fps frames) while it touches it, and the
-- game carries the overshoot between ticks (cDamageCacheData._TimerOver, on the damaged side's HitController). But
-- contact is only checked once per frame, so the first tick comes up to one frame late and the contact ends on a frame
-- boundary: a lower frame rate loses up to about one tick per contact window, which is why 240 fps gets the most ticks
-- (measured in the training area, 2026-12-13: 13 / 12 ticks per Double Rend spin at 30 fps).
-- The fix: at an attack's first tick on a target (_MultiHitCount 0), move that target's tick timer forward by one frame
-- minus one 240 fps frame (the mean loss against 240 fps), so every later tick of that contact comes that much earlier.
-- The game still decides every tick and its cap; at 240 fps or above the credit is 0. Simulated
-- (tools\multihit_sim.py): mean ticks vs 240 fps go from -0.22 (72 fps) / -0.50 (41) to +0.02 / -0.03.
-- Writing _TimerOver was checked in game (credit 3 frames: the spin ticked every ~54 ms instead of ~100).

local M = {}

M.REF = 0.25      -- one frame at 240 fps, in DeltaTime's unit (60 fps frames)
M.MAX_DT = 2.0    -- a hitch frame counts as 30 fps, never a bigger credit
M.stats = { credits = 0, last = 0.0 }

-- credit in 60 fps frames for a frame of dt (60 fps frames), at most the attack's own interval
function M.credit(dt, interval)
    if type(dt) ~= "number" or dt <= M.REF then return 0.0 end
    if dt > M.MAX_DT then dt = M.MAX_DT end
    local c = dt - M.REF
    if interval and c > interval then c = interval end
    return c
end

M.INIT_RETRY_S = 10.0
M.clock = os.clock   -- replaceable (tests)
local T_HC, DT_M
local init_failed_t = nil
local function init()
    T_HC = sdk.typeof("app.HitController")
    local app = sdk.find_type_definition("via.Application")
    DT_M = app and app:get_method("get_DeltaTime()")
    return T_HC ~= nil and DT_M ~= nil
end

-- From the master hunter's hit hook (game.lua, before the hit is processed): hit = app.HitInfo, ad = its AttackData.
-- Returns the number of cache entries credited (0 for an ordinary hit).
function M.apply(hit, ad)
    if ad == nil then return 0 end
    local interval = ad:get_field("_MultiHitTimer")
    if type(interval) ~= "number" or interval <= 0 then return 0 end
    if not T_HC then
        -- 2026-12-16 (0.2.1): a failed init is remembered and retried after 10 s, not on every hit
        local now = M.clock()
        if init_failed_t and now - init_failed_t < M.INIT_RETRY_S then return 0 end
        if not init() then init_failed_t = now; return 0 end
        init_failed_t = nil
    end
    local c = M.credit(DT_M:call(nil), interval)
    if c <= 0 then return 0 end
    local rt = ad:get_field("_RuntimeData")
    local uniq = rt and rt:get_field("_AttackUniqueID")
    if uniq == nil then return 0 end
    local owner = hit:call("get_DamageOwner")
    local hc = owner and owner:call("getComponent(System.Type)", T_HC)
    local rb = hc and hc:get_field("_HitCacheBuffer")
    local buf = rb and rb:get_field("_Buffer")
    local size = rb and rb:get_field("_Size") or 0
    if buf == nil then return 0 end
    -- 2026-12-16 (0.2.1): never past the real array (a stale _Size would read outside it)
    if type(buf.get_size) == "function" then
        local real = tonumber(buf:get_size())
        if real and real < size then size = real end
    end
    local n = 0
    for i = 0, size - 1 do
        local e = buf:get_element(i)
        if e and e:get_field("_AttackUniqueID") == uniq and e:get_field("_MultiHitCount") == 0 then
            e:set_field("_TimerOver", e:get_field("_TimerOver") - c)
            n = n + 1
        end
    end
    if n > 0 then M.stats.credits, M.stats.last = M.stats.credits + n, c end
    return n
end

return M
