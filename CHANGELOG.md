# Changelog

## Unreleased

- **Recording and replay** (roadmap #1): `SonarHeadTracker.startRecording(to:)` /
  `stopRecording()` / `recordReference(_:source:)` / `recordMark(_:)` save raw mic audio, poses,
  events and reference poses. `SonarRecorder` and `SonarRecording` (core) write and replay them, with
  dropouts and recentres reproduced exactly.
- `sonarpose-replay` command-line tool: replays a recording on the Mac with any configuration
  and scores jitter, tracking, and error and drift against the reference.
- Demo: **Record** and **Mark** buttons; AirPods recorded as the reference when connected.
- Fix: a cough in the middle of a turn could leave a tone a wavelength out (several degrees of
  permanent offset). The filters now carry the head's motion across the hold. Found by replaying
  a recording with the new tool.
- `ROADMAP.md`.

## 0.2.0

Defaults and behaviour from on-device testing (VITURE Pro 2 + iPhone, the
SonarProbe test bench, now in `TestBench/SonarProbe`).

- **Default tones** are now four per side in the glasses' flat band:
  L 17.0/17.8/18.6/19.2 kHz, R 17.4/18.2/19.0/19.5 kHz (was 19/20 and
  19.5/20.5 kHz, which the glasses attenuate up to 18 dB). The old set is
  `SonarConfiguration.legacyLeftFrequencies` / `legacyRightFrequencies`.
- **Default yaw scale** is 0.5 °/mm (was 2.0), as measured on device. New
  `SonarCalibration.yawRightDegreesPerMillimeter` for right turns.
- **Equal tone weighting** (`toneWeighting: .equal`, new default; `.snr` was 0.1.0's
  behaviour). SNR weighting let one tone dominate and jump.
- **Tone fade**: tones joining or leaving the average ramp over `toneFadeDuration`
  (0.2 s); they rejoin after 3 hops at `minimumSNRDB + toneJoinMarginDB` (3 dB).
- **Continuous tones**: a weak tone keeps its phase path (pauses below
  `tonePauseSNRDB`, 3 dB, and resumes from its side's movement) instead of being
  re-aligned. `rebaseReturningTones = true` restores 0.1.0's behaviour.
- **Noise-burst hold** (`noiseBurstThresholdDB`, 10 dB; nil turns it off): coughs and
  claps hold the pose, roll the trackers back to before the burst, and leave no
  offset. `SonarDiagnostics.isNoiseBurst`.
- The noise floor ignores single readings above 4× its level, so a burst's onset
  can't inflate it.
- Configurations encoded by 0.1.0 still decode (new keys take their defaults).
- 19 unit tests (new: noise burst, old-config decoding, right-turn scale, tone spacing).

## 0.1.0 (unreleased build: iOS layer not yet compiled on device)

- `SonarHeadTracker`: head yaw (and experimental pitch) from inaudible tones played
  through the glasses' speakers and heard by the iPhone mic. Plays alongside other
  audio (mixable session), automatic tone level, interruption and route handling.
- `AirPodsHeadTracker`: same `HeadPoseSource` API using AirPods head tracking.
- Jitter control: SNR-weighted Kalman with outlier gating, adaptive measurement
  noise, One-Euro filter, optional stillness lock. Presets: `.responsive`, default,
  `.steady`, `.relaxed`, `.off`.
- `SonarPoseCore`: platform-independent DSP with 15 unit tests on simulated signals.
- Demo app: tuning UI and a 3DoF virtual screen.
