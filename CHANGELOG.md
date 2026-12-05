# Changelog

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
