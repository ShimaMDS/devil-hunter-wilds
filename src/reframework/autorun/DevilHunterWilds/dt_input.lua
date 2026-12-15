-- Devil Hunter - Wilds: the Devil Trigger button (docs\spec-b5-1-level1.md section 2). Pure logic: the glue hands in the pad's
-- held bits, a key reader and the menu flag; this module finds the press edge and runs the "set my button" capture.
-- A pad combo is an integer bit mask (0 = none), a key is a VK code (0 = none). A press = every bit of the combo held now
-- and not all of them last frame (the same for the key). Nothing allocates per poll.

local M = {}

M.CAPTURE_S = 4.0       -- how long a capture waits for input
M.RELEASE_S = 0.3       -- a pad capture ends this long after every button is released
M.VK_FIRST, M.VK_LAST = 8, 254
M.VK_IGNORE = { [0x2D] = true }   -- Insert opens the REFramework menu (the mouse buttons 1-6 are below VK_FIRST)

function M.new()
    return {
        pad_held = false, key_held = false,
        cap = nil,                -- nil | "pad" | "key"
        cap_t0 = 0.0, cap_bits = 0, cap_release = nil,
        cap_result = nil,         -- set when a capture finishes: "pad" | "key" | "none"; the glue reads and clears it
        cap_value = 0,
        presses = 0,
    }
end

function M.start_capture(inp, kind, now)
    inp.cap, inp.cap_t0, inp.cap_bits, inp.cap_release, inp.cap_result = kind, now, 0, nil, nil
end

function M.cancel_capture(inp)
    inp.cap = nil
end

local function finish_capture(inp, kind, value)
    inp.cap = nil
    inp.cap_result = value ~= 0 and kind or "none"
    inp.cap_value = value
end

-- Capture step (every poll while a capture runs). pad_bits may be nil (no pad).
local function capture(inp, now, pad_bits, key_down)
    if inp.cap == "pad" then
        local bits = pad_bits or 0
        if bits ~= 0 then
            inp.cap_bits = inp.cap_bits | bits       -- the OR of everything held while at least one button is down
            inp.cap_release = nil
        elseif inp.cap_bits ~= 0 then
            if inp.cap_release == nil then inp.cap_release = now
            elseif now - inp.cap_release >= M.RELEASE_S then finish_capture(inp, "pad", inp.cap_bits); return end
        end
        if now - inp.cap_t0 >= M.CAPTURE_S then finish_capture(inp, "pad", inp.cap_bits) end
    elseif inp.cap == "key" then
        local ignore = M.VK_IGNORE
        for vk = M.VK_FIRST, M.VK_LAST do
            if not ignore[vk] and key_down(vk) then finish_capture(inp, "key", vk); return end
        end
        if now - inp.cap_t0 >= M.CAPTURE_S then finish_capture(inp, "key", 0) end
    end
end

-- One poll per frame. combo / key = the bound values; pad_bits = integer or nil; key_down = fn(vk) -> bool;
-- blocked = the REFramework menu is open. Returns true on a press.
function M.poll(inp, now, combo, key, pad_bits, key_down, blocked)
    if inp.cap then
        capture(inp, now, pad_bits, key_down)
        inp.pad_held, inp.key_held = true, true       -- nothing fires until the capture's buttons are let go
        return false
    end
    local pressed = false
    local held = combo ~= 0 and pad_bits ~= nil and (pad_bits & combo) == combo
    if held and not inp.pad_held then pressed = true end
    inp.pad_held = held
    held = key ~= 0 and key_down(key) == true
    if held and not inp.key_held then pressed = true end
    inp.key_held = held
    if blocked then return false end
    if pressed then inp.presses = inp.presses + 1 end
    return pressed
end

-- display names (menu only: these build strings)
local NAMES = {
    [8] = "Backspace", [9] = "Tab", [13] = "Enter", [19] = "Pause", [20] = "Caps Lock", [27] = "Esc", [32] = "Space",
    [33] = "Page Up", [34] = "Page Down", [35] = "End", [36] = "Home", [37] = "Left", [38] = "Up", [39] = "Right",
    [40] = "Down", [45] = "Insert", [46] = "Delete", [16] = "Shift", [17] = "Ctrl", [18] = "Alt",
    [160] = "Left Shift", [161] = "Right Shift", [162] = "Left Ctrl", [163] = "Right Ctrl", [164] = "Left Alt",
    [165] = "Right Alt", [186] = ";", [187] = "=", [188] = ",", [189] = "-", [190] = ".", [191] = "/", [192] = "`",
    [219] = "[", [220] = "\\", [221] = "]", [222] = "'",
}
function M.key_name(vk)
    if not vk or vk == 0 then return "none" end
    if NAMES[vk] then return NAMES[vk] end
    if vk >= 48 and vk <= 57 or vk >= 65 and vk <= 90 then return string.char(vk) end
    if vk >= 96 and vk <= 105 then return "Numpad " .. (vk - 96) end
    if vk >= 112 and vk <= 135 then return "F" .. (vk - 111) end
    return string.format("VK 0x%02X", vk)
end

-- the pad's bits (ace.ACE_PAD_KEY.BITS, read in game 2026-12-15) in Xbox names; stick tilts as a fallback
local PAD_NAMES = {
    { 0x100, "LB" }, { 0x800, "RB" }, { 0x200, "LT" }, { 0x1000, "RT" }, { 0x400, "LS" }, { 0x2000, "RS" },
    { 0x1, "D-pad up" }, { 0x2, "D-pad down" }, { 0x4, "D-pad left" }, { 0x8, "D-pad right" },
    { 0x10, "Y" }, { 0x20, "A" }, { 0x40, "X" }, { 0x80, "B" },
    { 0x4000, "View" }, { 0x8000, "Menu" }, { 0x10000, "Pad centre" }, { 0x20000, "Home" },
    { 0x40000, "Left stick up" }, { 0x80000, "Left stick down" }, { 0x100000, "Left stick left" },
    { 0x200000, "Left stick right" }, { 0x400000, "Right stick up" }, { 0x800000, "Right stick down" },
    { 0x1000000, "Right stick left" }, { 0x2000000, "Right stick right" },
}
function M.combo_name(bits)
    if not bits or bits == 0 then return "none" end
    local parts, rest = {}, bits
    for _, p in ipairs(PAD_NAMES) do
        if rest & p[1] ~= 0 then parts[#parts + 1] = p[2]; rest = rest & ~p[1] end
    end
    if rest ~= 0 then parts[#parts + 1] = string.format("0x%X", rest) end
    return table.concat(parts, " + ")
end

return M
