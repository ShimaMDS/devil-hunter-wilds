# Devil Hunter - Wilds

A REFramework mod for **Monster Hunter Wilds** that brings Devil May Cry 5's style system to the hunt:

- **Style rank** (D to SSS) on every weapon, scored by DMC5's rules: varied attacks climb, repeats count less, getting
  hit drops you two ranks.
- **DMC5's HUD**: the rank letters, fill and drop effects, rank-up bursts.
- **Announcers**: Default, Dante, Nico or Morrison.
- **Turbo**: the hunter's actions at up to x1.3 speed (default x1.2).
- **Dynamic battle music** from your own copy of DMC5: Devil Trigger, Subhuman, Crimson Cloud and Silver Bullet follow
  your style rank as in DMC5; Bury the Light and the DMC5 music DLC tracks play straight. Wilds' battle music is muted
  while it plays. The music is never included: the separate
  [DHW Music Extractor](https://github.com/ShimaMDS/dhw-music-extractor) extracts it from your DMC5 install.

## Download
The release (with the HUD art, announcer voices and the audio plugin) is on Nexus Mods. This repository holds the
source code only: the DMC5-derived images and sounds are not in it.

## Requirements
- REFramework (nightly).
- `DevilHunterWildsAudio.dll` (in the release; built from `native\`). Replace it only with the game closed.

## Building
- Lua: no build step. Tests: `lua54 tests\<name>_test.lua` (Lua 5.4).
- Audio plugin: `powershell -File native\build.ps1` (Visual Studio / Build Tools, x64). Runs a null-device test.

## Credits and licence
See `CREDITS.md`. Code: MIT (`LICENSE`). Devil May Cry 5 and Monster Hunter Wilds are Capcom's.
