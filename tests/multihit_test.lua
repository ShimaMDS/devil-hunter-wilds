-- Tests of multihit.lua (fair multi-hits) against a faked hit cache.
-- Run from .claude\dhw:  lua54 tests\multihit_test.lua
package.path = "src/reframework/autorun/?.lua;" .. package.path

local cases = 0
local function eq(a, b, what)
    if a ~= b then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function near(a, b, what)
    if math.abs(a - b) > 1e-6 then error(("FAIL: %s (got %s, want %s)"):format(what, tostring(a), tostring(b)), 2) end
end
local function case(name, fn) cases = cases + 1; fn(); print("  ok    " .. name) end

local DT = 1.0
local function obj(fields, methods)
    return {
        get_field = function(self, k) return fields[k] end,
        set_field = function(self, k, v) fields[k] = v end,
        call = function(self, name, ...) return methods and methods[name] and methods[name](...) end,
        f = fields,
    }
end
sdk = {
    typeof = function() return "HC" end,
    find_type_definition = function()
        return { get_method = function() return { call = function() return DT end } end }
    end,
}

local MH = require("DevilHunterWilds.multihit")

local function setup(entries, uniq, interval)
    local elems = {}
    for i, e in ipairs(entries) do elems[i - 1] = obj({ _AttackUniqueID = e[1], _MultiHitCount = e[2], _TimerOver = e[3] }) end
    local buf = { get_element = function(self, i) return elems[i] end }
    local rb = obj({ _Buffer = buf, _Size = #entries })
    local hc = obj({ _HitCacheBuffer = rb })
    local owner = obj({}, { ["getComponent(System.Type)"] = function() return hc end })
    local hit = obj({}, { get_DamageOwner = function() return owner end })
    local ad = obj({ _MultiHitTimer = interval, _RuntimeData = obj({ _AttackUniqueID = uniq }) })
    return hit, ad, elems
end

case("credit: one frame minus one 240 fps frame, 0 at 240 fps and above, hitches capped, never above the interval", function()
    near(MH.credit(1.0), 0.75, "60 fps")
    near(MH.credit(0.8333), 0.5833, "72 fps")
    eq(MH.credit(0.25), 0.0, "240 fps")
    eq(MH.credit(0.2), 0.0, "300 fps")
    near(MH.credit(5.0), 1.75, "hitch counts as 30 fps")
    near(MH.credit(2.0, 1.0), 1.0, "capped at the interval")
    eq(MH.credit(nil), 0.0, "no dt")
end)

case("apply: a failed init is not retried on every hit, only after 10 s (0.2.1)", function()
    DT = 1.0
    local now, inits = 100.0, 0
    MH.clock = function() return now end
    local good_typeof = sdk.typeof
    sdk.typeof = function() inits = inits + 1; return nil end   -- init fails
    local hit, ad = setup({ { 7, 0, 0.0 } }, 7, 6.0)
    eq(MH.apply(hit, ad), 0, "init failed")
    eq(inits, 1, "tried once")
    for _ = 1, 5 do MH.apply(hit, ad) end
    eq(inits, 1, "not retried per hit")
    now = 111.0
    MH.apply(hit, ad)
    eq(inits, 2, "retried after 10 s")
    sdk.typeof = good_typeof
    now = 125.0
    eq(MH.apply(hit, ad), 1, "works once init succeeds")
end)

case("apply: the loop stops at the real array size (0.2.1)", function()
    DT = 1.0
    local hit, ad, e = setup({ { 7, 0, 0.0 }, { 7, 0, 0.0 }, { 7, 0, 0.0 } }, 7, 6.0)
    local rb = hit:call("get_DamageOwner"):call("getComponent(System.Type)"):get_field("_HitCacheBuffer")
    local buf = rb:get_field("_Buffer")
    buf.get_size = function() return 2 end
    eq(MH.apply(hit, ad), 2, "_Size says 3 but the array holds 2")
    near(e[2].f._TimerOver, 0.0, "the third entry untouched")
end)

case("apply: credits only this attack's entries at their first tick", function()
    DT = 1.0
    local hit, ad, e = setup({ { 7, 0, 0.0 }, { 7, 3, -0.2 }, { 8, 0, 0.0 }, { 7, 0, -0.1 } }, 7, 6.0)
    eq(MH.apply(hit, ad), 2, "two first-tick entries of attack 7")
    near(e[0].f._TimerOver, -0.75, "entry 0 credited")
    near(e[1].f._TimerOver, -0.2, "a later tick is not credited again")
    near(e[2].f._TimerOver, 0.0, "another attack untouched")
    near(e[3].f._TimerOver, -0.85, "second part credited")
end)

case("apply: ordinary hits, 240 fps and missing data change nothing", function()
    DT = 1.0
    local hit, ad, e = setup({ { 7, 0, 0.0 } }, 7, 0.0)
    eq(MH.apply(hit, ad), 0, "no multi-hit")
    DT = 0.25
    hit, ad, e = setup({ { 7, 0, 0.0 } }, 7, 6.0)
    eq(MH.apply(hit, ad), 0, "240 fps")
    near(e[0].f._TimerOver, 0.0, "untouched at 240")
    eq(MH.apply(hit, nil), 0, "no attack data")
end)

print(("multihit_test: %d cases ok"):format(cases))
