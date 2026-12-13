-- Frame generation watch (diagnostic, setting diag_fg_watch, default on): a trail in the REFramework log for the endless
-- loading screens (2026-12-06, 12-09, 12-13; .claude\CLAUDE.md > Diagnostics). FSR3 frame generation was on in all of
-- them, but nothing proves it yet, and the hangs are rare, so this runs every session instead of a bridge watcher that a
-- Reset scripts removes (the user, 2026-12-13: "do what you think is best").
--
-- What it writes, each line "[DHW-FG] <uptime> ...", only when something changes:
--   - frame generation's state, polled twice a second: via.render.FrameGenerationInterface get_FrameGenerationReady and
--     get_UsingFrameGenerationAlgorithm, app.OptionUtil isFsr3FrameGenerationEnabled / isFrameGenerationAvailable;
--   - the rate of app.OptionUtil.updateDisableFrameGeneration, which the game calls every frame (~57/s in the hub):
--     "LOW" when it falls below LOW_RATE per second (a load or a stall stops it), "back" when it recovers. One hook that
--     only bumps a counter; it didn't show in the FrameLab main-thread samples (2026-12-13);
--   - frame gaps: an on_frame call more than GAP_S after the last one (a stall the size of the 09:08 one shows here);
--   - the master hunter's scene-change actions (fast travel, scene jump, quest, load, fade, warp).
-- Found with tools\bridge\fg_find.lua and tried as tools\bridge\fg_watch.lua. No allocation per frame unless a line is
-- written. The last LOG_KEEP lines are also kept in M.lines for the bridge.
local M = {}

local POLL_S = 0.5
local LOW_RATE = 10
local GAP_S = 1.0
local LOG_KEEP = 200

M.lines = {}
M.calls = 0              -- updateDisableFrameGeneration calls since init
local per_sec, sec_t, low = 0, -1.0, false
local next_poll, last_t = 0.0, nil
local last_act = ""
local polls = {}
local last_val = {}
local hooked = false

local function write(now, msg)
    local line = string.format("%9.2f %s", now, msg)
    if #M.lines >= LOG_KEEP then table.remove(M.lines, 1) end
    M.lines[#M.lines + 1] = line
    if log and log.info then log.info("[DHW-FG] " .. line) end
end
M.write = write

local function find(tn, mn)
    local td = sdk.find_type_definition(tn)
    return td and td:get_method(mn) or nil
end

-- install once (the hook stays until Reset scripts, as every DHW hook)
function M.init()
    if hooked then return true end
    polls = {
        { "ready", find("via.render.FrameGenerationInterface", "get_FrameGenerationReady") },
        { "algorithm", find("via.render.FrameGenerationInterface", "get_UsingFrameGenerationAlgorithm") },
        { "fsr3_on", find("app.OptionUtil", "isFsr3FrameGenerationEnabled") },
        { "available", find("app.OptionUtil", "isFrameGenerationAvailable") },
    }
    local m = find("app.OptionUtil", "updateDisableFrameGeneration")
    if m then
        local ok = pcall(sdk.hook, m, function() M.calls = M.calls + 1; per_sec = per_sec + 1 end, nil)
        hooked = ok
    end
    return hooked
end

local function scene_action(name)
    -- not plain "jump": cJump is the hunter jumping (seen 2026-12-13); scene jumps are cSceneJump*
    local l = name:lower()
    return l:find("travel", 1, true) or l:find("scene", 1, true) or l:find("quest", 1, true)
        or l:find("load", 1, true) or l:find("fade", 1, true) or l:find("warp", 1, true)
end

-- per frame: now = uptime in seconds, action = the master hunter's action name (or nil)
function M.frame(now, action)
    if last_t and now - last_t > GAP_S then write(now, ("frame gap %.2f s"):format(now - last_t)) end
    last_t = now
    if sec_t < 0 then sec_t = now end
    if now >= sec_t + 1.0 then
        if hooked then
            local is_low = per_sec < LOW_RATE
            if is_low ~= low then
                low = is_low
                write(now, ("updateDisableFrameGeneration %s: %d/s"):format(is_low and "LOW" or "back", per_sec))
            end
        end
        sec_t, per_sec = now, 0
    end
    if action and action ~= last_act then
        last_act = action
        if scene_action(action) then write(now, "action " .. action) end
    end
    if now < next_poll then return end
    next_poll = now + POLL_S
    for i = 1, #polls do
        local p = polls[i]
        local mth = p[2]
        if mth then
            local ok, v = pcall(mth.call, mth, nil)
            -- compare without building a string unless it changed
            if not ok then v = "error" end
            if last_val[i] ~= v then
                last_val[i] = v
                write(now, p[1] .. " = " .. tostring(v))
            end
        end
    end
end

return M
