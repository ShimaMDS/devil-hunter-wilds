# Devil Hunter - Wilds: credits

Every shipped asset with its source, and the projects and tools the mod uses.

## Projects and tools

| What | Use | Licence / note |
| --- | --- | --- |
| REFramework (praydog) | Lua scripting host | MIT |
| REFramework d2d plugin (`reframework-d2d.dll`) | HUD drawing; a requirement (cursey, github.com/cursey/reframework-d2d, v1.4.1) | MIT |
| Blender 5.3 (Blender Foundation) | Rendered the HUD rank letters (`art\dmc5-hud\`) and the bar glass shard (`art\dmc5-bars\`) from DMC5's meshes, Cycles on the CPU; not shipped | GPL |
| REasy (RE Engine asset tool) | Dumped DMC5's `.mdf2` material parameters (`art\dmc5-hud\tools\mdf_dump.py`); not shipped (seifhassine, github.com/seifhassine/REasy) | MIT |
| NSACloud's RE Mesh Editor | Reference for the DMC5 mesh format: its published field list was read as a spec to write our own reader (`re_mesh_dmc5.py`); no code copied; not shipped | GPL-3.0 (no code taken) |
| `re_pak.py` / `re_tex.py` (the author's own tools, from the Devil Hunter mod for MHGU) | Read DMC5's paks and decode its `.tex` files for the HUD and bar art and the announcer search; not shipped | the author's own |
| whisper.cpp (large-v3-turbo, CUDA) | Transcribed DMC5 voice candidates to pick the announcer lines (`art\sound\dmc5-rankup\`); not shipped | MIT |
| ReframeworkAudio (Nexus MH Wilds mod 5130) | Old audio backend, used only if our plugin is missing | not a requirement any more, not shipped |
| Lua 5.4.3 (lua.org, PUC-Rio) | Compiled into `DevilHunterWildsAudio.dll` (same version as REFramework's own Lua) | MIT |
| miniaudio 0.11.25 (David Reid) | Compiled into `DevilHunterWildsAudio.dll`: playback and WAV / FLAC / MP3 decoding | public domain / MIT-0 |
| stb_vorbis v1.22 (Sean Barrett; the copy shipped in miniaudio's repo, `extras/stb_vorbis.c` at tag 0.11.25: https://raw.githubusercontent.com/mackron/miniaudio/0.11.25/extras/stb_vorbis.c, sha256 4c7cb2ff...5636) | Compiled into `DevilHunterWildsAudio.dll`: Ogg Vorbis decoding (B4 music offered as .ogg) | public domain / MIT (dual) |
| REFramework plugin API header `API.h` (praydog) | Plugin entry points and callbacks of `DevilHunterWildsAudio.dll` | MIT |
| The MH World "Vergil" mod | The style and meter rules (`docs\from-mhgu\world-rules.md`) | rules only, our own code |
| wwiser (bnnm, github.com/bnnm/wwiser, v20260808) | B4 music extractor (prototype; now its own repo `dhw-music-extractor`) dumps DMC5's Wwise banks with it | no licence file in the repo: **not redistributable**; the public extractor gets its own bank reader (its `docs\spec-public.md`) |
| wwiser-utils DMC5 name list (bnnm) | Research only: names of DMC5's Wwise events / states (`native\third_party\wwnames-dmc5-dl\`) | not shipped; the tool hashes names itself |
| vgmstream-cli (r2168) | B4 music extractor: WEM (Wwise Vorbis) -> WAV. **Also produced the shipped announcer sounds** (WEM -> WAV) | ISC-style licence; not shipped yet |
| ffmpeg | B4 music extractor: WAV -> FLAC; preview renderer. **Also encoded the shipped announcer sounds** (FLAC; the release build cuts 5.1 lines to their front pair losslessly, `tools\compress_sounds.py`; ffmpeg 7.1.1) | not shipped (player-side tool or WAV fallback) |
| DMC5's battle music (Capcom) | B4: extracted on the player's machine from their own DMC5 | **never shipped** |

## Assets

Everything below is made from Capcom's games: Devil May Cry 5 (read from the author's own copy) and, for the ailment
icons, Monster Hunter Wilds itself. It ships only in the release zip (Nexus), never in the source repository. All
rights to the original art and voices belong to Capcom. How each piece was made: `art\dmc5-hud\SOURCES.md`,
`art\dmc5-bars\SOURCES.md`, `art\sound\dmc5-rankup\SOURCES.md` in the dev repository.

| Asset | Source | Shipped as |
| --- | --- | --- |
| Style rank letters D to SSS (fill levels, caution frames, shard dissolve, yaw strips, animated fill) | DMC5's 3D rank meshes `ui/mesh/ui1014/srt3_*.mesh` with their `.mdf2` materials and textures (`gaugenoise_iam`, `sr_gradation_bm`, ui1004 / ui1005 textures), rendered with Blender Cycles; layout and timings from `ui1014.gui` | `images\DevilHunterWilds\dmc5\letters\`, `flipbooks\`, `fill_anim\` (826 PNG) |
| Rank words and word streak | Words cut from DMC5's `ui1014_iam` atlas by its `ui1014.uvs` rectangles; the streak drawn to match DMC5 footage | `images\DevilHunterWilds\dmc5\words\` (10 PNG) |
| Rank-up bursts (A smoke, S / SS / SSS fireball) | Composited from DMC5's effect textures referenced by `efd_03_Hud_002_*.efx` (`tex_capcom_dust_multiple_0013`, `light_glow_0002`, `light_glint_0007`, `smoke_00_0034`, `spark_00_0011`, `light_dirt_0000`) | `images\DevilHunterWilds\dmc5\effects\rankup_*` (82 PNG) |
| Halo, beat pulse, landing flash | Drawn by our scripts (numpy) to match DMC5 footage; no DMC5 texture | `images\DevilHunterWilds\dmc5\effects\halo_*`, `burst_fire_*` (41 PNG) |
| Health cells and glass shard | DMC5's health gauge (`ui/mesh/ui1011/hud_hp_gauge.mdf2`, `hp_gauge_{atos,nrmr,albm}`, `hp_gauge_00_alb`) and Vergil's glass (`ui/mesh/ui1027/glassvergil.mesh`, `hud_hp_glass_vergil.mdf2`, `hud_vergil_glass_nrmr` / `_tls`, rendered by our numpy rebuild of DMC5's `Glass_Default_v2` pixel shader in the pose read from the running game); layout from `ui1027` / `ui1011` / `ui1015` / `ui1016.gui` | `images\DevilHunterWilds\bars\cell\` (165 PNG) |
| Stamina bar and monster bar | DMC5's boss bar (`ui/gui/ui1000/gui/ui1007.gui`, `ui/mesh/ui1007/hud_bosshp.mdf2`, `bossgauge_{atos,nrmr}`), recoloured for stamina | `images\DevilHunterWilds\bars\stamina\`, `bars\boss\` (636 PNG) |
| Devil Trigger gauge (cell frame, fill steps and loop, gauge outline and glint, ready animation, lightning, activation sparks) | DMC5's DT gauge: the fill, the lightning and the outline rendered by running DMC5's own pixel shaders (`DT_Gauge_in_GUI`, `DTEffect`, `DT_Possible`) on its textures (`DTNoise_IAM`, `DT_Gauge_ALP`, `DT_ATOS`, `noise_sss`) and `.mdf2` parameters; the frame from `DT_GaugeOut`; the sparks from `tex_capcom_spark_00_0011`; the 3-bar ready flash and smoke from DMC5's HUD effect `efd_03_Hud_008_00.efx` and its sprite textures; layout and timings from `ui1027` / `ui1011.gui`, measured against recordings and lossless live captures of DMC5 | `images\DevilHunterWilds\bars\dt\` (1,438 PNG) |
| Ailment icons (poison, sleep, paralysis, blast, stun, exhaust, tranquilizer) | Monster Hunter Wilds' own HUD atlases (`tex000201_0`, `tex000201_2`), cropped | `images\DevilHunterWilds\bars\ailment\` (7 PNG) |
| Announcer lines: Default, Dante, Nico, Morrison (rank-ups and drop lines) | DMC5's English voice banks `ingame_cmn_v`, `ingame_cmn_v_boost`, `ingame_cmn_v_DLC` (decoded with vgmstream) | `data\DevilHunterWilds\sound\<announcer>\` (65 FLAC; in the release, the 5.1 lines hold only the front pair the mod plays, bit-identical) |
| Devil Trigger on / off sounds: Vergil (his DT is Doppelganger), Dante, Nero | DMC5's events `play_pl0800_doppel_start_bst` / `_doppel_end_bst` (bank `pl0800_sfx_bst`), `play_pl0100_majin_change` / `_end_change` (`pl0100_sfx`), `play_pl0000_...` (`pl0000_sfx`); Dante's and Nero's "on" layer containers mixed to stereo as Wwise layers them (decoded with vgmstream) | `data\DevilHunterWilds\sound\dt\<set>\` (6 FLAC + `dt.json`) |
| Devil Trigger look (flames when it starts, an aura while it lasts, a burst when it ends; 13 colours) | Monster Hunter Wilds' own effects `pl_skill_019`, `npc_aura_000` (its NPC rim glow switched to the player's) and `hit_elem_expl`, re-coloured and reshaped by our `tools\build_dt_layers.py` | `natives\STM\Art\VFX\EffectEditor\DHW\` (39 `.efx`) |
| Capture mark (glass shard, light / dark) | Drawn by our script `tools\art\gen_capture_mark.py`; no game texture | `images\DevilHunterWilds\bars\boss\capture_mark_*.png` |
| Battle music | DMC5's music banks | **never shipped**: the DHW Music Extractor extracts it on the player's PC from their own DMC5 |
| Settings window headings: Cinzel Bold | Cinzel by Natanael Gama (github.com/NDISCOVER/Cinzel), SIL Open Font Licence 1.1; unmodified, renamed only so it can't clash with another mod's copy | `fonts\DevilHunterWilds_Cinzel-Bold.ttf` + its licence `DevilHunterWilds_Cinzel-Bold_OFL.txt` |
| Monster name font (Cinzel, optional) | Google Fonts, SIL Open Font Licence | **not shipped for the monster name** (drawn by d2d, which uses Windows' installed fonts): the player installs it if wanted |
