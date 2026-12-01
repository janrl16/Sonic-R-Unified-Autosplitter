# Sonic R Unified Multi-Platform Autosplitter

> [!IMPORTANT]
> This project is currently an unofficial public beta. It is not the Sonic R autosplitter distributed through LiveSplit's integrated autosplitter system.
>
> Disable LiveSplit's integrated Sonic R autosplitter before loading this script. Running both simultaneously may cause duplicate starts, splits, resets, or conflicting Game Time updates.

A unified LiveSplit autosplitter for the 2004 PC release of **Sonic R** and the GameCube and PlayStation 2 versions included in **Sonic Gems Collection**.

## Features

- Automatic timer start (including optional start on Retry via pause menu)
- Automatic split at race completion
- Automatic reset when leaving an active single-player race
- No Reset when doing cutscene skip
- In-game time (IGT) based on Sonic R's lap timers
- Replay and demo protection
- Shared timing and split logic across supported platforms
- Automatic emulator RAM detection (`EEmem` / legacy fallback for PCSX2, `MEM1` Game ID scan for Dolphin)
- Automatic region detection
- Support for consecutive races in the same LiveSplit run

## Supported platforms and regions

### PC

- Sonic R 2004 PC release
- Sonic R 2004 with Mod Manager

### GameCube via Dolphin

- PAL (Europe)
- NTSC-U (USA)
- NTSC-J (Japan)

### PlayStation 2 via PCSX2

- PAL (Europe)
- NTSC-J (Japan)
- NTSC-K (Korea) — detected, but currently untested

## Installation

1. Download `SonicR.asl` from the latest GitHub release.
2. Open LiveSplit.
3. Open **Edit Splits** and disable the integrated Sonic R autosplitter.
4. Open **Edit Layout**.
5. Add **Control → Scriptable Auto Splitter**.
6. Open the component settings and select `SonicR.asl`.
7. Set **Compare Against** to **Game Time**.
8. Ensure that the layout contains only one Scriptable Auto Splitter instance for Sonic R.
9. Keep manual split and reset hotkeys configured while testing beta releases.

## Tested environments

The following environments have been tested successfully. A listed version is a test reference, not a statement that other emulator versions are unsupported.

### PC

- Sonic R 2004 PC release
- Sonic R 2004 PC release with Mod Manager

### Dolphin

- Dolphin 2603-183 (PAL, NTSC-U, NTSC-J)

### PCSX2 legacy

- PCSX2 1.6.0 (PAL, NTSC-J)

### PCSX2 Qt / Nightly

- PCSX2 v2.7.416 nightly (PAL, NTSC-J)

## Timing behavior

### Design and start

Platform-specific code only detects memory and creates identically named memory watchers; start, split, reset, replay protection, and IGT accumulation run through one shared path. The timer starts when the script detects the supported transition into a race (and optionally on Retry if enabled in settings).

### In-game time

`gameTime` publishes the prepared internal Game Time calculated from Sonic R's lap timers. Replay and demo playback do not contribute to IGT.

### Split

The script requests one split when the third lap is completed. A split latch and one-shot request handling prevent duplicate splits during post-race transitions.

### Reset

The script requests a reset when leaving an active race session via the pause menu during normal race flow, excluding completed two-player races.
An active race session is defined from initializing/loading the stage until finishing the 3rd lap or race is finished.

### Replays and demos

Replay and demo states (`inDemo`) are excluded from:

- timer start
- IGT accumulation
- race-completion splits

Lap timing is rebased during playback so replay time cannot be added after returning to normal gameplay.

## Known limitations

- Pausing and selecting **Retire** after crossing the finish line (during the post-race fade-out) will not trigger an automatic reset because the active race session has already ended. Use a manual reset hotkey in that window.
- NTSC-K detection is implemented but has not yet been tested.
- Emulator compatibility has only been verified with the versions listed under [**Tested environments**](#tested-environments).
- Running the integrated Sonic R autosplitter and this unified script simultaneously can cause duplicate timer actions.
- This beta should be tested with manual split and reset hotkeys available.

## Reporting an issue

Please include:

- autosplitter release version
- platform
- game region
- game serial or Game ID, if available
- emulator name and exact version
- LiveSplit version
- category or race mode
- whether the issue occurs after a clean / full boot
- whether a savestate was used
- expected behavior
- observed behavior
- whether the issue is reproducible

For timing problems, also state whether the issue affects:

- timer start
- Game Time
- split
- reset
- replay/demo protection

## Credits & Acknowledgements

- **Original** [Sonic R PC Autosplitter](https://github.com/IDGeek121/autosplitters/tree/master/Sonic%20R)**:** Originally started by [Daily](https://github.com/weekly-0) and later edited and published by [IDGeek121](https://github.com/IDGeek121).
- **Additional development:** Multi-platform support, emulator RAM detection, region handling, unified timing logic, and further improvements by janrl16.

Special thanks to [Daily](https://github.com/weekly-0) and [IDGeek121](https://github.com/IDGeek121) for their contributions to the original Sonic R Autosplitter.

## Project and License Status

This unified autosplitter contains portions derived from the original [Sonic R PC Autosplitter](https://github.com/IDGeek121/autosplitters/tree/master/Sonic%20R).

The original repository did not include an explicit software license. This project therefore does not claim ownership of the pre-existing portions or grant additional rights to them.

Licensing terms for original additions by janrl16, including restrictions on commercial use, are documented separately in [NOTICE.md](NOTICE.md) and [LICENSE](LICENSE).
