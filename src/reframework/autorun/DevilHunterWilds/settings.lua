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
    hud_full_rate = true,          -- redraw the d2d HUD every frame (overrides the d2d plugin's Max Update Rate)
    images_keep = true,            -- (0.2.3) HUD images never unloaded outside the Grand Hub, preloaded while calm there (quest or field); off = 0.2.2
    hud_caution_halo = false, -- DMC5's salmon warning pulse behind the letter (the user: too distracting, off by default)
    hud_fx_audio = true,     -- the HUD rings follow the game's own audio (needs DevilHunterWildsAudio.dll 1.1.0+)
    announcer = "dante",     -- "off" | "default" | "dante" | "nico" | "morrison"
    volume = 100, drop_lines = true,
    turbo = false, turbo_factor = 1.20,
    turbo_mp_off = false,          -- hunter Turbo switches off while other people are in the session
    turbo_monster_mp_off = true,   -- monster Turbo (not built yet) stays off online: monsters are shared
    multihit_fair = true,          -- multi-hits (saw, spin, pierce, arrows) get the 240 fps tick count at any frame rate
    music_on = false,              -- B4: DMC5's battle themes (needs DevilHunterWildsAudio.dll 1.2.0 and the extracted tracks)
    music_volume = 70,
    music_own_volume = 100,        -- the player's own songs (reframework\my_music), on top of music_volume
    music_riser = true,            -- the build-up layer that rises with the gauge toward S
    music_theme = "random",        -- "random" | a track id (nero, dante, v, vm, dmc3_battle_1 ...)
    music_random_pool = { "nero", "dante", "v", "vm" },   -- what Random picks from (empty = these four)
    music_names = 2,               -- 2 = saved since the Special Edition tracks have their real names (M.migrate_names)
    music_phase_follow = "monster", -- Silver Bullet's sections follow "monster" (enrage / low HP) or "rank" (S / SS)
    -- B3: DMC5's health cells and stamina bar (hides Wilds' own two bars; the buff icons stay)
    bars_on = true, bars_x = 4.0, bars_y = 5.0, bars_scale = 0.7,
    bars_low_hp = 25,              -- the health pulses below this % of max HP
    bars_glass = false,            -- Vergil's broken glass behind the cells
    -- B3 add-on: a mini copy of the health cells for each party member, in place of Wilds' party list gauges
    party_bars_on = true, party_bars_scale = 0.3, party_bars_dx = 0.0, party_bars_dy = 0.0,
    -- B3 part 2: DMC5's boss bar for the monster (WildsHUD's own monster bars are switched off in WildsHUD's menu)
    boss_on = true, boss_x = 53.6, boss_y = 94.0, boss_w = 48.0, boss_h = 1.0,
    boss_name = true, boss_stamina = true,
    boss_name_font = "cinzel",
    boss_ailments = true,
    -- B5.1: Devil Trigger level 1 (docs\spec-b5-1-level1.md): looks and sound only, no gameplay effect yet
    dt_on = true,
    dt_pad_combo = 2112,           -- controller combo: a bit mask of the pad's held buttons, set by capture (0 = none).
                                   -- Default RB + X (ace.ACE_PAD_KEY.BITS R1 2048 + R_LEFT 64; the user, 2026-12-16: "just in
                                   -- case people are lazy ... RB+X works fine"). Every two-button combo is taken in Wilds or by
                                   -- Boost (spec section 9 P4): RB + X uses an item, which dt_pad_block keeps from the game
    dt_key = 0,                    -- keyboard key: a VK code, set by capture (0 = none)
    dt_pad_block = true,           -- the game doesn't see the controller combo while it's held (game.lua pad block)
    dt_sound_set = "vergil",       -- "vergil" | "dante" | "nero" | "off"
    dt_volume = 80,
    -- B5.4: Devil Trigger's look on the hunter (dt_aura.lua). "dmc5" = the Doppelganger's blue flame aura; DMC4 comes later
    dt_look = "dmc5",              -- "dmc5" | "off"
    dt_colour = "blue",            -- the look's colour: "blue" (Vergil) | "red" (Dante) | ... (dt_aura.lua M.COLOURS)
    -- B5.3: Devil Trigger's effects (dt_effects.lua). Variety, not power: a little speed, a trickle of health, flinch-only armour
    dt_speed = 1.10,               -- action speed while on (combined with Turbo, capped at x1.33)
    dt_regen = 2.0,                -- HP per second while on
    dt_armour = true,              -- no small flinches while on, and half a second of armour when it starts
    dt_drain_combat_only = false,  -- the gauge only drains while a large monster is in combat
    dt_mp_off = false,             -- the effects switch off while other people are in the session (gauge, sounds, HUD stay)
    -- B5.5 (2026-12-16): per-weapon Devil Trigger effects (dt_weapons.lua): a master switch and one per weapon, all on
    dt_wp_on = true,
    dt_wp_gs = true, dt_wp_sns = true, dt_wp_db = true, dt_wp_ls = true, dt_wp_hammer = true, dt_wp_hh = true,
    dt_wp_lance = true, dt_wp_gl = true, dt_wp_sa = true, dt_wp_cb = true, dt_wp_ig = true, dt_wp_bow = true,
    dt_wp_hbg = true, dt_wp_lbg = true,
    dt_wp_unguardable = true,      -- guard weapons: unguardable attacks can be Perfect Guarded (only Perfect Guarded) in DT
    -- the DT gauge's left edge / vertical middle (screen %) and size: right of Wilds' sharpness gauge (measured at
    -- 2560 x 1440, 2026-12-15: the sharpness blade ends at x ~300, middle y 170)
    dt_hud_x = 12.9, dt_hud_y = 11.8, dt_hud_scale = 0.7,
    diag_fg_watch = true,           -- [DHW-FG] lines in the REFramework log around loads (fgwatch.lua; endless loading screens)
    boss_capture = true,            -- a notch on the health bar at the capture threshold, once the monster is capturable
    boss_capture_style = "light",   -- dark | light: our glass-shard images (2026-12-16; subtle / bold / bright before)
    menu_key = 113,                 -- VK code that opens our own window (F2; Better FPS has F1), 0 = none
    win_text_scale = 1.0,           -- our window's text size (x the screen-scaled default)
    dt_debug_always = false,        -- DEV-ONLY test switch: Devil Trigger held on, gauge full (2026-12-15; dev script only since 12-16)
}
M.FREE_STRINGS = { music_theme = true }   -- strings that are not from a fixed list
-- old saved enum values -> their new names (2026-12-16: the capture mark's three line styles became two shard images)
M.RENAMED = { boss_capture_style = { subtle = "dark", bold = "dark", bright = "light" } }
M.MAX_POOL = 512       -- the Random pool can hold own songs too (0.2.4; 64 before)
M.ENUMS = {
    rules = { "dmc5", "mhgu" },
    penalty = { "every_hit", "knockdown_caught" },
    announcer = { "off", "default", "dante", "nico", "morrison" },
    music_phase_follow = { "monster", "rank" },
    boss_name_font = { "cinzel", "cinzel_black", "old_english", "felix", "segoe" },
    dt_sound_set = { "vergil", "dante", "nero", "off" },
    dt_look = { "dmc5", "off" },
    dt_colour = { "blue", "red", "purple", "green", "gold", "cyan", "white",
                  "dark_blue", "dark_red", "dark_purple", "dark_green", "dark_gold", "dark_cyan" },
    boss_capture_style = { "light", "dark" },
}
M.INTS = { dt_pad_combo = true, dt_key = true, menu_key = true }   -- whole numbers (a button mask / a VK code)
M.RANGES = {
    hud_x = { 0, 100 }, hud_y = { 0, 100 }, hud_scale = { 0.3, 3.0 }, volume = { 0, 100 }, turbo_factor = { 1.0, 1.3 },
    music_own_volume = { 0, 200 },
    music_volume = { 0, 200 },   -- above 100 amplifies (the user asked for 200, 2026-12-09)
    bars_x = { 0, 100 }, bars_y = { 0, 100 }, bars_scale = { 0.3, 2.0 }, bars_low_hp = { 0, 50 },
    party_bars_scale = { 0.1, 1.5 }, party_bars_dx = { -60, 60 }, party_bars_dy = { -60, 60 },
    boss_x = { 0, 100 }, boss_y = { 0, 100 }, boss_w = { 10, 100 }, boss_h = { 0.3, 3.0 },
    dt_pad_combo = { 0, 4294967295 }, dt_key = { 0, 254 }, menu_key = { 0, 254 }, win_text_scale = { 0.75, 1.75 }, dt_volume = { 0, 100 },
    dt_speed = { 1.0, 1.3 }, dt_regen = { 0, 5 },
    dt_hud_x = { 0, 100 }, dt_hud_y = { 0, 100 }, dt_hud_scale = { 0.3, 2.0 },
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
                if M.INTS[k] then v = math.floor(v) end
                out[k] = v
            end
        elseif type(d) == "string" then
            local list = M.ENUMS[k]
            local ren = M.RENAMED[k]
            if ren and type(v) == "string" and ren[v] then v = ren[v] end   -- an old saved value moved to its new name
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
            mfollow = true, mrank = 3, mfill = 0.5,    -- Music test: follow the live rank, or use this rank and fill
        boss = false,                              -- Monster bar test: a scripted sequence (never saved)
        bars = false },                            -- Bars test: a scripted sequence instead of the game's values (never saved)
    }
    return S
end

-- Until 0.2.4 the track `vergil` was called "Bury the Light", but it is Vergil Battle-1 (music.EVENT_NAME). Settings from
-- then get the real Bury the Light (`vm`) instead, once: `music_names` is saved with them, so picking Vergil Battle-1
-- afterwards sticks.
function M.migrate_names(t)
    if type(t) ~= "table" or t.music_names == 2 then return t end
    if t.music_theme == "vergil" then t.music_theme = "vm" end
    local pool = t.music_random_pool
    if type(pool) == "table" then
        for i = 1, #pool do if pool[i] == "vergil" then pool[i] = "vm" end end   -- sanitize drops a double
    end
    t.music_names = 2
    return t
end

function M.load(S)
    if not S.io_load then return end
    local ok, t = pcall(S.io_load, M.PATH)
    S.v = M.sanitize(ok and M.migrate_names(t) or nil)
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
local NAME_FONT_LABELS = { "Cinzel (Roman capitals)", "Cinzel Black (heavier)", "Old English (blackletter)",
    "Felix Titling", "Segoe UI (plain, the old font)" }
local CAPTURE_STYLE_LABELS = { "Light (white glass shard)", "Dark (smoky glass shard)" }
local PHASE_LABELS = { "The monster (enraged, low HP)", "Your style rank (S, SS)" }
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

-- the Music rows. mu = { list = fn() -> { {id, label}... }, known = number, status = fn() -> text, warn = fn() -> text|nil,
-- available = fn() -> bool, why,
-- start = fn, stop = fn, stop_now = fn, playing = fn() -> bool }
function M.draw_music(S, mu)
    row_check(S, "music_on", "Play DMC5 battle music",
        "Plays DMC5's battle themes during hunts, following your style rank as in DMC5. Needs this release's DevilHunterWildsAudio.dll and the tracks extracted with the DHW Music Extractor, or your own songs in reframework\\my_music. While it's on, Wilds' own battle music is muted (its kill and quest-clear jingles still play); turning it off mid-fight gives Wilds' music back.")
    local c, v = imgui.slider_int("Music volume", S.v.music_volume, 0, 200)
    if c then S.v.music_volume = v; M.touch(S) end
    tip("Loudness of the battle music: 100 = as extracted, up to 200 = twice as loud.")
    row_check(S, "music_riser", "Build-up layer", "The tension layer that swells as the rank gauge fills toward S, as in DMC5.")
    row_enum(S, "music_phase_follow", "Silver Bullet follows", PHASE_LABELS,
        "Silver Bullet is DMC5's boss music: an opening section, a Devil Trigger section and a final rush, with no rank layers.\nThe monster: the Devil Trigger section once it enrages, the rush below 30% health (neither goes back in the same fight).\nYour style rank: opening through A, Devil Trigger at S, rush at SS and SSS.")
    if not mu then return end
    local warn = mu.warn and mu.warn()
    if warn then imgui.text(warn) end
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
    -- (0.2.5) a theme could be chosen here while nothing would play, without a word (a Nexus comment, 2026-12-28)
    local why
    if not S.v.enabled then why = "the mod is turned off (Enable, at the top)."
    elseif not S.v.music_on then why = "tick \"Play DMC5 battle music\" above."
    else why = mu.problem and mu.problem() end
    if why then imgui.text("No DMC5 music will play: " .. why) end
    if mu.theme_missing and mu.theme_missing() then
        imgui.text("The theme you chose isn't installed, so a random one plays instead.")
    end
    local n_dmc5 = 0
    for i = 1, #list do if not list[i].own then n_dmc5 = n_dmc5 + 1 end end
    -- not for a player who only uses own songs
    if mu.known and n_dmc5 < mu.known and (n_dmc5 > 0 or #list == 0) then
        imgui.text(string.format("%d of %d DMC5 tracks found: more tracks: run the DHW Music Extractor.", n_dmc5, mu.known))
    end
    if mu.own then
        local own = mu.own()
        local c4, v4 = imgui.slider_int("Own songs volume", S.v.music_own_volume, 0, 200)
        if c4 then S.v.music_own_volume = v4; M.touch(S) end
        tip("For your own songs only, on top of the music volume. 100 is about as loud as the DMC5 themes for most songs.")
        if own.state == "old" then
            imgui.text("Your own songs need the new DevilHunterWildsAudio.dll: close the game and copy it again.")
        else
            imgui.text(own.count > 0 and string.format("Your own songs: %d found.", own.count)
                or "Your own songs: none yet. Put them in reframework\\my_music in the game folder.")
            if own.skipped > 0 then
                imgui.text(string.format("%d file(s) there can't be played: use MP3, FLAC, OGG or WAV.", own.skipped))
            end
        end
        if mu.own_refresh and imgui.button("Look for new songs##dhw_mown") then mu.own_refresh() end
        tip("Reads reframework\\my_music again. Your songs then show up under Theme and in the Random pool. They start with the fight, loop, and fade out at the end; they don't change with your style rank.")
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
        imgui.text("Empty list = the four character themes (without them: every track).")
        imgui.tree_pop()
    end
    if imgui.tree_node("Test##dhw_musictest") then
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
        if mu.testing and mu.testing() then   -- they end the test only, never a real fight's music
            imgui.same_line()
            if mu.stop and imgui.button("Stop##dhw_mstop") then mu.stop() end
            tip("Ends the test: the outro plays (or the track fades out). In a real fight, the fight's music then comes back.")
            imgui.same_line()
            if mu.stop_now and imgui.button("Stop now##dhw_mstopnow") then mu.stop_now() end
            tip("Ends the test with a short fade.")
        end
        if mu.status then imgui.text("State: " .. tostring(mu.status())) end
        imgui.tree_pop()
    end
end

-- Menu layout (tidied 2026-12-15, the user: "things are starting to get cluttered"): Enable, then six sections. Inside a
-- section the main choices come first; positions and sizes, tests and read-outs sit in collapsed sub-nodes.
local function node(label) return imgui.tree_node(label) end
local function pop() imgui.tree_pop() end

-- ------------------------------------------------------------------ our window's look (level 1: a DMC5 theme)
-- 2026-12-15, the user: "start with level 1" (a themed window), level 2 (a fully custom DMC menu like MHGU's) on hold
-- until 0.2 is finished. Colours from DMC5's own menu kit (MHGU reference dmc-ui\gamefiles\dmc5, ui3000 / ui3100):
-- the near-black warm charcoal panel (ui3005, mean 25,23,22), gunmetal bars, the steel-navy selection box (ui3006),
-- thin gold trim (ui3100's rails) and the pale blue of its gems for marks. Square corners. Title and section headers in
-- Cinzel Bold (OFL, shipped as reframework\fonts\DevilHunterWilds_Cinzel-Bold.ttf); everything else the plain font.
local function abgr(r, g, b, a) return ((a or 255) << 24) | (b << 16) | (g << 8) | r end
M.THEME_COLS = {   -- ImGuiCol index -> colour (REFramework's ImGui: same indices Better FPS uses)
    [0] = abgr(228, 226, 220),          -- Text
    [1] = abgr(125, 122, 118),          -- TextDisabled
    [2] = abgr(22, 21, 20, 242),        -- WindowBg: the charcoal panel
    [4] = abgr(26, 25, 24, 248),        -- PopupBg (tooltips, combo lists)
    [5] = abgr(120, 100, 64, 200),      -- Border: dim gold trim
    [6] = abgr(0, 0, 0, 0),             -- BorderShadow
    [7] = abgr(36, 38, 42),             -- FrameBg (boxes, slider rails)
    [8] = abgr(44, 58, 80),             -- FrameBgHovered
    [9] = abgr(54, 74, 104),            -- FrameBgActive
    [10] = abgr(30, 29, 28),            -- TitleBg
    [11] = abgr(34, 44, 60),            -- TitleBgActive: steel navy
    [12] = abgr(22, 21, 20, 200),       -- TitleBgCollapsed
    [14] = abgr(18, 17, 16),            -- ScrollbarBg
    [15] = abgr(60, 62, 66),            -- ScrollbarGrab
    [16] = abgr(80, 96, 120),
    [17] = abgr(100, 130, 170),
    [18] = abgr(165, 200, 240),         -- CheckMark: the gems' pale blue
    [19] = abgr(110, 140, 180),         -- SliderGrab
    [20] = abgr(165, 200, 240),
    [21] = abgr(42, 46, 52),            -- Button: gunmetal
    [22] = abgr(44, 62, 90),
    [23] = abgr(60, 86, 124),
    [24] = abgr(40, 44, 50),            -- Header (tree nodes, selected rows)
    [25] = abgr(44, 62, 90),
    [26] = abgr(60, 86, 124),
    [27] = abgr(120, 100, 64, 200),     -- Separator: gold
    [28] = abgr(170, 140, 90),
    [29] = abgr(200, 170, 110),
    [30] = abgr(120, 100, 64, 80),      -- ResizeGrip
    [31] = abgr(170, 140, 90, 170),
    [32] = abgr(200, 170, 110),
}
M.THEME_VARS = {   -- ImGuiStyleVar index -> value: square corners, a thin border, a little more air
    { 3, 0.0 }, { 4, 1.0 }, { 12, 0.0 }, { 19, 0.0 }, { 21, 0.0 },
    { 2, { 12, 10 } }, { 11, { 6, 4 } }, { 14, { 8, 6 } },
}
M.FONT_FILE = "DevilHunterWilds_Cinzel-Bold.ttf"
local FONT_CINZEL = nil
local in_window = false
-- text sizes in our window (px), set each frame by draw_window: REFramework's default 16 px is a 1080p size, so it
-- follows the screen height (21 px at 1440p) times the "Text size" setting; headers x1.3, the title x1.4
local SZ_BODY, SZ_HEAD, SZ_TITLE = 16, 19, 21

-- once at load: ImGui wants its fonts loaded up front (sizes are pushed per frame: push_font_size). A missing font only
-- loses the lettering.
function M.load_fonts()
    if not (imgui and imgui.load_font) then return false end
    local ok, r = pcall(imgui.load_font, M.FONT_FILE, 24)
    FONT_CINZEL = ok and r or nil
    return FONT_CINZEL ~= nil
end

local function screen_h()
    if imgui.get_display_size then
        local ok, d = pcall(imgui.get_display_size)
        if ok and d and d.y and d.y > 0 then return d.y end
    end
    return 1080
end
local function text_sizes(S)
    local base = 16
    if imgui.get_default_font_size then
        local ok, d = pcall(imgui.get_default_font_size)
        if ok and type(d) == "number" and d > 0 then base = d end
    end
    local b = math.floor(base * screen_h() / 1080 * (S.v.win_text_scale or 1.0) + 0.5)
    SZ_BODY, SZ_HEAD, SZ_TITLE = b, math.floor(b * 1.3 + 0.5), math.floor(b * 1.4 + 0.5)   -- Cinzel draws lowercase as small capitals: bigger to read as tall as the text
end

local function push_var(idx, v)
    if type(v) == "table" then
        if not (Vector2f and Vector2f.new) then return false end   -- a plain table would be ignored and unbalance the pops
        v = Vector2f.new(v[1], v[2])
    end
    return pcall(imgui.push_style_var, idx, v)
end
local function theme_push()
    local nc, nv = 0, 0
    for idx, col in pairs(M.THEME_COLS) do if pcall(imgui.push_style_color, idx, col) then nc = nc + 1 end end
    for i = 1, #M.THEME_VARS do local p = M.THEME_VARS[i]; if push_var(p[1], p[2]) then nv = nv + 1 end end
    return nc, nv
end
local function theme_pop(nc, nv)
    if nv > 0 then pcall(imgui.pop_style_var, nv) end
    if nc > 0 then pcall(imgui.pop_style_color, nc) end
end
-- push a font (or nil = keep the current one) at a size; returns what to pop
local function font_push(font, size)
    local f = font ~= nil and pcall(imgui.push_font, font)
    local z = size ~= nil and imgui.push_font_size ~= nil and pcall(imgui.push_font_size, size)
    return f, z
end
local function font_pop(f, z)
    if z then imgui.pop_font_size() end
    if f then imgui.pop_font() end
end
-- a top-level section header: Cinzel in our window, the plain font in REFramework's menu
local function head(label)
    if not in_window then return imgui.tree_node(label) end
    local f, z = font_push(FONT_CINZEL, SZ_HEAD)
    local ok, r = pcall(imgui.tree_node, label)
    font_pop(f, z)
    if not ok then error(r) end
    return r
end

-- our own mouse cursor: Wilds hides the system cursor outside REFramework's menu, so while our window is open an arrow
-- is drawn at the mouse on the foreground draw list (above every window, combo list and tooltip). Points of a classic
-- arrow, tip at (0, 0), in px at 1080p.
local ARROW = { { 0, 0 }, { 0, 17 }, { 4, 13 }, { 7, 20 }, { 10, 19 }, { 7, 12 }, { 12, 12 } }
local ARROW_FILL, ARROW_EDGE = abgr(232, 236, 244), abgr(10, 10, 12)
function M.draw_cursor()
    local okd, dl = pcall(imgui.get_foreground_draw_list)
    local okm, m = pcall(imgui.get_mouse)
    if not (okd and dl and okm and m and Vector2f and Vector2f.new) then return end
    local k = screen_h() / 1080
    local x, y = m.x, m.y
    dl:path_clear()
    for i = 1, #ARROW do dl:path_line_to(Vector2f.new(x + ARROW[i][1] * k, y + ARROW[i][2] * k)) end
    dl:path_fill_concave(ARROW_FILL)
    for i = 1, #ARROW do dl:path_line_to(Vector2f.new(x + ARROW[i][1] * k, y + ARROW[i][2] * k)) end
    dl:path_stroke(ARROW_EDGE, 1, 1.5 * k)   -- 1 = ImDrawFlags_Closed
end

-- HUD > Style rank
local function draw_rank(S)
    row_check(S, "hud_show", "Show the style rank", "Draws the style rank letter on screen.")
    row_check(S, "hud_effects", "Effects behind the rank", "The glow, waveform and rings behind the rank letter, as in DMC5. Turn off for a cleaner look or a little less drawing.")
    row_check(S, "hud_caution_halo", "Warning halo", "DMC5's pink pulse behind the letter while a rank is about to drop. Off by default: the letter's warning look and the dissolve already show it.")
    row_check(S, "hud_fx_audio", "Rings follow the game's audio", "The rings react to the game's own sound (sound effects and music of Monster Hunter Wilds only, not other programs), as the DMC5 rings react to its soundtrack. Uses a loopback capture of this process through DevilHunterWildsAudio.dll; if it is not available the rings fall back to reacting to your hits. The state is shown in the REFramework log.")
    if node("Position and size##dhw_rankpos") then
        row_float(S, "hud_x", "Position X (%)", 0, 100, "%.0f", "Where the rank sits across the screen. 90 is near the right edge, like DMC5.")
        row_float(S, "hud_y", "Position Y (%)", 0, 100, "%.0f", "Where the rank sits down the screen. 34 is upper right, like DMC5, below the game's button hints.")
        row_float(S, "hud_scale", "Scale", 0.3, 3.0, "%.2f", "Size of the rank. 1.00 is the DMC5 look at 1440p; it follows the screen height.")
        pop()
    end
    if node("Test##dhw_ranktest") then
        local c, i = imgui.combo("HUD test", S.test.mode + 1, TEST_LABELS)
        if c then S.test.mode = i - 1 end
        tip("Shows the rank without playing: force one rank and fill level, or cycle all ranks with a rank-up every 2 seconds.")
        if S.test.mode == 1 then
            local c2, r = imgui.slider_int("Test rank", S.test.rank, 0, 7, RANK_NAMES[S.test.rank])
            if c2 then S.test.rank = r end
            local c3, f = imgui.slider_float("Test fill", S.test.fill, 0.0, 1.0, "%.2f")
            if c3 then S.test.fill = f end
        end
        pop()
    end
end

-- HUD > Health and stamina bars. ui.bars_status / ui.party_status = fn() -> text (optional).
function M.draw_bars(S, ui)
    row_check(S, "bars_on", "DMC5 health and stamina bars",
        "Draws Devil May Cry 5's health cells and stamina bar and hides Monster Hunter Wilds' own two bars. The buff icons, sharpness and weapon gauges stay the game's own. Heat, cold, bleeding and max health loss show on our bars. Turning this off brings the game's bars back at once.")
    row_float(S, "bars_low_hp", "Low health pulse below (%)", 0, 50, "%.0f", "The health pulses, as in DMC5, when you are at or below this share of your max health. 0 turns the low health pulse off (danger and bleeding still pulse).")
    row_check(S, "bars_glass", "Vergil's glass", "DMC5's broken glass behind the health cells.")
    row_check(S, "party_bars_on", "Party health bars",
        "Draws a small copy of the DMC5 health cells for each support hunter and online player, in place of the game's party list health gauges. Names, weapon icons and status icons stay the game's own. Turning this off brings the game's gauges back at once.")
    if node("Position and size##dhw_barspos") then
        row_float(S, "bars_x", "Position X (%)", 0, 100, "%.1f", "Where the top-left of the health cells sits across the screen.")
        row_float(S, "bars_y", "Position Y (%)", 0, 100, "%.1f", "Where the top-left of the health cells sits down the screen.")
        row_float(S, "bars_scale", "Size", 0.3, 2.0, "%.2f", "Size of both bars. 0.70 makes ten cells about as long as the game's own health bar at 1440p.")
        row_float(S, "party_bars_scale", "Party bar size", 0.1, 1.5, "%.2f", "Size of the party health cells. The player's own cells use the Size above.")
        row_float(S, "party_bars_dx", "Party bar offset X", -60, 60, "%.1f", "Moves every party bar sideways from the game's gauge spot (in 1920 x 1080 screen units).")
        row_float(S, "party_bars_dy", "Party bar offset Y", -60, 60, "%.1f", "Moves every party bar up or down from the game's gauge spot (in 1920 x 1080 screen units).")
        pop()
    end
    if node("Test##dhw_barstest_n") then
        local c, v = imgui.checkbox("Bars test##dhw_barstest", S.test.bars)
        if c then S.test.bars = v end
        tip("Ignores the game and cycles a scripted sequence every 3 seconds: filling, a hit with red health, a heal, heat, cold, danger, exhausted, extra stamina, max health loss and the second row growing. Works in the hub. Doesn't hide or change the game's own bars.")
        if ui and ui.bars_status then imgui.text(tostring(ui.bars_status())) end
        if ui and ui.party_status then imgui.text(tostring(ui.party_status())) end
        pop()
    end
end

-- HUD > Monster bar. ui.boss_status = fn() -> text, ui.boss_wilds_warning = fn() -> bool (both optional).
function M.draw_boss(S, ui)
    row_check(S, "boss_on", "DMC5 monster bar",
        "Draws DMC5's boss vitality bar for the large monster you are fighting: its health with the recent-damage chunk, and above it its stamina (the tired timer while it is tired). Status icons and damage numbers stay WildsHUD's. Switch WildsHUD's own monster health and stamina bars off in WildsHUD's menu.")
    if ui and ui.boss_wilds_warning and ui.boss_wilds_warning() then
        imgui.text("WildsHUD's monster health / stamina bar is also on: switch it off in WildsHUD's menu.")
    end
    row_check(S, "boss_name", "Monster name", "A small name above the left end of the bar (Wilds can have two large monsters). Untick to hide it.")
    if S.v.boss_name then
        row_enum(S, "boss_name_font", "Name font", NAME_FONT_LABELS,
            "The monster name's font. Cinzel is the default. A font that isn't installed falls back to the system font.")
    end
    row_check(S, "boss_stamina", "Monster stamina bar", "The small bar under the name, above the health bar: the monster's stamina, or its tired timer.")
    row_check(S, "boss_ailments", "Ailment buildup", "Icons for the monster's ailments (paralysis, sleep, blast, stun, poison, exhaust, tranquilizer) with a gauge under each: how close it is (white), or the time left while it's active (amber). Next to the name, or in its place when the name is off. Only ailments that have started building up are shown.")
    row_check(S, "boss_capture", "Capture mark", "Once the monster is weak enough to capture, a notch on its health bar marks the threshold. Wilds only says when a monster becomes capturable, so the notch goes where that happened (on the 5 % step it crossed: 25 % on the monsters measured).")
    if S.v.boss_capture then
        row_enum(S, "boss_capture_style", "Capture mark style", CAPTURE_STYLE_LABELS,
            "How the capture mark looks: a glass shard across the bar with a crystal at the exact threshold. Light: white glass with a dark outline. Dark: smoky glass with a light edge.")
    end
    if node("Position and size##dhw_bosspos") then
        row_float(S, "boss_x", "Position X (%)", 0, 100, "%.1f", "Where the centre of the bar sits across the screen.")
        row_float(S, "boss_y", "Position Y (%)", 0, 100, "%.1f", "Where the centre line of the health bar sits down the screen. 94 is the bottom, as in DMC5.")
        row_float(S, "boss_w", "Width (%)", 10, 100, "%.1f", "The width of the bar as a share of the screen width. 48 is about half the screen, as in DMC5.")
        row_float(S, "boss_h", "Height", 0.3, 3.0, "%.2f", "Height of the bar. 1.00 is the art's size at 1080p; it follows the screen height.")
        pop()
    end
    if node("Test##dhw_bosstest_n") then
        local c, v = imgui.checkbox("Monster bar test##dhw_bosstest", S.test.boss)
        if c then S.test.boss = v; if not v then S.test.boss_low = false end end
        tip("Ignores the game and loops a scripted fight every 40 seconds: filling, single hits, a flurry, a big hit, a heal, tired, another monster and death. Works in the hub.")
        local c2, v2 = imgui.checkbox("Low HP test (capture mark)##dhw_bosstestlow", S.test.boss_low == true)
        if c2 then S.test.boss_low = v2; if v2 then S.test.boss = true end end
        tip("Shows just the bar, still, at low health with the capture mark (25 %), to check how the mark looks. Turns the monster bar test on with it.")
        if ui and ui.boss_status then imgui.text(tostring(ui.boss_status())) end
        pop()
    end
end

-- HUD > Devil Trigger gauge
local function draw_dt_gauge(S)
    row_float(S, "dt_hud_x", "Gauge X (%)", 0, 100, "%.1f", "Where the Devil Trigger gauge's left end sits (percent of the screen width). The default puts it just right of Wilds' sharpness gauge.")
    row_float(S, "dt_hud_y", "Gauge Y (%)", 0, 100, "%.1f", "Where the Devil Trigger gauge's middle sits (percent of the screen height). The default lines it up with Wilds' sharpness gauge.")
    row_float(S, "dt_hud_scale", "Gauge size", 0.3, 2.0, "%.2f", "Size of the Devil Trigger gauge.")
end

local DT_SET_LABELS = { "Vergil", "Dante", "Nero", "Off" }
local DT_LOOK_LABELS = { "Devil May Cry 5", "Off" }
-- in step with M.ENUMS.dt_colour, dt_aura.lua M.COLOURS and tools\build_dt_layers.py COLOURS (dt_aura_test checks)
local DT_COLOUR_LABELS = { "Blue (Vergil)", "Red (Dante)", "Purple", "Green", "Gold", "Cyan", "White",
                           "Dark blue", "Dark red", "Dark purple", "Dark green", "Dark gold", "Dark cyan" }

-- Devil Trigger > Weapon effects: { settings key, label, one-line tooltip }, in weapon id order (dt_weapons.lua M.SHORT)
local DT_WP_ROWS = {
    { "dt_wp_gs", "Great Sword", "Charged slashes reach each charge level twice as fast." },
    { "dt_wp_sns", "Sword and Shield", "Your sharpness doesn't wear down." },
    { "dt_wp_db", "Dual Blades", "A perfect dodge gives your stamina back, in and out of Demon Mode. Archdemon's gauge stops draining." },
    { "dt_wp_ls", "Long Sword", "Your Spirit level doesn't fade, and a landed Foresight Slash or Iai Spirit Slash takes it straight to red." },
    { "dt_wp_hammer", "Hammer", "Charges build twice as fast, and a won offset gives the next charge at full level at once." },
    { "dt_wp_hh", "Hunting Horn", "Your songs don't run down, and a landed Offset Melody refreshes every song to full." },
    { "dt_wp_lance", "Lance", "Power Guard costs no stamina, and a Perfect Guard refills your stamina. Plain guards cost the normal amount." },
    { "dt_wp_gl", "Gunlance", "Wyvern's Fire charges up four times as fast." },
    { "dt_wp_sa", "Switch Axe", "The Amped state holds, and a landed Counter or Offset Rising Slash refills the Switch gauge." },
    { "dt_wp_cb", "Charge Blade", "A Guard Point or perfect guard refills your phials, and the Element (shield) boost holds." },
    { "dt_wp_ig", "Insect Glaive", "Extract timers stand still and your Kinsect never tires." },
    { "dt_wp_bow", "Bow", "Charging shots costs no stamina, and the Trick Arrow gauge fills twice as fast from shots that land." },
    { "dt_wp_hbg", "Heavy Bowgun", "Ignition fires one and a half times as fast, and the gauge refills twice as fast outside it." },
    { "dt_wp_lbg", "Light Bowgun", "Focus Blast ammo comes back three times as fast." },
}

-- The "Devil Trigger" section. dt = { status = fn() -> text, press / fill / empty = fn(), pad_text / key_text = fn() -> text,
-- capture_pad / capture_key / clear_pad / clear_key = fn(), capture_text = fn() -> text|nil } (all optional).
function M.draw_dt(S, dt)
    row_check(S, "dt_on", "Devil Trigger",
        "Spend your MP gauge for a short Devil Trigger: a little faster, a trickle of health, no small flinches and no roars.")
    local broken = dt and dt.problem and dt.problem()
    if broken then imgui.text(broken) end
    if dt then
        -- 2026-12-16 F2 clean-up: both buttons first, then the block switch; a clear line when neither is set
        if (S.v.dt_pad_combo or 0) == 0 and (S.v.dt_key or 0) == 0 then
            imgui.text("No Devil Trigger button set yet: set a controller combo or a keyboard key below.")
        end
        local waiting = dt.capture_text and dt.capture_text()
        if dt.pad_text then imgui.text("Controller combo: " .. tostring(dt.pad_text())) end
        imgui.same_line()
        if dt.capture_pad and imgui.button("Set##dhw_dtpad") then dt.capture_pad() end
        tip("Click, then hold the buttons you want together for a moment (up to 4 seconds), and let go. The default is RB + X (hold RB, press X).")
        imgui.same_line()
        if dt.clear_pad and imgui.button("Clear##dhw_dtpadclear") then dt.clear_pad() end
        if dt.key_text then imgui.text("Keyboard key: " .. tostring(dt.key_text())) end
        imgui.same_line()
        if dt.capture_key and imgui.button("Set##dhw_dtkey") then dt.capture_key() end
        tip("Click, then press the key you want within 4 seconds.")
        imgui.same_line()
        if dt.clear_key and imgui.button("Clear##dhw_dtkeyclear") then dt.clear_key() end
        if waiting then imgui.text(waiting) end
        row_check(S, "dt_pad_block", "Block the game's use of the combo and key",
            "While your controller combo or keyboard key is held, the game doesn't get those buttons, so they don't also use an item or attack. For the combo: hold the first button, then press the second (a button pressed alone first still reaches the game).")
        imgui.text("(The button and key do nothing while this window is open.)")
    end
    if node("Effects##dhw_dtfx") then
        row_float(S, "dt_speed", "Speed", 1.0, 1.3, "x%.2f", "Speed while in Devil Trigger (combined with Turbo, capped at x1.33).")
        row_float(S, "dt_regen", "Health regen (HP per second)", 0, 5, "%.1f", "Health you slowly win back each second while in Devil Trigger. 0 turns it off.")
        row_check(S, "dt_armour", "Armour", "While in Devil Trigger small hits don't stop you and monster roars don't make you cover your ears; big hits still knock you back. You start it with half a second of armour. Damage still lands.")
        pop()
    end
    if node("Gauge and multiplayer##dhw_dtgauge_mp") then
        row_check(S, "dt_drain_combat_only", "Drain only in combat", "The gauge only runs down while a large monster is in combat, so you can keep Devil Trigger between fights.")
        row_check(S, "dt_mp_off", "Effects off in multiplayer", "Speed, health, armour and weapon effects switch off while other people are in your session (AI support hunters don't count). The gauge, sounds and HUD stay.")
        draw_dt_gauge(S)        -- the gauge's position and size (also under HUD > Devil Trigger gauge)
        pop()
    end
    if node("Weapon effects##dhw_dtwp") then
        row_check(S, "dt_wp_on", "Weapon effects",
            "Each weapon gets its own Devil Trigger effect that rewards playing it well: its gauge or timer is lifted, or its skill moves (perfect dodges, Perfect Guards, counters, offsets) pay it out. Turn this off to switch all of them off; the switches below pick single weapons.")
        for i = 1, #DT_WP_ROWS do
            local r = DT_WP_ROWS[i]
            row_check(S, r[1], r[2], r[3])
        end
        row_check(S, "dt_wp_unguardable", "Perfect Guard unguardable attacks",
            "Weapons that can guard (Great Sword, Sword and Shield, Lance, Gunlance, Charge Blade, Heavy Bowgun): attacks you normally can't guard can be Perfect Guarded during Devil Trigger, and only Perfect Guarded; a plain guard still fails. With the Guard Up skill those attacks are left to the game.")
        pop()
    end
    if node("Look##dhw_dtlook") then
        row_enum(S, "dt_look", "Look", DT_LOOK_LABELS,
            "What Devil Trigger looks like on your hunter.\nDevil May Cry 5: a ring of rising flames and lightning when it starts, a glowing aura while it lasts, and a burst when it ends. Only you see it.")
        row_enum(S, "dt_colour", "Colour", DT_COLOUR_LABELS,
            "The colour of the Devil Trigger look.\nBlue is Vergil's, Red is Dante's. The dark versions are dimmer.")
        pop()
    end
    if node("Sounds##dhw_dtsnd") then
        row_enum(S, "dt_sound_set", "Sounds", DT_SET_LABELS,
            "Whose Devil Trigger sounds play when it starts and ends (from Devil May Cry 5).")
        local c, v = imgui.slider_int("Sound volume##dhw_dtvol", S.v.dt_volume, 0, 100)
        if c then S.v.dt_volume = v; M.touch(S) end
        tip("Loudness of the Devil Trigger sounds, 0 to 100.")
        pop()
    end
    if node("Test and debug##dhw_dttest") then
        if dt and dt.status then imgui.text(tostring(dt.status())) end
        if dt and dt.press and imgui.button("Trigger / end DT##dhw_dtpress") then dt.press() end
        tip("Test button: the same as pressing your Devil Trigger button.")
        imgui.same_line()
        if dt and dt.fill and imgui.button("Fill gauge##dhw_dtfill") then dt.fill() end
        tip("Test button: sets the gauge to full.")
        imgui.same_line()
        if dt and dt.empty and imgui.button("Empty gauge##dhw_dtempty") then dt.empty() end
        tip("Test button: sets the gauge to zero.")
        if rawget(_G, "DHW_DEV") then   -- dev only (the dev script defines DHW_DEV; it never ships): see the glue's dt_frame
            row_check(S, "dt_debug_always", "Debug: Devil Trigger always on",
                "Dev only, for testing: keeps the gauge full and Devil Trigger on at all times (it starts again a second after any end). Turn it off for normal play.")
        end
        pop()
    end
end

-- ui: { live = table of live values (see DevilHunterWilds.lua), reload_tuning = fn, reset = fn, music, dt, ... }
-- (0.2.5) what keeps the HUD from showing (the d2d plugin or images missing), at the top of both menus
local function draw_notice(ui)
    local n = ui and ui.notice and ui.notice()
    if n then imgui.text("WARNING: " .. n) end
end

function M.draw_body(S, ui)
    draw_notice(ui)
    row_check(S, "enabled", "Enable",
        "Turns the whole mod off: no scoring, no HUD, no sounds, no Turbo, no Devil Trigger.")
    if S.v.dt_debug_always and rawget(_G, "DHW_DEV") then imgui.text("Debug: Devil Trigger is held on (Devil Trigger > Test and debug).") end
    if head("Style##dhw_style") then
        row_enum(S, "rules", "Rules", RULES_LABELS,
            "DMC5: a gauge fills inside each rank and drains, as in Devil May Cry 5.\nMHGU: the style points system of the Monster Hunter Generations Ultimate Devil Hunter mod.")
        row_enum(S, "penalty", "Penalty", PENALTY_LABELS,
            "What costs you rank when you are hit.\nKnockdown and caught: only being sent flying or grabbed (Monster Hunter has many small hits).\nEvery damaging hit: closest to DMC5, and very strict.")
        row_check(S, "multihit_fair", "Fair multi-hits (240 fps ticks)",
            "Attacks that hit many times while they touch (Charge Blade saw and spin, pierce shots, Bow arrows) lose up to about one hit at lower frame rates, because the game checks contact once per frame. This gives every frame rate the hit count of 240 fps on average. The game still decides every hit and its limits. Below about 33 fps a few hits are still lost (at most one per frame).")
        pop()
    end
    -- 2026-12-16 F2 clean-up: Devil Trigger (0.2's headline) right after Style
    if head("Devil Trigger##dhw_dt") then M.draw_dt(S, ui and ui.dt); pop() end
    if head("HUD##dhw_hud") then
        row_check(S, "hud_full_rate", "Redraw the HUD every frame", "The d2d plugin redraws at most 60 times a second by default, so above 60 fps the HUD only moves every other frame. While this is on and the d2d plugin's Max Update Rate is still at its default of 60, Devil Hunter - Wilds lifts that limit. The limit is shared, so other d2d mods redraw every frame too, which costs a little performance. If you set the d2d plugin's Max Update Rate yourself (anything but 60), your value is used.")
        row_check(S, "images_keep", "Keep HUD images loaded outside the hub", "During quests and out in the field, the style rank, bar and Devil Trigger images stay loaded, and they load in the background while you're not fighting, so fights don't stutter while images load. This uses up to about 1.2 GB of video memory outside the Grand Hub (the hub is unaffected). If you have an 8 GB graphics card and your fps drops in the field or in quests, untick it: images then load and unload as needed, which uses less video memory but can cause small stutters in fights.")
        if node("Style rank##dhw_rank") then draw_rank(S); pop() end
        if node("Health and stamina bars##dhw_bars") then M.draw_bars(S, ui); pop() end
        if node("Monster bar##dhw_boss") then M.draw_boss(S, ui); pop() end
        if node("Devil Trigger gauge##dhw_dtgauge") then draw_dt_gauge(S); pop() end
        pop()
    end
    if head("Sound##dhw_sound") then
        if node("Announcer##dhw_ann") then
            row_enum(S, "announcer", "Announcer", ANN_LABELS,
                "The voice that calls your rank-ups (and, with Dante, Nico and Morrison, the rank drops).")
            local c, v = imgui.slider_int("Volume", S.v.volume, 0, 100)
            if c then S.v.volume = v; M.touch(S) end
            tip("Loudness of the announcer, 0 to 100.")
            row_check(S, "drop_lines", "Drop lines", "The taunts when a high rank (S or above) is lost to a hit.")
            if ui and ui.test_drop and node("Test##dhw_anntest") then
                imgui.text("Play a rank-drop line (as if hit at):")
                for r = 5, 7 do
                    if r > 5 then imgui.same_line() end
                    if imgui.button(RANK_NAMES[r] .. "##dhw_drop" .. r) then ui.test_drop(r) end
                end
                tip("Plays the chosen announcer's line for losing that rank to a hit. Nothing in the game changes.")
                pop()
            end
            pop()
        end
        if node("Music##dhw_music") then M.draw_music(S, ui and ui.music); pop() end
        pop()
    end
    if head("Turbo##dhw_turbo") then
        row_check(S, "turbo", "Turbo", "Speeds up your own attack animations. Only you, never other hunters or monsters.")
        row_float(S, "turbo_factor", "Speed", 1.0, 1.3, "x%.2f", "How much faster your attacks play. 1.20 looks right in testing.")
        row_check(S, "turbo_mp_off", "Off in multiplayer", "Your Turbo switches off while other people are in your session (AI support hunters don't count).")
        pop()
    end
    if head("Tools and diagnostics##dhw_tools") then
        if ui and ui.reload_tuning and imgui.button("Reload tuning") then ui.reload_tuning() end
        tip("Re-reads data\\DevilHunterWilds\\tune.json (rank numbers) without restarting.")
        imgui.same_line()
        if ui and ui.reset and imgui.button("Reset rank and meters") then ui.reset() end
        tip("Sets the style state back to zero.")
        row_check(S, "diag_fg_watch", "Log frame generation (diagnostic)",
            "Writes [DHW-FG] lines to the REFramework log when frame generation's state changes, around loads and fast travel, and when frames stall. It's there to find the cause of the rare endless loading screens; it costs next to nothing. The change applies at the next Reset scripts.")
        local L = ui and ui.live
        if L then
            imgui.text(string.format("Fair multi-hits: %d credited, last %.2f frames", L.mh_credits or 0, L.mh_last or 0))
            imgui.text(string.format("Skill bonuses: %d perfect evades, %d perfect guards, %d counters, %d offsets, %d clashes, %d guard points",
                L.bonus_evade or 0, L.bonus_guard or 0, L.bonus_counter or 0, L.bonus_offset or 0,
                L.bonus_clash or 0, L.bonus_guardpoint or 0))
            if node("Live values##dhw_live") then
                imgui.text(string.format("Rank %s  fill %.2f  caution %s", RANK_NAMES[L.rank] or "?", L.fill or 0, L.caution and string.format("%.2f", L.caution) or "-"))
                imgui.text(string.format("Skill %.1f  MP %.1f  Concentration %.1f", L.skill or 0, L.mp or 0, L.conc or 0))
                if L.dt then imgui.text(L.dt) end
                imgui.text(string.format("Last move: %s (%s, summed MV %.1f)", tostring(L.key), L.heavy and "heavy" or "light", L.mv or 0))
                imgui.text(string.format("Weapon %s  action %s  reaction %s  alive %s", tostring(L.weapon), tostring(L.action), tostring(L.reaction), tostring(L.alive)))
                imgui.text(string.format("Last penalty: %s", tostring(L.penalty)))
                imgui.text(string.format("Hits scored %d, taken %d.  Turbo writes %d.  Other people: %d.  Sound: %s", L.scored or 0, L.taken or 0, L.turbo_writes or 0, L.others or 0, tostring(L.sound)))
                pop()
            end
        end
        pop()
    end
    local L = ui and ui.live
    if L and L.error and L.error ~= "" then imgui.text("Problem: " .. L.error) end
end

-- the window key's rows (both places). ui.menu = { key_text, capture, clear, capture_text } (optional)
local function draw_window_key(S, ui)
    local m = ui and ui.menu
    if not m then return end
    imgui.text("Window key: " .. tostring(m.key_text()))
    imgui.same_line()
    if imgui.button("Set##dhw_winkey") then m.capture() end
    tip("Click, then press the key you want within 4 seconds. Better FPS and Clarity uses F1, F10, F11 and Home.")
    imgui.same_line()
    if imgui.button("Clear##dhw_winkeyclear") then m.clear() end
    tip("No key: open the window from REFramework's menu only.")
    local w = m.capture_text and m.capture_text()
    if w then imgui.text(w) end
end

-- Our own window (2026-12-15, the user: "is it possible to have our own menu? ... like Better FPS with F1"). Drawn from
-- re.on_frame while S.win_open (runtime only: closed at every start); the glue toggles it with the window key.
function M.draw_window(S, ui)
    if not S.win_open then return end
    text_sizes(S)
    local k = screen_h() / 1080
    local size = (Vector2f and Vector2f.new) and Vector2f.new(620 * k, 760 * k) or { 620 * k, 760 * k }
    pcall(imgui.set_next_window_size, size, 4)            -- 4 = FirstUseEver: the user's own size is kept after that
    local nc, nv = theme_push()
    -- the title bar is drawn with the font current at begin_window: Cinzel there, the plain font again inside
    local tf, tz = font_push(FONT_CINZEL, SZ_TITLE)
    local open = imgui.begin_window("DEVIL HUNTER - WILDS###dhw_win", true, 0)
    font_pop(tf, tz)
    local ok, err = true, nil
    if open ~= false then
        in_window = true
        local _, bz = font_push(nil, SZ_BODY)
        ok, err = pcall(M.draw_body, S, ui)
        font_pop(false, bz)
        if ok then
            local _, bz2 = font_push(nil, SZ_BODY)
            ok, err = pcall(function()
                if head("Window##dhw_winnode") then
                    draw_window_key(S, ui)
                    row_float(S, "win_text_scale", "Text size", 0.75, 1.75, "x%.2f", "Size of this window's text. 1.00 = REFramework's size scaled to your screen height (about 21 px at 1440p).")
                    imgui.tree_pop()
                end
            end)
            font_pop(false, bz2)
        end
        in_window = false
    end
    imgui.end_window()                                    -- always closed, even if drawing failed
    theme_pop(nc, nv)
    if open == false then S.win_open = false end          -- the window's own close button
    if not ok then error(err) end
end

-- REFramework's menu (Insert): a short entry that opens the window, plus every setting in one collapsed node as a fallback
function M.draw_menu(S, ui)
    if not imgui.tree_node("Devil Hunter - Wilds") then return end
    draw_notice(ui)
    local m = ui and ui.menu
    if imgui.button(S.win_open and "Close the Devil Hunter window" or "Open the Devil Hunter window") then S.win_open = not S.win_open end
    if m then
        imgui.same_line()
        imgui.text("(or press " .. tostring(m.key_text()) .. " in game)")
    end
    draw_window_key(S, ui)
    if imgui.tree_node("All settings##dhw_all") then M.draw_body(S, ui); imgui.tree_pop() end
    imgui.tree_pop()
end

return M
