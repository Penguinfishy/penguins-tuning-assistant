<p align="center"><img src="Resources/AppIcon.iconset/icon_256x256.png" width="160" alt="Penguins Tuning Assistant icon"></p>

# Penguins Tuning Assistant

An open-source Mac app that tunes a home studio speaker system toward a flat response at the mixing seat.
It measures each speaker with sweeps, sets level, delay, polarity, phase and crossover, fits parametric EQ,
scores every attempt so you can always go back, and hands the final settings to your DSP as a table you can
type in (with an optional network push to a Biamp Nexia that **always asks first**).

Built for stereo, 2.1 and Dolby Atmos layouts (2.0 up to 9.1.6, plus any extra speakers such as a second rear sub).
Works with any audio interface Core Audio can see. License: **GPLv3**.

> Status: first build (v0.1). Everything runs, and a **demo room** lets you try every screen with no gear.
> Items marked *UNVERIFIED* in the app (Nexia command syntax, bandwidth units, SM58 curve, Atmos decoding)
> still need checking against real hardware. See [Still open](#still-open).

## Install

### Option A: build it on your own Mac (recommended)
1. Download this repository (Code → Download ZIP) and unzip it.
2. Double-click **`Create to Install.command`**. Terminal opens and asks you to confirm.
   If Apple's free Command Line Tools are missing, macOS offers to install them first. Then run it again.
3. When it finishes it shows `build/PenguinsTuningAssistant.pkg`. Open it to install the app into Applications.

An app built on your own Mac isn't quarantined, so it opens without the "unidentified developer" block.
After the app opens successfully once, it offers to move the build source folder to the Trash
(the code stays here on GitHub). It only touches that exact folder, never your sessions or settings.

> First double-click on the `.command` file itself: if macOS says it can't verify it, right-click it → Open,
> or allow it in System Settings → Privacy & Security.

### Option B: prebuilt app (backup)
Download the zip from Releases and unzip it. Because it was downloaded, macOS blocks the first open once:
go to **System Settings → Privacy & Security → Open Anyway**, then enter your password.
After that one approval it opens normally every time. (Apple Silicon / arm64 only.)

### Build from the command line
```bash
Scripts/build-app.sh          # build/Penguins Tuning Assistant.app
Scripts/build-app.sh --pkg    # + installer package
Scripts/build-app.sh --zip    # + zip for a GitHub Release
swift run CoreChecks          # 25 checks of the analysis core
```
Needs only Xcode or the Command Line Tools. No other dependencies.

## What you need
- An audio interface (any). Use **one device for both inputs and outputs** (or an aggregate device) so timing is accurate.
- A measurement mic such as a Behringer ECM8000 (absolutely preferred). An SM58 works with a built-in approximate correction curve.
- A sound level meter. A phone SPL app is the minimum; a real SPL meter is better.
- Ear protection. Sweeps are loud.

## How a tune goes
1. **Devices & Routing**: pick the interface, assign each speaker's output (test-tone button next to each one), save the rig.
2. **Speakers & Layout**: pick a standard layout, add extra speakers (e.g. a rear sub that only extends the rears).
3. **Farthest Speaker**: mark the farthest speaker. It becomes the timing basis.
4. **Mic Setup**: tap each mic 3 times to assign it, set preamps until the meters go green, calibrate SPL.
5. **SPL Walk-through**: once, with you in the room. Type your meter reading and press Enter; the app steps up, learns each speaker and never goes above 85 dB.
6. **Basis Room Test**: the baseline every later test builds on.
7. **Run**: a short attended check run, then **Start full run**, a 15-second countdown, and you leave the room.
8. **Results**: before/after graphs, per-speaker scores, a plain summary. The app recommends the best tuning; you confirm.
9. **Send to DSP**: settings table (CSV/text/JSON/PDF), or push to a Nexia after approving that exact push.

## Safety rules built in
- Nothing is sent to your DSP or any gear without your approval for that action, every time.
- 70 dB C-weighted slow is the starting level; **85 dB SPL is a hard ceiling**.
- Every output goes through a hard limiter at a ceiling you set (never above −6 dBFS).
- Safety stops: limiter reached, input clipping, a silent mic, runaway level, interface unplugged.
- Every step is written to disk as it happens; after a crash or sleep you choose to resume, restart or discard.

## File formats
| File | What |
|---|---|
| `Examples/example-speaker-positions.csv` / `.json` | Speaker positions (inches: `speaker, x_in, y_in, z_in, yaw_deg, pitch_deg`). Penguins Room Mapper (`penguins-room-v1`) files import too. |
| `Examples/example-dsp-layout.json` | Vendor-neutral DSP layout (`room-tuner-dsp-layout`, v0.2-proposal). Unknown fields are kept on import and export. |
| Session folder | `session.json`, `tunings/tuning-NNN.json` (never overwritten), `measurements/*.json` + REW-style `.txt`, `logs/run-log.jsonl`, `reports/*.pdf` |

## Code layout
```
Sources/TuningCore      portable analysis: FFT, filters, sweeps, weighting, PEQ fitter, alignment, scoring, sessions, formats
Sources/AudioIO         thin Core Audio layer: devices, meters, limiter, play/record, keep-awake
Sources/PenguinsTuningAssistant   SwiftUI app (theme layer in App/Theme.swift)
Sources/CoreChecks      `swift run CoreChecks`
Scripts/build-app.sh    builds the .app / .pkg / .zip
Resources/AppIcon.iconset   app icon artwork (all sizes, 16–1024 px)
```
The analysis core uses only Foundation, so a Windows version can follow.

## Still open
- Nexia text-protocol syntax and the delay attribute code; whether `PEQBWBND` is in octaves (the app assumes octaves). Use **Compare** on the Send to DSP page to check.
- How the Nexia exposes polarity and phase (all-pass) controls.
- The SM58 correction curve is a rough approximation, not measured.
- Atmos (E-AC-3 JOC / TrueHD) decoding on macOS; multichannel PCM is the supported path. MKV needs ffmpeg.
- Whether the 60–85 dB level sweeps should run unattended.

## License
GPLv3. See [LICENSE](LICENSE). Not affiliated with Biamp, Focusrite, Behringer, Shure or Apple.
