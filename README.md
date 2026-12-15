# Devil Hunter - Wilds

A REFramework mod that brings Devil May Cry 5's style system to Monster Hunter Wilds. You get graded on how you
fight, DMC5's HUD shows it, and if you own DMC5, its battle music follows along.

## What it does

### Style rank
Every weapon is ranked from D to SSS using DMC5's own rules. Mixing up your attacks pushes the rank up, spamming the
same move earns less and less, and taking a hit knocks you down two ranks. Weapons that don't have many moves to
choose from (Bow, both Bowguns, Lance) are punished less for repeating themselves, and each weapon has been tuned so
they all climb at roughly the same pace.

Pulling off something difficult gives you a bonus, like in DMC5. That covers perfect evades, perfect guards, Long
Sword counters (Foresight Slash, Iai Spirit Slash), offsets and won Power Clashes. You only get it when the move
actually connects or blocks something.

### HUD
DMC5's rank letters, gauge, drop effects and rank-up bursts, drawn over the game.

### Health and stamina
Wilds' health and stamina bars are swapped for DMC5's. Your health is shown as cells, with the red recoverable part,
and a second row appears once you go over 100 HP. Wilds' own warnings (heat, cold, danger, lost max health) are
redrawn in DMC5's style. Buff icons and sharpness stay where they normally are, and you can turn the whole thing off
in the menu to get Wilds' bars back.

Your Palico, support hunters and other players in your party get a smaller one-row version under their name.

### Monster bar
Large monsters get a DMC5 boss bar with their name and stamina (or how long they stay tired) above it. Next to the
name is a row of Wilds' ailment icons showing buildup for poison, sleep, paralysis, blast, stun, exhaust and
tranquilizers. Once the monster can be captured, a glass shard on the bar marks the threshold (light or dark).

### Devil Trigger
Your MP meter becomes DMC5's 10-bar Devil Trigger gauge, filled by your hits and a whole bar per skill move (perfect
evade, Perfect Guard, counter, offset, Power Clash). With 3 bars, trigger it (RB + X by default, or your own combo or
key): slightly faster actions, a trickle of health, no small flinches and no roars, with flames, an aura and DMC5's
sounds. Each weapon also gets its own effect that rewards playing it well: its gauge or timer lifted, or its skill
moves (perfect dodges, Perfect Guards, counters, offsets) paying it out, never an infinite resource. Weapons that can
guard can Perfect Guard attacks they normally can't guard. Every effect has its own switch.

### Announcer
Pick between the default announcer, Dante, Nico or Morrison.

### Turbo
Speeds up your hunter's actions, x1.2 by default and up to x1.3, the way Turbo mode does in DMC.

### Fair multi-hits
Some attacks keep hitting for as long as they're touching the monster, like the Charge Blade saw, pierce shots and
Bow arrows. In Wilds, how many hits they land depends on your frame rate. With this on, they land the same number of
hits as they would at 240 fps, whatever your frame rate is.

### Battle music
If you own DMC5, you can use its battle music. Devil Trigger, Subhuman, Crimson Cloud and Bury the Light build up
with your style rank like they do in DMC5. Silver Bullet follows the monster instead, picking up when it gets angry
and again when it's low on health, or you can make it follow your rank too. The DMC5 music DLC tracks (themes from
DMC1 to DMC4) play from start to end. Wilds' own battle music is muted while one of these is playing.

None of the music comes with the mod. You extract it from your own DMC5 install with the
[DHW Music Extractor](https://github.com/ShimaMDS/dhw-music-extractor).

## Download
Get the release from Nexus Mods. It has the HUD art, the announcer voices and the audio plugin. This repository is
the source code only, so it has none of the images or sounds taken from DMC5.

## Requirements
- [REFramework](https://github.com/praydog/REFramework-nightly/releases) nightly for Monster Hunter Wilds. Tested on
  nightly 01466 (898a2848).
- The [REFramework d2d plugin](https://github.com/cursey/reframework-d2d/releases) v1.4.1, which draws the HUD.
  Without it the mod still keeps score and plays its sounds, but you won't see anything and Wilds keeps its own bars.
- `DevilHunterWildsAudio.dll`. It comes with the release, and the source is in `native\`. Only replace it while the
  game is closed.

## A note on the d2d redraw limit
By default the d2d plugin only redraws 60 times a second, so above 60 fps the HUD would update every other frame.
The mod lifts that limit for you as long as it's still at the default, and you can turn that off under HUD > Redraw
the HUD every frame. The limit is shared, so any other d2d mods you have will redraw every frame too. If you've set
the d2d plugin's Max Update Rate yourself to anything other than 60, the mod leaves your value alone.

## Optional: the monster name font
The monster's name above the boss bar is designed for the Cinzel font. It's free on
[Google Fonts](https://fonts.google.com/specimen/Cinzel); download it, right-click the font files and choose Install,
and the mod picks it up straight away. Without it the name falls back to Windows' standard font. There are a few other
fonts to choose from in the boss bar settings under Name font.

## Building
The Lua side has no build step. To run the tests, use `lua54 tests\<name>_test.lua` (Lua 5.4).

To build the audio plugin, run `powershell -File native\build.ps1`. You need Visual Studio or the Build Tools (x64).
It runs a quick test on a silent audio device when it's done.

## Credits and licence
See `CREDITS.md`. The code is under the MIT licence (`LICENSE`). Devil May Cry 5 and Monster Hunter Wilds belong to
Capcom.
