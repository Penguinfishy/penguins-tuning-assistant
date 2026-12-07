# AirPods Max EQ (Windows)

A small tray app that flattens the AirPods Max frequency response, built for hearing the
difference with EQ on and off.

In Windows, the EQ appears as an output device called **"AirPods Max EQ"**. Underneath,
that device is a free virtual audio cable that the app renames. Everything Windows plays
goes into it, then through the EQ, then out to the AirPods. The EQ is the last step
before the headphones.

```
apps ──► "AirPods Max EQ" (VB-Cable playback side) ══► cable recording side ──► [EQ] ──► AirPods Max
```

A Windows app can't create a real output device on its own. That takes a signed kernel
audio driver. VB-Cable is such a driver, and this app sits behind it.

## Setup (one time)

1. Install **VB-Audio Virtual Cable** (free): https://vb-audio.com/Cable/ and reboot.
2. Pair the AirPods Max with the PC.
3. Run `AirPodsMaxEQ.exe` and press **Name the cable "AirPods Max EQ"**.
4. Press **Start audio**. While the app runs, it makes "AirPods Max EQ" the Windows
   output. On Stop or Exit, it puts the AirPods back. You can also pick
   "AirPods Max EQ" from Windows' output list yourself.

The **EQ device** list only shows virtual cables, never microphones. The **To** list
only shows real outputs, and prefers the AirPods' stereo device over the low-quality
"Hands-Free" one.

## Using it

- **EQ ON / EQ OFF (bypass)**: the big button, the tray menu, or **Ctrl+Alt+E** from
  anywhere. Flip back and forth to hear the difference.
- **Bypass is level-matched.** The EQ turns the volume down 6.5 dB to leave room for its
  boosts. Bypass turns the volume down by the EQ's average level change (100 Hz–10 kHz),
  so both settings play at about the same loudness. Otherwise the louder one would sound
  better just because it's louder.
- **Strength**: scales the correction from 0 to 100%.
- Closing the window keeps the app in the tray. To quit, choose Exit from the tray menu.
- Optional: start the audio automatically and run at Windows login.
- **Export Equalizer APO config…** writes the same curve for Equalizer APO, for anyone who
  would rather run the EQ in the system without a virtual cable.

To stop using it, set the AirPods Max back as the default playback device.

## The curve

The curve was fitted to the measurement graph, with the ~85 dB midrange level as the flat
target. After the EQ, the response is within about ±1 dB from 25 Hz to 20 kHz. The narrow
notch around 5.3 kHz is only partly filled on purpose: it moves with fit and seal, and
filling it fully makes the sound harsh.

| Type | Freq | Gain | Q |
|---|---|---|---|
| Peak | 40 Hz | −6.4 dB | 1.22 |
| Peak | 376 Hz | +1.6 dB | 3.40 |
| Peak | 1840 Hz | +5.2 dB | 2.25 |
| Peak | 4120 Hz | +6.0 dB | 2.30 |
| Peak | 4490 Hz | −7.8 dB | 5.00 |
| Peak | 5820 Hz | +6.0 dB | 1.53 |
| Peak | 8120 Hz | −7.4 dB | 4.88 |
| Peak | 11760 Hz | −4.9 dB | 4.99 |
| High shelf | 13940 Hz | −3.8 dB | 1.00 |

Preamp: −6.5 dB. To change the curve, edit `AirPodsMaxProfile` in `Eq.cs`.

## Build

```
dotnet publish Windows/AirPodsMaxEQ -c Release -o dist
```

This produces one self-contained `dist/AirPodsMaxEQ.exe` that does not need .NET
installed. The GitHub Actions workflow builds the same exe on every change.
