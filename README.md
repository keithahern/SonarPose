# SonarPose: Head Tracking for XR Glasses Using Only Sound and an iPhone

**Keith Ahern**

*December 2026 · Version 0.3.1 · [MIT licence](LICENSE)*

## Abstract

Display glasses such as the VITURE Pro 2 don't give iPhone apps access to their motion sensor, so apps
can't tell where the wearer is looking. SonarPose measures head turns with no extra hardware. It plays
high-pitched tones (17–19.5 kHz, above what most adults hear) through the glasses' left and right speakers and
tracks their phase with the iPhone's own microphone. In a first test with one person, it stayed **within 5° of
AirPods head tracking 69% of the time during ±30° head turns**, typically about 4° off, and held within about 1°
with the head still. That is enough for a steady virtual screen, but it doesn't replace a real motion sensor. The
method is packaged as an open-source Swift SDK.

![A head turning, with the angle SonarPose hears drawn against AirPods head tracking](docs/demo.gif)

**Figure 1.** *Left:* the head from above, with each speaker's sound reaching the phone. *Right:* the
angle from SonarPose (blue) and from AirPods (orange) over 20 s of a real recording, at normal speed. This
stretch was chosen because its accuracy (68% within 5°) matches the whole recording.

> **Status: experimental.** Accuracy has only been measured with the phone propped up in front of the wearer. In everyday
> use it also works with the phone in other positions, including lying down or beside you (see
> [3.2](#32-phone-position)). Use in a pocket is untested.

**Contents:** [1 Introduction](#1-introduction) · [2 Method](#2-method) · [3 Evaluation](#3-evaluation) ·
[4 Limitations](#4-limitations) · [5 Using the SDK](#5-using-the-sdk) · [Acknowledgements](#acknowledgements) ·
[References](#references)

## 1. Introduction

A virtual screen that stays put while you look around needs the angle of your head. VITURE glasses have a
sensor for this, but iPhone apps can't read it over the cable. AirPods can supply the angle, but not everyone
wears them, and in our test their heading drifted by about 7.5° a minute.

The glasses do have two speakers, one on each side of the head, and the phone has a microphone. When the
head turns, one speaker moves closer to the phone and the other moves away. Measuring that small
difference gives the angle of the turn.

SonarPose does this while the app's normal audio keeps playing, with the tones mixed in. An **AirPods** tracker sits
behind the same programming interface, so an app can switch between the two.

## 2. Method

### 2.1 From sound to angle

Each speaker plays four steady tones, eight in all. A tone's phase at the microphone shifts by one full cycle for
each wavelength (18–20 mm) that the speaker moves. Following the phase therefore measures movement much smaller
than a wavelength. On the glasses, one degree of turn changes the left–right path difference by about 2 mm.

```
mic samples ─▶ Hann-windowed lock-in (8 tones + noise bin, 10 ms window, 5 ms hop)
            ─▶ noise-burst check (cough, clap): hold, then continue
            ─▶ per-tone phase unwrapping, velocity-aided (resists cycle slips)
            ─▶ equal-weight average per side; weak tones fade out and back in
            ─▶ Kalman filters on L−R (yaw) and common mode (pitch):
               SNR-weighted, outlier gating, velocity for prediction
            ─▶ clock-drift removal (pitch), calibration, recentre
            ─▶ One-Euro filter (smooth when still, responsive when moving)
            ─▶ HeadPose (+ prediction to display time)
```

- **Yaw** (turning left/right) comes from the left−right difference. Clock
  drift between phone and glasses cancels out of this.
- **Pitch** (nodding) comes from the common mode, after an estimate of clock
  drift is removed. It is experimental: recenter after start-up.
- **Roll** is not measured by sonar; use AirPods if you need it.

### 2.2 Keeping the angle steady

Echoes, coughs and fading tones all disturb the phase. Table 1 lists what each stage does about it.

**Table 1.** Stages that reduce jitter and jumps.

| Stage | What it does |
|---|---|
| Time-averaged noise floor + validity hysteresis | Stops a single noisy reading from making a tone drop out and re-align. That was the main source of slow wander. |
| Tone fade (200 ms) | A tone leaving or rejoining the average ramps its weight, so the average doesn't jump. On device this removed a jump of about a third of the screen width roughly once a second. |
| Continuous tones | A tone that weakens keeps its phase path (paused below 3 dB SNR, resumed using its side's movement) instead of being re-aligned, which on device left offsets. |
| Noise-burst hold | A cough or clap drowns every tone. Tracking holds until it passes, rolls back the few hops before detection, and continues. This leaves no offset in simulation, but real coughs can still throw the angle off (Table 2). |
| Kalman (constant velocity) | Weights each reading by SNR, rejects outliers (reflections, cycle slips), estimates speed for prediction. |
| Adaptive noise level | Learns the real measurement noise while your head is still, so smoothing and outlier rejection suit each device, pocket and room. In tests it cut wrongly rejected readings 3.6× (76 → 21; 10× with 0.1.0's two tones). |
| One-Euro | Heavy smoothing when your head is still, light smoothing when moving. Removes most of the visible jitter. |
| Stillness lock (optional) | Freezes the output while your head is still and blends back in once you move past a threshold. On in `.steady` and `.relaxed`. |
| Tone handover | Echoes can leave tones whole wavelengths apart, so a change in their weights would move the average. That part of the change is removed. In a replay of a real recording, the largest jump in 20 ms while still fell from 1.8° to 0.06°. |

The smoothing stages are a Kalman filter [1] followed by a One-Euro filter [2].

Presets: `.responsive`, default, `.steady`, `.relaxed` (lying still, winding down), `.off`. All parameters live in `SmoothingConfiguration`.

## 3. Evaluation

### 3.1 Real recordings

One person made the recordings in one session on 28 December 2026, wearing VITURE glasses with an iPhone 16
propped up in front: about a minute still, two minutes of ±30° turns, and a recording with coughs. The angle was zeroed once at
the start. The reference was AirPods head tracking, with its drift of 7.5° a minute removed. That drift was
measured in the still recording and assumed to come entirely from the AirPods, so the "holding still" result can't
show any slow drift in SonarPose itself. Each figure is the middle result of 12 replays with slightly shifted timing.

**Table 2.** Accuracy against AirPods, version 0.3.0.

| Condition | Result |
|---|---|
| **Turning the head** | **Within 5° for 69% of the time** (49–79% across replays), typically about 4° off, worst 12° |
| **Holding still** | Within about 1°, with 0.03° of shake |
| **Lag** | About 16 ms, after predicting 30 ms ahead |
| **Coughs and loud noises** | Up to 59° off; needs recentring |
| **Looking up and down** | Not scored |

Expect different numbers with other people, glasses, rooms and phone positions. To score your own, record in the demo app with
AirPods in, then run `swift run sonarpose-replay <folder>`. The tool doesn't correct for AirPods drift, so keep
recordings short.

### 3.2 Phone position

The phone doesn't have to be in front of you. In the author's own use, tracking still works with the phone in
several positions, including lying down or beside the wearer. This is an observation from use, not a
measurement: the figures in Table 2 are for a propped-up phone only. Position does affect the signal. In two early
prototype runs with the phone flat on a table, the centre drifted by 10–20 mm (roughly 5–10°) in 30 s. The tracker has
changed a lot since then, and those runs haven't been repeated.

The scale from sound to angle also depends on where the phone sits, so recentre after moving it, and
[recalibrate](#calibration) if turns look too big or too small.

### 3.3 Simulated signals

**Table 3.** Checks run by `swift test` on simulated signals, at low signal strength with small body movements.

| Check | Result |
|---|---|
| Yaw jitter, head still | 0.083° raw → **0.012°** smoothed (6.7× quieter) |
| Worst error during 30° turns, 20 ms prediction | 2.7° |
| 1 s noise burst (~30 dB above the tones), true angle 25° | ends at 25.0° with the hold, 19.8° without |
| 90° turn in 0.3 s | no cycle slip |
| Dropped audio buffers, a tone fading out, 2 mm/s clock drift | stays on track |
| `.relaxed` preset, head still | no change at all over 1.4 s; still follows a 25° turn |

Results on real recordings are worse than these, mainly because of echoes.

## 4. Limitations

- The glasses must reproduce 17–19.5 kHz. VITURE Pro 2 is flat there and
  falls 18 dB by 20.5 kHz. Tones are configurable (`leftFrequencies` /
  `rightFrequencies`, at least 200 Hz apart); the 0.1.0 set is in
  `SonarConfiguration.legacyLeftFrequencies`.
- Glasses volume matters a lot: on device, low volume raised jitter from about
  1° to 7.6°. iOS reports the glasses route's volume wrongly, so ask the user.
- After large look-aways (~50°, beyond the calibrated range) tracking can come
  back 5–17° off; recentre.
- Tracking is relative: it needs recentring and has no absolute heading.
- Turns are typically about 4° off. Echoes make single tones lose or gain whole wavelengths, about 2.4° each time.
- Pitch is experimental: it under-reads, most of all looking down. Roll is not measured.
- The demo mirrors the phone screen to the glasses. A production app should
  render to the external display scene directly.

Planned work is in [ROADMAP.md](ROADMAP.md).

## 5. Using the SDK

### Install

SonarPose is a Swift package (iOS 17+).

#### In an Xcode project

1. **File → Add Package Dependencies…**
2. Paste `https://github.com/keithahern/SonarPose.git`
3. Dependency rule: **Up to Next Major Version** from `0.3.1` (or **Branch: main**
   while it's changing fast).
4. Add the **SonarPose** library to your app target.

#### In another Swift package

```swift
dependencies: [
    .package(url: "https://github.com/keithahern/SonarPose.git", from: "0.3.1"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "SonarPose", package: "SonarPose"),
    ]),
]
```

#### With XcodeGen

```yaml
packages:
  SonarPose:
    url: https://github.com/keithahern/SonarPose.git
    from: 0.3.1
targets:
  MyApp:
    dependencies:
      - package: SonarPose
```

#### Working on the SDK and an app together

Clone SonarPose next to your app and add it as a **local** package (File → Add
Package Dependencies… → Add Local…). Your edits to the SDK then build straight
into the app. Commit and push them to this repo so other projects get them.

#### App setup

Add to your app's Info.plist:
- `NSMicrophoneUsageDescription` (sonar)
- `NSMotionUsageDescription` (AirPods, if used)

### Quick start

```swift
import SonarPose

let tracker = SonarHeadTracker()          // or AirPodsHeadTracker()
try await tracker.start()
tracker.recenter()                        // when the user faces forward

// Render loop, any thread. Predict to when the frame will be visible:
if let pose = tracker.pose(at: CACurrentMediaTime() + 0.03) {
    cameraNode.simdOrientation = pose.simdQuaternion   // world-locked scene
}

// Or observe every update:
for await pose in tracker.poseUpdates() { print(pose.yawDegrees) }
```

Code against `HeadPoseSource` to let users pick sonar or AirPods.

#### Calibration

Yaw scale depends on the person, the glasses and where the phone sits.

```swift
tracker.recenter()                              // facing forward
// user turns to a mark 30° to the left…
tracker.calibrateYaw(knownDegrees: 30)
// Left and right turns can differ; set calibration.yawRightDegreesPerMillimeter
// for right turns (nil = same as left).
save(try JSONEncoder().encode(tracker.calibration))
```

Load it next time through `SonarConfiguration(calibration:)`. The default
scale is 0.5 °/mm (about 2 mm of L−R path per degree, measured on device;
0.1.0 assumed 2.0). Configurations saved by 0.1.0 still decode.

#### Tuning

```swift
tracker.setSmoothing(.steady)        // video watching
tracker.toneLevelDB = -15            // more signal if SNR is low
try tracker.useMicrophone(.front)    // try each mic for the best pocket SNR
for await d in tracker.diagnosticsUpdates() { /* per-tone SNR, raw vs smoothed yaw… */ }
```

#### Recording and replay

Record the raw mic audio on the phone, then replay it on a Mac through any configuration and
score it. That's how to tune on real data, and how to report a tracking bug.

```swift
try tracker.startRecording(to: folder)                    // ~11.5 MB a minute
tracker.recordReference(airPodsPose, source: "airpods")   // optional: a pose to judge against
tracker.recordMark("look_left")                           // optional: your own markers
try tracker.stopRecording()
```

```sh
swift run sonarpose-replay <folder>                       # jitter, tracking, error vs reference
swift run sonarpose-replay <folder> --smoothing relaxed --csv out.csv
```

The demo app's **Record** button does this, using AirPods as the reference when they're
connected; recordings appear in the Files app. A recording is plain files (`audio.wav`, CSVs,
`meta.json`), so Python can read it too. In code, `SonarRecording(directory:).replay(configuration:)`
replays one.

#### Playing alongside Spotify and other audio

- **Never pauses or lowers other apps.** The session is always mixable
  (`.mixWithOthers`, no `.duckOthers`), so Spotify, Podcasts and your own
  app's sounds keep playing, and the tones are mixed in by iOS.
- **Bluetooth stays in stereo.** `.allowBluetoothA2DP` stops iOS switching
  headphones to low-quality call audio when the mic is on.
- **Minimal device-wide changes.** No forced sample rate. The session is only
  reconfigured when it isn't already suitable, and the buffer size is changed
  only if it's large. Each of these changes causes a brief dropout for every
  app on the device.
- **`stop()` doesn't cut other audio.** It restores the previous category and
  leaves the session active. Set `deactivatesSessionOnStop = true` if your
  app has no audio of its own.
- **System volume scales the tones.** `automaticToneLevel` (on by default)
  raises the tones when the signal weakens, for example when music is turned
  down for bed, and lowers them when it's strong. `currentRoute.systemVolume`
  lets you warn the user.
- **The tones follow the audio route.** If Spotify is playing to AirPods, so
  are the tones, and the glasses' speakers get nothing. Check
  `currentRoute.outputIsExternal` and the output names.
- **Loud music with lots of very high treble** (cymbals) can briefly mask the
  tones. The averaged noise floor and outlier rejection ride through it, and
  you can move the tones up if the glasses allow
  (`leftFrequencies` / `rightFrequencies`).

#### Your own audio engine

If your app already runs an `AVAudioEngine`, set
`tracker.configuresAudioSession = false` and keep the session in
`.playAndRecord` (mode `.measurement`). You can also feed `SonarPoseProcessor`
directly and render the tones yourself with `ToneSynth`. Both are in
`SonarPoseCore`, which has no AVFoundation dependency.

### Package layout

| Target | Contents |
|---|---|
| `SonarPoseCore` | Platform-independent DSP: `ToneBank`, `SonarPoseProcessor`, filters, `ToneSynth`, `HeadPose`, `HeadPoseSource`. Builds and tests on Linux too. |
| `SonarPose` (iOS) | `SonarHeadTracker` (AVAudioEngine, real-time-safe buffer handoff, interruption handling), `AirPodsHeadTracker`. Re-exports the core. |
| `Examples/SonarPoseDemo` | Tuning UI (raw vs smoothed yaw chart, presets, calibration, SNR) and a 3DoF virtual screen that plays videos from Files. |

### Develop

```sh
swift test                                   # core tests (macOS or Linux)
cd Examples/SonarPoseDemo && xcodegen generate && open SonarPoseDemo.xcodeproj
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux and builds the
SDK and demo for iOS on a macOS runner.

## Acknowledgements

The idea, direction and testing on the glasses are Keith Ahern's. The code was written by Claude (Anthropic), with
Qwen running locally for smaller pieces: many of the unit tests, the echo simulator, and the dropout and lost-tone
fixes, all reviewed by Claude.

SonarPose is an independent project, not affiliated with or endorsed by VITURE or Apple.

## References

1. R. E. Kalman. "A New Approach to Linear Filtering and Prediction Problems." *Journal of Basic Engineering*, 82(1), 1960.
2. G. Casiez, N. Roussel and D. Vogel. "1€ Filter: A Simple Speed-based Low-pass Filter for Noisy Input in Interactive Systems." *CHI 2012*.

## Licence

[MIT](LICENSE): use it for anything, including commercial work, as long as you keep the copyright notice.
