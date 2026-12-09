-- Devil Hunter - Wilds: settings.json (load / save / defaults) and the REFramework menu.
-- Values live in S.v (only these keys are saved); the HUD test state is runtime only (S.test).
-- Changes are saved after a quiet second (settings.tick). Unknown keys and wrong types in the file are ignored.

local M = {}

M.PATH = "DevilHunterWilds/settings.json"
M.DEFAULTS = {
    enabled = true,
    rules = "dmc5",          -- "dmc5" | "mhgu"
    penalty = "every_hit",   -- "every_hit" (DMC5: any damaging hit) | "knockdown_caught" (only knockdown / caught)
    hud_show = true, hud_x = 90.0, hud_y = 34.0, hud_scale = 1.0, hud_effects = true,
    hud_caution_halo = false, -- DMC5's salmon warning pulse behind the letter (the user: too distracting, off by default)
    hud_fx_audio = true,     -- the HUD rings follow the game's own audio (needs DevilHunterWildsAudio.dll 1.1.0+)
    announcer = "dante",     -- "off" | "default" | "dante" | "nico" | "morrison"
    volume = 100, drop_lines = true,
    turbo = false, turbo_factor = 1.20,
    turbo_mp_off = false,          -- hunter Turbo switches off while other people are in the session
    turbo_monster_mp_off = true,   -- monster Turbo (not built yet) stays off online: monsters are shared
    music_on = false,              -- B4: DMC5's battle themes (needs DevilHunterWildsAudio.dll 1.2.0 and the extracted tracks)
    music_volume = 70,
    music_riser = true,            -- the build-up layer that rises with the gauge toward S
    music_theme = "random",        -- "random" | a track id (nero, dante, v, vergil, vm, dmc3_battle_1 ...)
    music_random_pool = { "nero", "dante", "v", "vergil" },   -- what Random picks from (empty = these four)
}
M.FREE_STRINGS = { music_theme = true }   -- strings that are not from a fixed list
M.MAX_POOL = 64
M.ENUMS = {
    rules = { "dmc5", "mhgu" },
    penalty = { "every_hit", "knockdown_caught" },
    announcer = { "off", "default", "dante", "nico", "morrison" },
}
M.RANGES = {
    hud_x = { 0, 100 }, hud_y = { 0, 100 }, hud_scale = { 0.3, 3.0 }, volume = { 0, 100 }, turbo_factor = { 1.0, 1.3 },
    music_volume = { 0, 200 },   -- above 100 amplifies (the user asked for 200, 2026-12-09)
}
M.SAVE_DELAY_S = 1.0

local function index_of(list, v)
    for i = 1, #list do if list[i] == v then return i end end
    return nil
end

local function copy_default(d)
    if type(d) ~= "table" then return d end
    local c = {}
    for i = 1, #d do c[i] = d[i] end
    return c
end

local function valid_id(s)
    return type(s) == "string" and #s > 0 and #s <= 64 and s:match("^[%w_%-]+$") ~= nil
end

-- Returns a new table: defaults with every valid value of `loaded` laid over it.
function M.sanitize(loaded)
    local out = {}
    for k, d in pairs(M.DEFAULTS) do out[k] = copy_default(d) end
    if type(loaded) ~= "table" then return out end
    for k, d in pairs(M.DEFAULTS) do
        local v = loaded[k]
        if type(d) == "boolean" then
            if type(v) == "boolean" then out[k] = v end
        elseif type(d) == "number" then
            if type(v) == "number" and v == v then
                local r = M.RANGES[k]
                if r then if v < r[1] then v = r[1] elseif v > r[2] then v = r[2] end end
                out[k] = v
            end
        elseif type(d) == "string" then
            local list = M.ENUMS[k]
            if M.FREE_STRINGS[k] then
                if valid_id(v) then out[k] = v end
            elseif type(v) == "string" and list and index_of(list, v) then out[k] = v end
        elseif type(d) == "table" then
            if type(v) == "table" then
                local lst, seen = {}, {}
                for i = 1, #v do
                    local id = v[i]
                    if valid_id(id) and not seen[id] and #lst < M.MAX_POOL then seen[id] = true; lst[#lst + 1] = id end
                end
                out[k] = lst
            end
        end
    end
    return out
end

-- io = { load = fn(path) -> table|nil, dump = fn(path, table) } (json.load_file / json.dump_file by default)
function M.new(io)
    io = io or {}
    local S = {
        v = M.sanitize(nil), dirty = false, dirty_t = 0.0, now = 0.0, saves = 0, err = "",
        io_load = io.load or (json and json.load_file), io_dump = io.dump or (json and json.dump_file),
        test = { mode = 0, rank = 3, fill = 0.5,     -- HUD test: mode 0 off, 1 forced rank + fill, 2 cycle every 2 s
            mfollow = true, mrank = 3, mfill = 0.5 },  -- Music test: follow the live rank, or use this rank and fill
    }
    return S
end

function M.load(S)
    if not S.io_load then return end
    local ok, t = pcall(S.io_load, M.PATH)
    S.v = M.sanitize(ok and t or nil)
end

function M.touch(S)
    S.dirty, S.dirty_t = true, S.now
end

function M.save(S)
    S.dirty = false
    if not S.io_dump then return false end
    local out = {}
    for k in pairs(M.DEFAULTS) do out[k] = S.v[k] end
    local ok, err = pcall(S.io_dump, M.PATH, out)
    if ok then S.saves = S.saves + 1; S.err = "" else S.err = tostring(err); S.dirty = false end
    return ok
end

-- once per frame: `now` in seconds
function M.tick(S, now)
    S.now = now
    if S.dirty and now - S.dirty_t >= M.SAVE_DELAY_S then M.save(S) end
end

-- ------------------------------------------------------------------ menu

local RULES_LABELS = { "DMC5 (rank gauge)", "MHGU (Devil Hunter style points)" }
local PENALTY_LABELS = { "Every damaging hit (DMC5)", "Knockdown and caught only" }
local ANN_LABELS = { "Off", "Default (Dismal, Crazy, Badass...)", "Dante", "Nico", "Morrison" }
local TEST_LABELS = { "Off", "Force a rank and fill", "Cycle all ranks (rank-up every 2 s)" }
local RANK_NAMES = { [0] = "none", "D", "C", "B", "A", "S", "SS", "SSS" }
M.RANK_NAMES = RANK_NAMES

local function tip(text)
    if imgui.is_item_hovered() then imgui.set_tooltip(text) end
end

local function row_check(S, key, label, help)
    local c, v = imgui.checkbox(label, S.v[key])
    if c then S.v[key] = v; M.touch(S) end
    tip(help)
    return c
end

local function row_enum(S, key, label, labels, help)
    local list = M.ENUMS[key]
    local cur = index_of(list, S.v[key]) or 1
    local c, i = imgui.combo(label, cur, labels)
    if c and list[i] then S.v[key] = list[i]; M.touch(S) end
    tip(help)
    return c
end

local function row_float(S, key, label, lo, hi, fmt, help)
    local c, v = imgui.slider_float(label, S.v[key], lo, hi, fmt)
    if c then S.v[key] = v; M.touch(S) end
    tip(help)
    return c
end

local function pool_index(pool, id)
    for i = 1, #pool do if pool[i] == id then return i end end
    return nil
end

-- the Music rows. mu = { list = fn() -> { {id, label}... }, known = number, status = fn() -> text, available = fn() -> bool, why,
-- start = fn, stop = fn, stop_now = fn, playing = fn() -> bool }
function M.draw_music(S, mu)
    row_check(S, "music_on", "Play DMC5 battle music",
        "Plays DMC5's battle themes during hunts, following your style rank as in DMC5. Needs DevilHunterWildsAudio.dll 1.2.0 and the tracks extracted with tools\\music\\extract_dmc5_music.py. While it's on, Wilds' own battle music is muted (its kill and quest-clear jingles still play); turning it off mid-fight gives Wilds' music back.")
    local c, v = imgui.slider_int("Music volume", S.v.music_volume, 0, 200)
    if c then S.v.music_volume = v; M.touch(S) end
    tip("Loudness of the battle music: 100 = as extracted, up to 200 = twice as loud.")
    row_check(S, "music_riser", "Build-up layer", "The tension layer that swells as the rank gauge fills toward S, as in DMC5.")
    if not mu then return end
    local list = mu.list and mu.list() or {}
    local labels, cur = { "Random (from the list below)" }, 1
    for i = 1, #list do
        labels[#labels + 1] = list[i].label
        if list[i].id == S.v.music_theme then cur = i + 1 end
    end
    local c2, i2 = imgui.combo("Theme", cur, labels)
    if c2 then
        S.v.music_theme = (i2 == 1 or not list[i2 - 1]) and "random" or list[i2 - 1].id
        M.touch(S)
    end
    tip("Which track plays. Random picks one from the ticked list at each fight and keeps it until the fight ends.")
    if mu.known and #list < mu.known then
        imgui.text(string.format("%d of %d tracks found: more tracks: run the extractor (tools\\music\\extract_dmc5_music.py).", #list, mu.known))
    end
    if #list > 0 and imgui.tree_node("Random pool") then
        local pool = S.v.music_random_pool
        for i = 1, #list do
            local id = list[i].id
            local idx = pool_index(pool, id)
            local ch, val = imgui.checkbox(list[i].label .. "##dhw_pool_" .. id, idx ~= nil)
            if ch then
                if val and not idx then pool[#pool + 1] = id
                elseif not val and idx then table.remove(pool, idx) end
                M.touch(S)
            end
        end
        imgui.text("Empty list = the four character themes.")
        imgui.tree_pop()
    end
    if imgui.tree_node("Music test") then
        local T = S.test
        local ch, val = imgui.checkbox("Follow my style rank##dhw_mfollow", T.mfollow)
        if ch then T.mfollow = val end
        tip("On: the music follows your live style rank (or the HUD test's rank when that is running). Off: it uses the rank and fill below.")
        if not T.mfollow then
            local c3, r = imgui.slider_int("Test music rank##dhw_mrank", T.mrank, 0, 7, RANK_NAMES[T.mrank])
            if c3 then T.mrank = r end
            local c4, f = imgui.slider_float("Test music fill##dhw_mfill", T.mfill, 0.0, 1.0, "%.2f")
            if c4 then T.mfill = f end
        end
        if mu.start and imgui.button("Play##dhw_mplay") then mu.start() end
        tip("Starts a fight: the pre-combat part, then full combat after 4 seconds. Works in the hub, no monster needed.")
        imgui.same_line()
        if mu.stop and imgui.button("Stop##dhw_mstop") then mu.stop() end
        tip("Ends the fight: the outro plays (or the track fades out).")
        imgui.same_line()
        if mu.stop_now and imgui.button("Stop now##dhw_mstopnow") then mu.stop_now() end
        tip("Cuts the music with a short fade.")
        if mu.status then imgui.text("State: " .. tostring(mu.status())) end
        imgui.tree_pop()
    end
end

-- ui: { live = table of live values (see DevilHunterWilds.lua), reload_tuning = fn, reset = fn }
function M.draw_menu(S, ui)
    if not imgui.tree_node("Devil Hunter - Wilds") then return end
    row_check(S, "enabled", "Enable",
        "Turns the whole mod off: no scoring, no HUD, no sounds, no Turbo.")
    row_enum(S, "rules", "Rules", RULES_LABELS,
        "DMC5: a gauge fills inside each rank and drains, as in Devil May Cry 5.\nMHGU: the style points system of the Monster Hunter Generations Ultimate Devil Hunter mod.")
    row_enum(S, "penalty", "Penalty", PENALTY_LABELS,
        "What costs you rank when you are hit.\nKnockdown and caught: only being sent flying or grabbed (Monster Hunter has many small hits).\nEvery damaging hit: closest to DMC5, and very strict.")
    if imgui.tree_node("HUD") then
        row_check(S, "hud_show", "Show the style rank", "Draws the style rank letter on screen.")
        row_float(S, "hud_x", "Position X (%)", 0, 100, "%.0f", "Where the rank sits across the screen. 90 is near the right edge, like DMC5.")
        row_float(S, "hud_y", "Position Y (%)", 0, 100, "%.0f", "Where the rank sits down the screen. 34 is upper right, like DMC5, below the game's button hints.")
        row_check(S, "hud_effects", "Effects behind the rank", "The glow, waveform and rings behind the rank letter, as in DMC5. Turn off for a cleaner look or a little less drawing.")
        row_check(S, "hud_caution_halo", "Warning halo", "DMC5's pink pulse behind the letter while a rank is about to drop. Off by default: the letter's warning look and the dissolve already show it.")
        row_check(S, "hud_fx_audio", "Rings follow the game's audio", "The rings react to the game's own sound (sound effects and music of Monster Hunter Wilds only, not other programs), as the DMC5 rings react to its soundtrack. Uses a loopback capture of this process through DevilHunterWildsAudio.dll; if it is not available the rings fall back to reacting to your hits. The state is shown in the REFramework log.")
        row_float(S, "hud_scale", "Scale", 0.3, 3.0, "%.2f", "Size of the rank. 1.00 is the DMC5 look at 1440p; it follows the screen height.")
        local c, i = imgui.combo("HUD test", S.test.mode + 1, TEST_LABELS)
        if c then S.test.mode = i - 1 end
        tip("Shows the rank without playing: force one rank and fill level, or cycle all ranks with a rank-up every 2 seconds.")
        if S.test.mode == 1 then
            local c2, r = imgui.slider_int("Test rank", S.test.rank, 0, 7, RANK_NAMES[S.test.rank])
            if c2 then S.test.rank = r end
            local c3, f = imgui.slider_float("Test fill", S.test.fill, 0.0, 1.0, "%.2f")
            if c3 then S.test.fill = f end
        end
        imgui.tree_pop()
    end
    if imgui.tree_node("Announcer") then
        row_enum(S, "announcer", "Announcer", ANN_LABELS,
            "The voice that calls your rank-ups (and, with Dante, Nico and Morrison, the rank drops).")
        local c, v = imgui.slider_int("Volume", S.v.volume, 0, 100)
        if c then S.v.volume = v; M.touch(S) end
        tip("Loudness of the announcer, 0 to 100.")
        row_check(S, "drop_lines", "Drop lines", "The taunts when a high rank (S or above) is lost to a hit.")
        if ui and ui.test_drop then
            imgui.text("Test a rank-drop line (as if hit at):")
            for r = 5, 7 do
                if r > 5 then imgui.same_line() end
                if imgui.button(RANK_NAMES[r] .. "##dhw_drop" .. r) then ui.test_drop(r) end
            end
            tip("Plays the chosen announcer's line for losing that rank to a hit. Nothing in the game changes.")
        end
        imgui.tree_pop()
    end
    if imgui.tree_node("Music") then
        M.draw_music(S, ui and ui.music)
        imgui.tree_pop()
    end
    if imgui.tree_node("Turbo") then
        row_check(S, "turbo", "Turbo", "Speeds up your own attack animations. Only you, never other hunters or monsters.")
        row_float(S, "turbo_factor", "Speed", 1.0, 1.3, "x%.2f", "1.20 looks right in testing; 1.5 looked off.")
        row_check(S, "turbo_mp_off", "Off in multiplayer", "Your Turbo switches off while other people are in your session (AI support hunters don't count).")
        row_check(S, "turbo_monster_mp_off", "Monster Turbo off in multiplayer", "For monster Turbo (coming later): monsters are shared online, so this keeps them at normal speed there.")
        imgui.tree_pop()
    end
    if ui and ui.reload_tuning and imgui.button("Reload tuning") then ui.reload_tuning() end
    tip("Re-reads data\\DevilHunterWilds\\tune.json (rank numbers) without restarting.")
    if ui and ui.reset and imgui.button("Reset rank and meters") then ui.reset() end
    tip("Sets the style state back to zero.")
    local L = ui and ui.live
    if L and imgui.tree_node("Live values") then
        imgui.text(string.format("Rank %s  fill %.2f  caution %s", RANK_NAMES[L.rank] or "?", L.fill or 0, L.caution and string.format("%.2f", L.caution) or "-"))
        imgui.text(string.format("Skill %.1f  MP %.1f  Concentration %.1f", L.skill or 0, L.mp or 0, L.conc or 0))
        imgui.text(string.format("Last move: %s (%s, summed MV %.1f)", tostring(L.key), L.heavy and "heavy" or "light", L.mv or 0))
        imgui.text(string.format("Weapon %s  action %s  reaction %s  alive %s", tostring(L.weapon), tostring(L.action), tostring(L.reaction), tostring(L.alive)))
        imgui.text(string.format("Last penalty: %s", tostring(L.penalty)))
        imgui.text(string.format("Hits scored %d, taken %d.  Turbo writes %d.  Other people: %d.  Sound: %s", L.scored or 0, L.taken or 0, L.turbo_writes or 0, L.others or 0, tostring(L.sound)))
        if L.error and L.error ~= "" then imgui.text("Problem: " .. L.error) end
        imgui.tree_pop()
    end
    imgui.tree_pop()
end

return M
