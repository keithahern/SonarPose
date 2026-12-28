# Handoff: context for continuing this project

Read this first, then README.md.

## Goal
3DoF apps (first: a 3DoF video player) for VITURE XR glasses on iPhone, with
**no extra hardware**.

## Why this approach
- iOS apps cannot read the glasses' IMU over USB-C (no app access to USB HID;
  DriverKit is iPad-only). VITURE confirms head tracking is disabled when the
  glasses plug directly into an iPhone; their own fix is a hardware adapter,
  which is ruled out here.
- The glasses can't put their pose into the audio (only firmware could do
  that).
- So instead the phone uses the glasses' speakers as **sonar beacons**: it
  mixes inaudible tones (L 19.0 kHz, R 20.5 kHz) into the audio, the phone's
  own mic (phone in a suit top pocket) hears them, and head movement changes
  each tone's phase. L − R phase ≈ head yaw (clock drift cancels); common mode
  ≈ nod + drift. Phone IMU = torso reference.
- Fallback pose sources if sonar fails: AirPods head tracking
  (CMHeadphoneMotionManager), or ARKit face tracking with the phone propped up.

## Current state
- `Sources/` is a SwiftUI feasibility-test app (SonarProbe).
- 2026-12-03: `xcodegen generate` + `xcodebuild` (Xcode 27.2, generic iOS,
  unsigned) **builds clean, zero errors/warnings** — also under Swift 6 mode
  and MainActor default isolation. The earlier "errors" were not reproduced.
- project.yml now sets bundle ID `com.keithahern.sonarprobe` and
  takes DEVELOPMENT_TEAM from the `SONAR_TEAM` environment variable.
  Installed and launched on the iPhone 16 on 2026-12-03. Rebuild/install with:
  `xcodebuild -project SonarProbe.xcodeproj -scheme SonarProbe -destination 'id=<your-device-id>' -allowProvisioningUpdates build`
  then `xcrun devicectl device install app --device <your-device-id> <path>/SonarProbe.app`.
- Guided test mode (2026-12-03): launch from the Mac over Wi-Fi with
  `scripts/run.sh start <quick|table|pocket> -toneL 19000 -toneR 19500 -label x [-sweep 1]`,
  pull with `scripts/run.sh pull` (runs/<time>-<script>-<label>/: data.csv with
  `event` column, events.csv, sweep.csv, meta.txt). Voice cues play in the
  glasses. `-diag 1` tries 7 audio setups and logs mic levels (also to
  Documents/diag.txt). Add `--console` to the devicectl launch to watch live.
- GOTCHA: Xcode's Devices window "View Screen" mirroring makes iOS feed exact
  zeros to every app's mic (Voice Memos too; Siri still works), and it stays
  broken until Xcode is quit AND the phone restarted. Don't mirror.
- Use tones 19.0 / 19.5 kHz: the glasses' output drops ~18 dB at 20.5 kHz.
- RESULT, table run 2026-12-03 (runs/20261203-195100-table-table-nocase,
  phone on table ~30 cm in front of chest, case off, 19.0/19.5 kHz, -20 dBFS):
  head yaw works and repeats. Relative to centre (~+20 mm): left ~30° = +74 /
  +101 / +106 mm, right ~30° = -80 / -81 / -85 mm. Holds steady to ±0.3–3 mm
  (≈3 mm per degree, so <1° noise). Nods leave L-R unchanged and move Common
  by -80…-100 mm, so yaw and pitch separate as designed.
  Problem: offset jumps of ~20 mm (~7°) at a few moments (after the first turn,
  after the nods), coinciding with deep fades (one tone down to -100…-120 dBFS)
  during motion → phase-unwrap slips. Use `scripts/analyze.py runs/<run>`.
- Multi-tone tracker (DSP.swift SideTracker): 3 tones/speaker (L 18.0/18.6/19.2,
  R 18.3/18.9/19.5 kHz), each unwrapped continuously, amplitude²-weighted
  mean of positions, whole-wavelength slip snapping against the median of the
  other tones. (A first version that took the median of per-block *steps*
  drifted badly in simulation: integrating steps from switching tones is not
  path-independent. Don't go back to that.)
- RESULT multi1 (runs/20261203-200456-table-multi1): centre after turns stays
  within 0…18 mm with the new tracker vs drifting 2 → -76 mm with the old
  single-tone method on the same audio. Turns: left +44…+72, right -49…-63 mm
  from centre. Weakness: nods shifted L-R by +15…+30 mm (old method did not),
  likely because amplitude weights swing between tones with different
  reflection bias when the head pitches.
- Per-tone logging added (left/right_tones_mm, *_tones_dbfs). Offline replay:
  `python3 scripts/replay.py runs/<run>` scores weighting variants.
  RESULT multi2 (runs/20261203-202016-table-multi2): all variants similar
  (centre sd 14–45 mm, turn sd 3–22 mm); amplitude weighting choice barely
  matters, snapping may hurt when reflection bias exceeds ~0.6 λ. Can't tell
  tracker error from how far/where the head actually went: no ground truth.
- Ground truth: ARKit face tracking (`-face 1`, phone propped upright facing
  the user ~58 cm away; columns face_*). With the phone upright ARKit's axes
  are landscape-based: logged face_pitch is really head YAW (left negative),
  face_yaw is really head pitch. scripts/replay.py swaps them automatically
  when face roll ≈ ±90°.
- RESULT face2 (runs/20261205-000630-table-face2, volume 30%, turns ~45–50°):
  scored against truth, equal weights + NO snapping = 4.4° RMS (max 17°);
  per hold, turn errors 0.1/1.4/3.7/0.9/-8.0/-0.4°, centres within ±8°,
  nods leave ~6° offset. Scale 2.0 mm of L-R per degree of yaw. The old
  single-tone method was 10.6°; amp²+snapping 12°; phone's build then 16°.
  The 19.2/19.5 kHz pair alone scored 4.3°, lower pairs 11–14° (why unknown).
  DSP.swift now uses equal weights, snapping off.
- Phone volume matters (tones scale with it; glasses route has its own
  volume). It's now logged in meta.txt and events; warning below 40%.
- RESULT face3 (runs/20261205-001211-table-face3, new build, same setup):
  the phone's own output scored 8.1° RMS (max 29° in replay of the same
  method; 41.7° max in the per-row fit), best of all variants again; old
  single-tone method 14.1°. Per hold: turn errors +9.7/+8.9/+6.6/+9.8/-4.8/-3.5°,
  centres within ±15°. Scale this run 1.39 mm/deg vs 2.03 last run, and left
  turns read larger than right: response varies by session and is asymmetric,
  so a real tracker needs per-session calibration (e.g. against a known
  turn, or ARKit/AirPods once). Best single tone pair differs per run
  (19.2/19.5 best in face2, worst in face3), so keep multiple tones.
  Face tracking drops out when looking down (phone propped too high).
- Next: investigate nod leakage;
  try higher/wider tone sets (19.0–19.8 kHz); then pocket geometry and a
  drift/recentre strategy.

### Glasses display and calibration (2026-12-05)

- **Glasses as a second display** (`Sources/ExternalDisplay.swift`). On iOS 27 an app only gets an
  external-display scene if a presented view controller calls `registerSceneAccessory(.externalNonInteractive(...))`;
  otherwise the system mirrors. `GlassesAccessoryRegistrar` (an invisible row in ContentView) does this.
  The Info.plist scene manifest also lists the role. The view shows a centre cross, ±20° markers
  (from the Pro 2's 50° diagonal FOV, override `-fov`), per-step instructions with the target marker
  highlighted, a rough live angle (default 1.5 mm/°), and after calibration a world-locked red dot.
- **`-guided calibrate`** (55 s): look at an object, turn right until it meets the left marker, centre,
  turn left until it meets the right marker, centre, then 25 s of free looking. Captures the median L−R
  over 1.5 s at each step; left and right scales are separate. Rejected if the centre drifts more than
  10°. Scales are saved in UserDefaults; `sonar_yaw_deg` is in the CSV. Score with `scripts/calcheck.py`
  (needs `-face 1`).
- **Phone flat on the table is bad**: the three tone pairs disagreed by 20–40 mm and the centre drifted
  10–20 mm in 30 s (two runs, both rejected). Propped upright facing the user is much better.
- **Propped run (cal3-propped, face truth)**: centre drift 0.7 mm, turns of 31 and 37 mm.
  - Face tracking says the user actually turned 16–17° when the object met the 20° markers. Either the
    FOV figure is too wide or lining up is imprecise, so the marker scales come out about 20% low.
  - Check phase vs face: RMS 8.4° overall, 2.8° in the first 10 s, but drifting about +0.7°/s.
    With face-derived scales and the drift removed, RMS is 2.2°.
  - So **slow drift is now the main error**, then scale. Needs a re-centring strategy (e.g. snap to
    centre when the head is still and facing forward, or use the phone's IMU/ARKit as a slow reference).
- iOS reports `outputVolume` 30% on the glasses route even when the buttons are higher; the warning is
  unreliable there.

### Drift investigation (2026-12-05)

- The check-phase drift in cal3-propped is **not slow drift**: individual tones end up whole wavelengths
  away from the other tones on their side (e.g. left 18.6 kHz ended about 3λ off).
- Cause: a tone fades 20–35 dB below its neighbours (a multipath null), and near the null its phase wanders
  a few mm per block. It is never a single big step, so step/window slip detectors don't catch it.
  The SNR gate doesn't exclude it, because it compares against the noise bin, not the other tones.
- Tried offline (scored against ARKit on face2 / face3 / cal3):
  | fix | face2 | face3 | cal3 |
  |---|---|---|---|
  | current (equal mean) | 4.4° | 8.1° | 4.2° |
  | median of tones | 4.3° | 9.8° | 3.2° |
  | drop tones > 6–9 mm from median | 4.4° | 10.0° | 3.1° |
  | windowed slip detector | unstable | unstable | 4.2° |
  | freeze faded tones (> 10 dB below side max), re-anchor on recovery (`scripts/fade_replay.py`) | 3.7° | 20.1° | 2.1° |
  | slow re-centre leak τ = 30 s | 5.3° | 8.5° | 3.7° |
- No fix wins on all three runs, so the app is unchanged (still the equal mean). The leak bounds drift
  but hurts held turns: it's a UX choice for the video player, not an accuracy fix.
- `fade_replay.py` had a deadlock (a side whose tones all faded never recovered); fixed, which removed
  the face3 blow-up.
- Two more propped calibrate runs with face truth, same session: cal4-std (3 tones/side, 18–19.5 kHz)
  and cal5-wide (4 tones/side: L 17.0/17.8/18.6/19.4, R 17.4/18.2/19.0/19.5 kHz).
  `scripts/compare_fixes.py` over all five truth runs (fit = free linear fit RMS; ck = marker-calibrated
  free-looking RMS):
  | variant | face2 | face3 | cal3 | cal4-std | cal5-wide |
  |---|---|---|---|---|---|
  | mean (app) | 4.4 | 8.1 | 4.2 / ck 8.3 | 2.9 / ck 6.0 | **1.3 / ck 2.9** |
  | median | 4.3 | 9.7 | 3.2 / ck 6.8 | 1.6 / ck 3.4 | 0.7 / ck 2.9 |
  | drop tones > 9 mm from median | 4.4 | 10.1 | 3.2 / ck 6.6 | 1.6 / ck 2.7 | 0.6 / ck 2.5 |
  | fade freeze X=15 dB | 5.4 | 8.0 | 3.0 / ck 6.8 | 1.1 / ck 2.2 | 1.6 / ck 3.4 |
- **Wide tones are now the default** (`TonePreset.wide`). With the unchanged mean tracker they gave the best
  run so far. Only one run per tone set, so confirm with more runs.
- The tracker is unchanged: no fix wins consistently. "Drop > 9 mm" and median help the calibrate runs but
  hurt face3. The remaining ck error includes the ~20% marker-scale error (users reach the 20° markers
  at 15–17° of real turn); check the glasses' FOV next.

### 3DoF screen test (2026-12-05)

- **`-guided screen`**: calibration, then a 30°-wide 16:9 virtual screen fixed straight ahead in the
  glasses (`VirtualScreen` in ExternalDisplay.swift), with cues to look at its edges, look away and come
  back, then look freely. It stays on after the run. On the phone: a "3DoF screen in glasses" toggle
  (needs a saved calibration) and "Re-centre screen here" (zero). The drain loop now runs at ~60 Hz.
- screen2 (wide tones, propped, face): the user said "tracking is ok", but about once a second the screen
  jumped 30–40% of its width and snapped straight back. Free-looking RMS vs face was 6.4°.
  - Cause: one-block 4–7° flicks when a tone crossed the 10 dB SNR gate. Its reading differs from the
    others, so the mean flicked as it joined and left.
  - Fix (in the app): an SNR hysteresis gate (leave below 10 dB, rejoin above 13 dB) plus weights that
    ramp over 200 ms. Replay (`scripts/ramp_replay.py`): jumps/min dropped from 461 to 0 on screen2 and
    to 0–3 on the other five runs, with RMS unchanged or slightly better everywhere.

- screen3-ramp: with the ramp fix, steps > 2° fell from 609 to 54/min, but the user still saw jitter.
  Jitter (sd of 0.3 s high-pass) was 1.85° for the sonar vs 0.24° for face. **Before a cough at +53 s the
  free-looking RMS vs face was 3.5°** (best yet). The cough raised the noise bin from about −90 to −57 dB
  for 1.5 s, scrambled the phases and left a permanent ~33° offset.
- Fixes now in the app:
  - `NoiseBurstDetector`: a burst is when the 50 ms median noise is 10 dB above the 2 s median. During a
    burst, SideTracker freezes each tone's unwrapping and holds the output; on recovery it takes the
    shortest phase step. Replay (`scripts/freeze_replay.py`): screen3 14.5° → 5.7°, others unchanged
    (worst +0.4°). Per-tone freezing on low SNR was tried and rejected: it hurt face2 (fast big turns).
  - Display smoothing: EMA τ = 60 ms on sonar yaw (`scripts/smooth_replay.py`: jitter 1.85° → 0.78°, no
    measurable lag). The 1€ filter did worse because the jitter is fast enough to look like motion.

### Screen test with all fixes (2026-12-05 evening)

- screen6: the glasses' volume was low; tones were about 20 dB weaker (−93 dBFS, median SNR 15 dB),
  giving 7.6° jitter and frequent noise-burst freezes. **The glasses' volume matters a lot**; the phone's
  outputVolume reading doesn't show it (it always reports 30%).
- screen7-loud (volume up, −79 dBFS, SNR 33 dB): user said "not bad".
  - Jitter 0.90° (face 1.44°), steps > 2° at 3/min (was 54 in screen3, 590 in screen6). Calibration drift 3 mm.
  - Holds track well: screen edges read ±17° on the sonar vs ±13° on face. That's the marker scale
    (markers at "20°" are reached at ~16° real), which is consistent in display terms for a world-locked screen.
  - **Remaining problem: big look-aways.** After looking ~52° left (sonar said 70°), returns to centre were
    5–8° off, and free looking ended 17° off. Within ±15°: RMS 8.5°; overall 11.2°.
  - Next: handle excursions beyond the calibrated range (re-centre when back near the screen and still,
    or a slow leak), or limit the useful range.

### Parked here (2026-12-05) — resume steps

1. The installed build has the burst freeze and 60 ms smoothing, but neither has been tried on the glasses yet. Rerun:
   `xcrun devicectl device process launch --device <your-device-id> --terminate-existing --console com.keithahern.sonarprobe -- -guided screen -face 1 -label screen4`
   (phone propped facing the user, glasses plugged in), then `scripts/run.sh pull`,
   `python3 scripts/calcheck.py runs/<run>` and `python3 scripts/jitter.py runs/<run>`.
2. If the screen is steady: build a re-centre strategy for long sessions (slow leak or "snap to forward
   when still"), and check the glasses' FOV (markers are reached at 15–17° of real turn, not 20°).
3. Untested: the phone in a pocket, and runs with wide tones beyond cal5/screen2/screen3.

## Open questions the test answers
1. Do the glasses reproduce 19–21 kHz? (frequency sweep)
   → Yes up to ~20 kHz (19.5 kHz −2.8 dB vs 10 kHz); −18.5 dB at 20.5 kHz,
     near noise above 21 kHz.
2. Is SNR > 20 dB with the phone in a pocket? Which mic (bottom/front/back)?
   → On a table / propped up: 35–45 dB with the bottom mic. Pocket not tested
     yet.
3. Can iOS output to the glasses while recording from the built-in mic?
   → Yes (Out: VITURE [HDMIOutput], In: iPhone Microphone). Beware Xcode
     screen mirroring, which silences the mic.
4. Is L − R clean and repeatable for ±30° head turns (expected ~5–20 mm)?
   → On a table: yes, ~2 mm per degree (±45° ≈ ±90 mm), ~4.4° RMS error vs
     ARKit ground truth with the current tracker.

## Next steps after feasibility passes
Build the head tracker (behind a `PoseSource` protocol so AirPods / face
tracking can swap in), then the 3DoF player: render to the glasses as an
external display (not mirroring), world-locked virtual screen, recenter,
drift handling, prediction.
