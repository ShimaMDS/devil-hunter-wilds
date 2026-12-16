-- Every global a DHW script reads or writes must be on the allow-list below. A local used above its declaration
-- compiles as a global read and fails only at run time (2026-12-13: music_frame read `kinp`, declared 90 lines lower:
-- "music failed: attempt to index a nil value (global 'kinp')" every frame while the music was on, so Silver Bullet's
-- phases never ran). Uses `luac54 -l` (the bytecode listing names every _ENV access). Run from the dhw folder:
--   lua54 tests/globals_test.lua
local ALLOWED = {}
for name in ([[
    -- Lua 5.4
    _G assert collectgarbage coroutine error ipairs math next os pairs pcall print rawget rawset require select setmetatable
    getmetatable string table tonumber tostring type utf8 xpcall
    -- REFramework
    sdk re imgui d2d json log fs draw thread reframework Vector2f Vector3f Quaternion
    -- our audio plugin (DevilHunterWildsAudio.dll) and the ReframeworkAudio fallback in announcer.lua
    dhw_audio loadAudio playAudio pauseAudio seekAudio setVolume deleteAudio
]]):gsub("%-%-[^\n]*", ""):gmatch("[%a_][%w_]*") do ALLOWED[name] = true end

local ROOT = "src/reframework/autorun/"
local files = { ROOT .. "DevilHunterWilds.lua" }
-- io.popen runs cmd.exe on Windows (lua54 from scoop)
local p = io.popen('dir /b "' .. ROOT:gsub("/", "\\") .. 'DevilHunterWilds\\*.lua"')
for line in p:lines() do files[#files + 1] = ROOT .. "DevilHunterWilds/" .. line end
p:close()
assert(#files > 10, "found only " .. #files .. " scripts: run from the dhw folder")

local bad, checked = {}, 0
for _, f in ipairs(files) do
    local lst = io.popen('luac54 -l -p "' .. f .. '" 2>&1')
    local text = lst:read("a")
    lst:close()
    assert(not text:find("luac54:"), "luac54 failed on " .. f .. ": " .. text)
    for line in text:gmatch("[^\n]+") do
        local ln, name = line:match("%[(%d+)%]%s+[GS]ETTABUP.-_ENV \"([%w_]+)\"")
        if name and not ALLOWED[name] then bad[#bad + 1] = ("%s:%s  global '%s'"):format(f, ln, name) end
    end
    checked = checked + 1
end
if #bad > 0 then
    print("globals not on the allow-list (a local used above its declaration, or a typo?):")
    for _, b in ipairs(bad) do print("  " .. b) end
    error(("globals_test: %d unexpected global(s)"):format(#bad))
end
print(("globals_test: %d scripts, no unexpected globals"):format(checked))
