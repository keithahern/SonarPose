#!/usr/bin/env python3
"""Score a calibrate run (recorded with -face 1) against ARKit face tracking.

Usage: python3 scripts/calcheck.py runs/<run-folder>

Compares the app's calibrated sonar_yaw_deg with the face-tracked head yaw:
  - at each calibration capture (should be 0 / -20 / 0 / +20 / 0 if the user
    lined the object up with the markers exactly)
  - over the free-looking check phase after calibration: error in degrees.
Face yaw sign is flipped if needed so that positive = turned left, matching
the sonar.
"""
import csv
import statistics as st
import sys

d = sys.argv[1].rstrip('/')
rows = list(csv.DictReader(open(d + '/data.csv')))
ev = [(float(r['t_s']), r['event']) for r in csv.DictReader(open(d + '/events.csv'))]

# ARKit axes are landscape-based: with the phone upright (roll ~ ±90°) the
# logged face pitch is really head yaw.
tracked = [r for r in rows if r.get('face_tracked') == '1']
rolls = [float(r['face_roll_deg']) for r in tracked]
swap = rolls and abs(st.median(rolls)) > 45


def face_yaw(r):
    if r.get('face_tracked') != '1':
        return None
    return float(r['face_pitch_deg']) if swap else float(r['face_yaw_deg'])


def window(t0, t1, f):
    return [v for r in rows if t0 <= float(r['t_s']) < t1 and (v := f(r)) is not None]


caps = [(t, e) for t, e in ev if e.startswith('cal_cap')]
print(f"face tracked in {len(tracked) / max(1, len(rows)) * 100:.0f}% of rows; axis swap: {bool(swap)}")
print("\ncapture           L-R mm   face yaw (raw)")
facecaps = []
for t, e in caps:
    diff = window(t - 1.5, t, lambda r: float(r['diff_mm']))
    fy = window(t - 1.5, t, face_yaw)
    fyv = st.median(fy) if fy else float('nan')
    facecaps.append(fyv)
    print(f"{e:16} {st.median(diff):7.1f}   {fyv:7.1f}")

# Sign: the right-turn capture should be negative.
sign = 1
if len(facecaps) >= 2 and facecaps[1] == facecaps[1]:
    sign = -1 if facecaps[1] - facecaps[0] > 0 else 1
print(f"(face sign {'flipped' if sign < 0 else 'kept'} so left = positive)")
if len(facecaps) == 5:
    c = facecaps[0]
    print("actual turn angles from face tracking: right {:+.1f}°, left {:+.1f}° (target ∓20°)".format(
        sign * (facecaps[1] - (facecaps[0] + facecaps[2]) / 2),
        sign * (facecaps[3] - (facecaps[2] + facecaps[4]) / 2)))

cal = [e for _, e in ev if e.startswith('calibrated')]
print("\n" + (cal[0] if cal else "no calibration event"))

t_cal = next((t for t, e in caps if e == 'cal_cap_centre3'), None)
t_end = next((t for t, e in ev if e == 'end'), None)
if t_cal and t_end:
    pts = [(float(r['sonar_yaw_deg']), sign * face_yaw(r)) for r in rows
           if t_cal + 0.5 <= float(r['t_s']) < t_end and r.get('sonar_yaw_deg')
           and face_yaw(r) is not None]
    if len(pts) > 50:
        # Face yaw is relative to the zero at the start; re-centre it on the
        # last calibration capture so both share the same "straight ahead".
        f0 = sign * facecaps[-1]
        err = [s - (f - f0) for s, f in pts]
        rms = (sum(e * e for e in err) / len(err)) ** 0.5
        span = max(f for _, f in pts) - min(f for _, f in pts)
        print(f"\ncheck phase: {len(pts)} rows, face yaw span {span:.0f}°")
        print(f"sonar vs face: mean error {st.mean(err):+.1f}°, RMS {rms:.1f}°, max {max(map(abs, err)):.1f}°")
        print("\n  t     face   sonar")
        for i in range(0, len(pts), max(1, len(pts) // 25)):
            s, f = pts[i]
            print(f"  {i:4d} {f - f0:6.1f} {s:6.1f}")
    else:
        print("check phase: not enough rows with both sonar and face yaw")
