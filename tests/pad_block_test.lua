-- game.lua's pad block stub test (2026-12-15): the DT combo is cleared from the main pad's KEY_INFO while it is held,
-- kept cleared until every combo button is let go, other buttons and other pads pass, DHW still reads the raw bits.
-- Run from .claude\dhw: lua54 tests\pad_block_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local KEY, WORDS = 264, { _On = 0, _Trigger = 4, _Release = 8, _Repeat = 12 }
local function fake_pad(addr)
    local mem = {}
    local p = { addr = addr, mem = mem }
    function p:read_dword(o) return mem[o] or 0 end
    function p:write_dword(o, v) mem[o] = v end
    function p:get_address() return addr end
    function p:set(on, trg, rel, rep)
        mem[KEY] = on or 0; mem[KEY + 4] = trg or 0; mem[KEY + 8] = rel or 0; mem[KEY + 12] = rep or 0
    end
    function p:word(n) return mem[KEY + WORDS[n]] or 0 end
    return p
end
local main, other = fake_pad(1000), fake_pad(2000)
local pads = { [1000] = main, [2000] = other }

local pre, post
local function field(off) return { get_offset_from_base = function() return off end,
                                   get_offset_from_fieldptr = function() return off end } end
sdk = {
    hook = function(_, a, b) pre, post = a, b end,
    find_type_definition = function(name)
        if name == "ace.cPadInfo" then
            return { get_method = function() return {} end, get_field = function(_, n) return n == "_Key" and field(KEY) end }
        elseif name == "ace.cPadInfo.KEY_INFO" then
            return { get_field = function(_, n) return WORDS[n] and field(WORDS[n]) end }
        end
    end,
    get_managed_singleton = function() return { call = function() return main end } end,
    to_int64 = function(p) return p end,
    to_managed_object = function(p) return pads[p] end,
}
local game = require("DevilHunterWilds.game")

local n, fails = 0, 0
local function check(cond, msg) n = n + 1; if not cond then fails = fails + 1; print("FAIL " .. msg) end end
local function frame(pad) pre({ nil, pad.addr }); post(nil) end

check(game.install_pad_block() == true and pre and post, "installs the hook")
local PB = game.pad_block
local RB, X, A = 2048, 64, 1
PB.combo = RB | X

main:set(RB, RB); frame(main)
check(main:word("_On") == RB and main:word("_Trigger") == RB, "the first button alone passes")
main:set(RB | X, X); frame(main)
check(main:word("_On") == 0 and main:word("_Trigger") == 0, "combo complete: both buttons cleared for the game")
check(PB.raw == RB | X, "DHW still reads the raw combo")
check(game.pad_bits(0) == RB | X, "pad_bits returns the raw bits")
main:set(RB | X | A, A); frame(main)
check(main:word("_On") == A and main:word("_Trigger") == A, "other buttons pass while the combo is held")
main:set(X, 0, RB); frame(main)
check(main:word("_On") == 0 and main:word("_Release") == 0, "still cleared while one combo button is held")
main:set(0, 0, X); frame(main)
check(main:word("_Release") == X, "after full release the game sees buttons again")
main:set(X, X); frame(main)
check(main:word("_On") == X and main:word("_Trigger") == X, "X alone afterwards reaches the game (uses an item)")

other:set(RB | X, RB | X); frame(other)
check(other:word("_On") == RB | X, "other pads are left alone")
PB.combo = 0
main:set(RB | X, RB | X); frame(main)
check(main:word("_On") == RB | X, "combo 0 (blocking off): nothing cleared")

-- the keyboard key (game.lua key block): a fake KEY_INFO[] (count at +0x1C, 4-byte records from +0x20) and key map
local arr = { mem = { [0x1C] = 106 } }
function arr:read_dword(o) return self.mem[o] or 0 end
function arr:write_dword(o, v) self.mem[o] = v; self.mem[o + 100000] = (self.mem[o + 100000] or 0) + 1 end
function arr:read_byte(o) return (self.mem[o] or 0) & 0xff end
local function rec(i) return 0x20 + i * 4 end
local kpre, kpost
local MAP = { { 69, 11 }, { 160, 69 }, { 161, 70 } }   -- E, left / right Shift
sdk.hook = function(_, a, b) kpre, kpost = a, b end
sdk.find_type_definition = function(name)
    if name == "ace.MouseKeyboardManager" then return { get_method = function() return {} end } end
    if name == "ace.cMouseKeyboardInfo" then
        local MOFF = { _MouseMovePos = 40, _MouseDeltaPos = 48, _MouseRawDeltaPos = 56, _MouseWheelDelta = 68 }
        return { get_field = function(_, fname)
            if MOFF[fname] then return { get_offset_from_base = function() return MOFF[fname] end } end
            return { get_data = function()
                return { get_size = function() return #MAP end,
                         get_element = function(_, i)
                             local p = MAP[i + 1]
                             return { get_field = function(_, f) return f == "m_Item1" and p[1] or p[2] end }
                         end }
            end }
        end }
    end
end
local info = { mem = { [40] = 7, [48] = 5, [56] = 9, [68] = 3 } }
function info:get_field() return arr end
function info:write_qword(o, v) self.mem[o] = v end
function info:write_dword(o, v) self.mem[o] = v end
sdk.get_managed_singleton = function()
    return { call = function() return info end }
end
check(game.install_key_block() == true and kpost ~= nil, "installs the keyboard hook")
local KB = game.key_block
KB.vk = 69                                              -- E
arr.mem[rec(11)] = 0x00000101                           -- E held + triggered this frame
kpost(nil)
check(arr.mem[rec(11)] == 0, "the DT key's record is cleared while held")
arr.mem[rec(11)] = 0x0001                               -- still held next frame
kpost(nil)
check(arr.mem[rec(11)] == 0, "kept cleared while held")
arr.mem[rec(11)] = 0x00010000                           -- let go: the game would see a release
kpost(nil)
check(arr.mem[rec(11)] == 0, "the release is cleared too (tail frames)")
kpost(nil); kpost(nil)
arr.mem[rec(11)] = 0x0101                               -- pressed again later with blocking off
KB.vk = 0
kpost(nil)
check(arr.mem[rec(11)] == 0x0101, "vk 0 (blocking off): nothing cleared")
KB.vk = 16                                              -- Shift: both sides
arr.mem[rec(69)], arr.mem[rec(70)] = 0, 1
kpost(nil)
check(arr.mem[rec(69)] == 0 and arr.mem[rec(70)] == 0, "Shift covers both left and right Shift")

-- the mouse while our window is open
KB.vk = 0
arr.mem[rec(0)], arr.mem[rec(1)] = 0x0101, 0x0001        -- left button pressed, right held
kpost(nil)
check(arr.mem[rec(0)] == 0x0101 and info.mem[48] == 5, "window closed: the mouse reaches the game")
KB.mouse = true
kpost(nil)
check(arr.mem[rec(0)] == 0 and arr.mem[rec(1)] == 0, "window open: mouse buttons cleared")
check(info.mem[40] == 0 and info.mem[48] == 0 and info.mem[56] == 0 and info.mem[68] == 0,
    "window open: mouse movement and wheel zeroed (no camera turn)")
check(arr.mem[rec(11)] == 0x0101, "window open: keyboard keys still reach the game")

if fails > 0 then error(string.format("pad_block_test: %d of %d cases failed", fails, n)) end
print(string.format("pad_block_test: %d cases ok", n))
