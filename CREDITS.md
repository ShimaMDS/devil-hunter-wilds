# Devil Hunter - Wilds: credits

Every shipped asset with its source, and the projects and tools the mod uses. Nothing ships yet.

## Projects and tools

| What | Use | Licence / note |
| --- | --- | --- |
| REFramework (praydog) | Lua scripting host | MIT |
| REFramework d2d plugin | HUD drawing | |
| ReframeworkAudio (Nexus MH Wilds mod 5130) | Old audio backend, used only if our plugin is missing | not a requirement any more, not shipped |
| Lua 5.4.3 (lua.org, PUC-Rio) | Compiled into `DevilHunterWildsAudio.dll` (same version as REFramework's own Lua) | MIT |
| miniaudio 0.11.25 (David Reid) | Compiled into `DevilHunterWildsAudio.dll`: playback and WAV / FLAC / MP3 decoding | public domain / MIT-0 |
| stb_vorbis v1.22 (Sean Barrett; the copy shipped in miniaudio's repo, `extras/stb_vorbis.c` at tag 0.11.25: https://raw.githubusercontent.com/mackron/miniaudio/0.11.25/extras/stb_vorbis.c, sha256 4c7cb2ff...5636) | Compiled into `DevilHunterWildsAudio.dll`: Ogg Vorbis decoding (B4 music offered as .ogg) | public domain / MIT (dual) |
| REFramework plugin API header `API.h` (praydog) | Plugin entry points and callbacks of `DevilHunterWildsAudio.dll` | MIT |
| The MH World "Vergil" mod | The style and meter rules (`docs\from-mhgu\world-rules.md`) | rules only, our own code |
| wwiser (bnnm, github.com/bnnm/wwiser, v20260808) | B4 music extractor (prototype; now its own repo `dhw-music-extractor`) dumps DMC5's Wwise banks with it | no licence file in the repo: **not redistributable**; the public extractor gets its own bank reader (its `docs\spec-public.md`) |
| wwiser-utils DMC5 name list (bnnm) | Research only: names of DMC5's Wwise events / states (`native\third_party\wwnames-dmc5-dl\`) | not shipped; the tool hashes names itself |
| vgmstream-cli (r2168) | B4 music extractor: WEM (Wwise Vorbis) -> WAV | ISC-style licence; not shipped yet |
| ffmpeg | B4 music extractor: WAV -> FLAC; preview renderer | not shipped (player-side tool or WAV fallback) |
| DMC5's battle music (Capcom) | B4: extracted on the player's machine from their own DMC5 | **never shipped** |

## Assets

| Asset | Source | Shipped as |
| --- | --- | --- |
| (none yet) | | |
