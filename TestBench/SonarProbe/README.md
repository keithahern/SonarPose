# Sonar Probe — feasibility test

Tests whether an iPhone can track head movement by playing inaudible tones
through VITURE glasses' speakers and listening with its own mic (phone in a
suit top pocket). No extra hardware.

- Left speaker plays **19.0 kHz**, right speaker plays **20.5 kHz** (adjustable).
- The phone mic records; a lock-in demodulator measures each tone's level and
  phase every 10 ms.
- Phase change → path-length change (λ ≈ 17 mm at 20 kHz, so sub-mm resolution).
- **L − R** ≈ head turn (clock drift between phone and glasses cancels out).
- **Common** ≈ nod + slow clock drift.
- Phone motion sensors are logged too (torso reference).

## Build

Requires a Mac with Xcode 15+ and an iPhone on iOS 17+ (a real device: the
simulator has no useful audio route for this).

**Option A — XcodeGen**
```sh
brew install xcodegen
cd SonarProbe && xcodegen generate && open SonarProbe.xcodeproj
```

**Option B — by hand**
1. Xcode → New Project → iOS App, SwiftUI, name `SonarProbe`.
2. Delete the generated `ContentView.swift` and `SonarProbeApp.swift`; drag in
   everything from `Sources/`.
3. Target → Info: add `Privacy - Microphone Usage Description`.
4. Build Settings: **Swift Language Version = Swift 5**, and on Xcode 26+
   **Default Actor Isolation = nonisolated** (the audio-thread classes must
   not be MainActor-isolated).

Then pick your Team under Signing & Capabilities and run on the phone.

## Test procedure

Connect the glasses to the iPhone. Tap **Start** and check the **Audio route**
section: `Out` should be the glasses (USB/HDMI-type port), and `In` should be
`iPhone Microphone`. If `Out` is the speaker, the glasses aren't receiving audio.

1. **Do the glasses play ultrasound?** Phone on a table about 30 cm from the
   glasses → **Run frequency sweep**. Look at 19–21 kHz versus 10 kHz.
   - Within ~25 dB of 10 kHz and well above the noise floor: good, continue.
   - At the noise floor: the glasses filter it out. Try 17–18 kHz with the
     steppers (some people can hear these).
2. **Signal in the pocket.** Wear the glasses, phone in a top pocket. Try each
   **Phone mic** option (Bottom/Front/Back) and phone orientations. You want
   both tone dots green (SNR > 20 dB). Raise **Tone level** if needed.
3. **Head turn.** Face forward, tap **Zero**. Slowly turn left ~30°, back,
   right ~30°, back; repeat 3×. Watch **L − R** on the chart.
   - Good: a clean swing one way and then the other (rough estimate 5–20 mm for
     30°), repeatable, back near 0 at centre.
4. **Nod** up/down: **Common** should move; L − R should move much less.
5. **Torso only:** keep your head fixed relative to your body and turn your whole
   body. Phone yaw changes; L − R should stay roughly flat.
6. **Soundtrack:** turn on the audible chord and repeat step 3. Tracking should
   be unaffected.
7. **Prepare CSV → Share** to save the log.

## Reading the result

| Outcome | Meaning |
|---|---|
| Sweep shows nothing above ~18 kHz | Glasses filter ultrasound; approach needs audible-edge tones or is dead |
| Tones visible but SNR < 10 dB in pocket | Pocket/fabric too lossy; try mic choice, level, phone orientation |
| SNR good, L − R noisy/jumping | Multipath or unwrap failures; needs better DSP (e.g., multiple tones/chirps) |
| SNR good, L − R clean and repeatable | Feasible → build the head tracker + 3DoF player |

## Known limits of this test

- Measures change only (relative). Zero is manual.
- The audio threads read settings without locks — fine for a test rig, not production.
- Head tilt sideways (roll) looks similar to a turn; not separated here.
