-- Stub test of fgwatch.lua (frame generation watch): writes only on changes; LOW / back on the per-frame update's
-- rate; frame gaps; scene-change actions; no allocation per frame while nothing changes. Run from the dhw folder:
--   lua54 tests/fgwatch_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path
local logged = {}
log = { info = function(s) logged[#logged + 1] = s end }
local state = { ready = true, algo = 2, fsr3 = true, avail = true }
local hook_fn
local function method(fn) return { call = function(_, _) return fn() end } end
local TYPES = {
    ["via.render.FrameGenerationInterface"] = {
        get_FrameGenerationReady = method(function() return state.ready end),
        get_UsingFrameGenerationAlgorithm = method(function() return state.algo end),
    },
    ["app.OptionUtil"] = {
        isFsr3FrameGenerationEnabled = method(function() return state.fsr3 end),
        isFrameGenerationAvailable = method(function() return state.avail end),
        updateDisableFrameGeneration = { call = function() end },
    },
}
sdk = {
    find_type_definition = function(tn)
        local t = TYPES[tn]
        return t and { get_method = function(_, mn) return t[mn] end } or nil
    end,
    hook = function(m, pre) hook_fn = pre end,
}
local FW = require("DevilHunterWilds.fgwatch")
local cases = 0
local function check(c, what) if not c then error("FAIL: " .. what, 2) end end
local function has(pat) for _, l in ipairs(logged) do if l:find(pat) then return true end end return false end
local function count(pat) local n = 0 for _, l in ipairs(logged) do if l:find(pat) then n = n + 1 end end return n end

check(FW.init(), "hooked"); check(hook_fn ~= nil, "hook installed")
local t = 100.0
local function frames(n, dt, act, update)
    for _ = 1, n do
        t = t + (dt or 1 / 60)
        if update ~= false then hook_fn() end
        FW.frame(t, act or "PlayerCommonAction.cIdle")
    end
end
frames(120)
check(has("ready = true") and has("algorithm = 2") and has("fsr3_on = true") and has("available = true"), "initial state logged")
local n0 = #logged
frames(600)
check(#logged == n0, "nothing new while nothing changes (" .. (#logged - n0) .. " lines)")
-- no allocation per frame while nothing changes
collectgarbage("collect"); collectgarbage("stop")
local kb = collectgarbage("count")
frames(3000)
local grown = collectgarbage("count") - kb
collectgarbage("restart")
check(grown < 20, ("3000 quiet frames allocated %.1f KB"):format(grown))
cases = cases + 1
-- a load: the per-frame update stops, frame generation not ready, then both come back
frames(1, nil, "PlayerCommonAction.cFastTravelGo")
check(has("action PlayerCommonAction.cFastTravelGo"), "scene-change action logged")
frames(1, nil, "PlayerCommonAction.cIdle")
check(not has("action PlayerCommonAction.cIdle"), "ordinary actions not logged")
frames(1, nil, "PlayerCommonAction.cJump")
check(not has("action PlayerCommonAction.cJump"), "a hunter's jump is not a scene jump")
frames(1, nil, "PlayerCommonAction.cSceneJumpIdle")
check(has("action PlayerCommonAction.cSceneJumpIdle"), "scene jump logged")
state.ready = false
frames(150, nil, nil, false)
check(has("updateDisableFrameGeneration LOW: 0/s"), "LOW logged when the update stops")
check(has("ready = false"), "ready change logged")
state.ready = true
frames(150)
check(has("updateDisableFrameGeneration back"), "back logged")
check(count("LOW") == 1, "LOW once, not every second")
cases = cases + 1
-- a frame gap
frames(1, 3.2)
check(has("frame gap 3.20 s"), "gap logged")
cases = cases + 1
-- the line buffer stays bounded
for i = 1, 500 do state.algo = i; frames(31) end
check(#FW.lines <= 200, "kept lines bounded: " .. #FW.lines)
cases = cases + 1
print(("fgwatch_test: %d cases ok (%d log lines)"):format(cases, #logged))
