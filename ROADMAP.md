# Roadmap

Improvements to the SDK itself, most useful first. Each comes from something seen in on-device
testing with VITURE Pro 2 glasses (the SonarProbe test bench, `TestBench/SonarProbe`).

## 1. Recording and replay, with real-data tests

**Status:** recording, replay and the `sonarpose-replay` scoring tool are built (2026-12-06), and the
demo has a Record button (AirPods as the reference when connected). Its first use found and fixed a
bug (a cough mid-turn left an offset). Still to do: record real fixtures on the glasses and add them as
tests.

**Why:** every bug found on device was one the simulated signals didn't show. Real recordings as
test fixtures would stop changes from quietly making tracking worse, and let 2–7 be judged on data.

- An API that records raw mic audio (and the poses and diagnostics) to a file, and a replay that feeds
  a recording back through `SonarPoseProcessor`.
- A handful of real recordings as fixtures (still head, turns, cough, low volume) with a reference
  (face tracking, later AirPods), and tests that score jitter, drift and turn error against it.

## 2. A drift-free reading from loudness

**Status:** tried offline on the SonarProbe recordings (face tracking as the reference),
2026-12-06. Loudness difference follows yaw in every run (R² 0.6–0.8, about 0.3–0.5 dB per degree)
and holds up where phase failed. Used to pull phase back over 8–15 s, it cut drift-heavy runs a lot
(19° → 12° and 17° → 6–7° RMS) but cost 1–2° on runs that were already good; mean 15° → 12°. The
face reference is itself noisy at large angles, so tune this against AirPods recordings (#1) before
building it in.

**Why:** phase is precise but only measures change, so it drifts and can come back 5–17° off after
large look-aways (~50°).

- How loud each speaker is at the mic also changes with head angle. Coarse, but it has no memory,
  so it can't drift. Use it to slowly pull the phase estimate back (a complementary filter).
- Heavier alternative: short chirps that time the distance to each speaker.

## 3. A better calibration model

**Status:** tried offline, 2026-12-06. Within ±15–20° a straight line is fine (curved fits gain
≤ 0.4°). Over ±45° a cubic fit gains 1–2.6°, but that's where face tracking is least reliable, and
the left/right difference isn't consistent between runs. Revisit with AirPods recordings.

**Why:** at the "20°" calibration markers, real turns were ~16°. Path difference isn't a straight
multiple of angle, so large turns go wrong.

- Calibrate at several angles and fit a head-geometry model.
- SonarProbe's guided, marker-based calibration as an SDK component.

## 4. Choosing tones automatically, and coaching on signal

- At start-up, a quick sweep to measure these glasses' frequency response; pick the best tones and
  avoid frequencies with room noise. Other glasses models will need this.
- Signal quality reported with an action ("turn the glasses volume up"): iOS misreports that
  route's volume, and volume was the biggest factor in jitter (~1° loud vs 7.6° quiet).

## 5. Correcting for phone movement

A phone in a pocket or on the chest moves, and sonar sees that as head movement. The phone's own
motion sensors (CoreMotion) can measure it so it can be subtracted. Needed before pocket use works.

## 6. More than one iPhone mic

iPhones can record stereo from two mics. Two listening points give triangulation: better echo
rejection, a cross-check on yaw, possibly real pitch.

## 7. Combining with AirPods

A `FusedHeadTracker`: AirPods' motion sensors for smooth short-term movement, sonar to remove their
drift; run on AirPods alone while sonar is lost. First check that AirPods motion works while sound
plays from the glasses. (Drift's roadmap section 4 covers the app side.)

## 8. Polish

- Measure CPU and battery use.
- Detect app audio that has energy in the tone bands.
- Fade tones in and out so they never click.
- DocC documentation; Swift 6 concurrency.
- Frequency-response profiles for other glasses (XREAL, Rokid).
- Ports: the core is plain Swift (macOS already runs the tests); Android.

## Low priority: Apple Watch

Ideas from 2026-12-06. Unclear that any of them improve sonar head tracking, so they're parked.

### Most promising: a hand-driven pointer, with pinch to tap (perhaps its own SDK)

Not head tracking, so it may belong in a separate SDK that sits alongside SonarPose.
- **Pointer:** the wrist's direction as a ray in the glasses' view, like a basic VR controller.
  Up/down and tilt come from the Watch's motion sensors against gravity. Yaw drifts, so recentre
  the Watch and the head tracker together, pointing at the same spot ahead.
- **Tap:** thumb-and-finger touch as a UI click. Options:
  - watchOS's own double tap (Series 9 / Ultra 2 and later) only activates a button in the
    Watch app's UI (`handGestureShortcut`), so the Watch app must be open with its screen on.
  - A custom pinch detector on the Watch's accelerometer and gyro (a small Core ML model), as
    AssistiveTouch does. Works on more models and without the system gesture, but needs training data.
- **Latency:** Watch-to-phone messages (WatchConnectivity) typically take ~50–200 ms. Fine for
  selecting things; check whether the pointer feels sluggish.

### Watch strapped to the head as a test reference

A small Watch app logs motion at up to 100 Hz; the log is matched to a sonar recording afterwards
(a "watch" reference source in the #1 format). Like the AirPods reference, but it never touches the
phone's audio route. Test-only.

### Watch as a sound source or listener: probably not possible

- Watch mic hearing the glasses' tones (hand position relative to the head): the mic likely records
  at 16 kHz, too low for 17–19.5 kHz tones.
- Watch speaker playing tones for the phone: unlikely to reproduce 17–19.5 kHz, watchOS limits
  speaker playback, and it would track the wrist, not the head.
- Worth a 10-minute test each before ruling them out.

Related, not Watch: if iOS exposes the glasses' own microphones over USB, a tone from the phone's
speaker heard by the glasses would measure head-to-phone distance directly (better pitch, clock
drift correction). Check next time the glasses are plugged in.
