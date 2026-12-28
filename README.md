# SonarPose

Head tracking for XR glasses on iPhone with **no extra hardware**.

![A head turning, with the angle SonarPose hears drawn against AirPods head tracking](docs/demo.gif)

SonarPose plays inaudible tones through the glasses' left and right speakers
and listens with the iPhone's own microphone. So far it has only been tested with
the phone propped up in front of you; a pocket is the aim, but untested.
As your head turns, one speaker gets closer to the phone and the other farther
away; the tones' phase shifts reveal the movement. Your app's normal audio
keeps playing, with the tones mixed in.

It also includes an **AirPods** head tracker behind the same protocol, so apps
can fall back to AirPods with no other code changes.

> **Status: experimental.** The signal-processing core is unit-tested
> against simulated signals. Its defaults come from on-device testing
> with VITURE Pro 2 glasses and an iPhone (the SonarProbe test bench in
> [`TestBench/SonarProbe`](TestBench/SonarProbe); see its `HANDOFF.md`).

## How accurate is it?

| | Result |
|---|---|
| **Turning your head** | **Within 5° of AirPods 69% of the time**, typically about 4° off, worst 12° |
| **Holding still** | Stays within about 1°, with 0.03° of shake |
| **Lag** | About 16 ms, after looking 30 ms ahead |
| **Coughs and loud noises** | Can throw it far off (59° at worst); recentre |
| **Looking up and down** | Experimental, not scored |

That's good enough for a steady virtual screen or a scene to look around in. It is not a
replacement for a real motion sensor.

*How this was measured (0.3.0):* one person, one session on 28 December 2026, VITURE glasses, iPhone 16
propped up in front, about a minute still and two minutes of ±30° turns, zeroed once at the start. The
reference was AirPods head tracking, corrected for its own drift (7.5° a minute, measured in the still
recording). Each figure is the middle result of 12 replays with slightly shifted timing; the 69% ranged from
49% to 79%. Expect different numbers with other glasses, rooms and phone positions.

Score your own: record in the demo app with AirPods in, then `swift run sonarpose-replay <folder>`. The tool
doesn't correct for AirPods drift, so keep recordings short.

## How it works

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

### Jitter control

| Stage | What it does |
|---|---|
| Time-averaged noise floor + validity hysteresis | Stops a single noisy reading from making a tone drop out and re-align. That was the main source of slow wander. |
| Tone fade (200 ms) | A tone leaving or rejoining the average ramps its weight, so the average doesn't jump. On device this removed a jump of about a third of the screen width roughly once a second. |
| Continuous tones | A tone that weakens keeps its phase path (paused below 3 dB SNR, resumed using its side's movement) instead of being re-aligned, which on device left offsets. |
| Noise-burst hold | A cough or clap drowns every tone. Tracking holds until it passes, rolls back the few hops before detection, and continues with no offset. |
| Kalman (constant velocity) | Weights each reading by SNR, rejects outliers (reflections, cycle slips), estimates speed for prediction. |
| Adaptive noise level | Learns the real measurement noise while your head is still, so smoothing and outlier rejection suit each device, pocket and room. In tests it cut wrongly rejected readings 3.6× (76 → 21; 10× with 0.1.0's two tones). |
| One-Euro | Heavy smoothing when your head is still, light smoothing when moving. Removes most of the visible jitter. |
| Stillness lock (optional) | Freezes the output while your head is still and blends back in once you move past a threshold. On in `.steady` and `.relaxed`. |

Measured on simulated signals at low SNR with body micro-movement (`swift test`):

| Check | Result |
|---|---|
| Yaw jitter, head still | 0.083° raw → **0.012°** smoothed (6.7× quieter) |
| Worst error during 30° turns, 20 ms prediction | 2.65° |
| 1 s noise burst (~30 dB above the tones) | no offset afterwards (1.4° vs 25° truth without the hold) |
| 90° turn in 0.3 s | no cycle slip |
| Dropped audio buffers, a tone fading out, 2 mm/s clock drift | stays on track |
| `.relaxed` preset, head still | output completely steady (no change at all over 1.4 s); still follows a 25° turn |

Presets: `.responsive`, default, `.steady`, `.relaxed` (lying still, winding down), `.off`. All parameters live in `SmoothingConfiguration`.

## Install

SonarPose is a Swift package (iOS 17+). The repository is **private**, so Xcode
needs a GitHub account with access to it: Xcode → Settings → Accounts → add
your GitHub account.

### In an Xcode project

1. **File → Add Package Dependencies…**
2. Paste `https://github.com/keithahern/SonarPose.git`
3. Dependency rule: **Up to Next Major Version** from `0.3.0` (or **Branch: main**
   while it's changing fast).
4. Add the **SonarPose** library to your app target.

### In another Swift package

```swift
dependencies: [
    .package(url: "https://github.com/keithahern/SonarPose.git", from: "0.3.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "SonarPose", package: "SonarPose"),
    ]),
]
```

### With XcodeGen

```yaml
packages:
  SonarPose:
    url: https://github.com/keithahern/SonarPose.git
    from: 0.3.0
targets:
  MyApp:
    dependencies:
      - package: SonarPose
```

### Working on the SDK and an app together

Clone SonarPose next to your app and add it as a **local** package (File → Add
Package Dependencies… → Add Local…). Your edits to the SDK then build straight
into the app. Commit and push them to this repo so other projects get them.

### App setup

Add to your app's Info.plist:
- `NSMicrophoneUsageDescription` (sonar)
- `NSMotionUsageDescription` (AirPods, if used)

## Quick start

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

### Calibration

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

### Tuning

```swift
tracker.setSmoothing(.steady)        // video watching
tracker.toneLevelDB = -15            // more signal if SNR is low
try tracker.useMicrophone(.front)    // try each mic for the best pocket SNR
for await d in tracker.diagnosticsUpdates() { /* per-tone SNR, raw vs smoothed yaw… */ }
```

### Recording and replay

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

### Playing alongside Spotify and other audio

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

### Your own audio engine

If your app already runs an `AVAudioEngine`, set
`tracker.configuresAudioSession = false` and keep the session in
`.playAndRecord` (mode `.measurement`). You can also feed `SonarPoseProcessor`
directly and render the tones yourself with `ToneSynth`. Both are in
`SonarPoseCore`, which has no AVFoundation dependency.

## Package layout

| Target | Contents |
|---|---|
| `SonarPoseCore` | Platform-independent DSP: `ToneBank`, `SonarPoseProcessor`, filters, `ToneSynth`, `HeadPose`, `HeadPoseSource`. Builds and tests on Linux too. |
| `SonarPose` (iOS) | `SonarHeadTracker` (AVAudioEngine, real-time-safe buffer handoff, interruption handling), `AirPodsHeadTracker`. Re-exports the core. |
| `Examples/SonarPoseDemo` | Tuning UI (raw vs smoothed yaw chart, presets, calibration, SNR) and a 3DoF virtual screen that plays videos from Files. |

## Develop

```sh
swift test                                   # core tests (macOS or Linux)
cd Examples/SonarPoseDemo && xcodegen generate && open SonarPoseDemo.xcodeproj
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux and builds the
SDK and demo for iOS on a macOS runner.

## Before releasing

- [x] Test the DSP on a real device with the glasses (via SonarProbe).
- [ ] Test with the phone in a pocket (device tests so far had it propped up in front).
- [ ] Rename the bundle IDs in the example from `com.example`.
- [ ] Check the trademark position before using any glasses brand name in the product name or marketing.

## Roadmap

See [ROADMAP.md](ROADMAP.md).

## Known limits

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

## Credits

- **Idea and direction, and testing on the glasses:** Keith Ahern
- **Code:** Claude (Anthropic), with Qwen running locally for smaller pieces: many of the unit tests, the
  echo simulator, and the dropout and lost-tone fixes, all reviewed by Claude

## License

Proprietary. All rights reserved. See [LICENSE](LICENSE).
