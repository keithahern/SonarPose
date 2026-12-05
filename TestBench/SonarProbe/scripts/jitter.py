#!/usr/bin/env python3
"""Jitter of the app's sonar_yaw_deg vs ARKit face yaw, after calibration.
Usage: python3 scripts/jitter.py runs/<run> [...]
jitter = sd of (signal - its own 0.3 s centred moving average), deg
steps  = 10 ms steps > 2 deg, per minute"""
import csv, statistics as st, sys


def hp(x, w=15):
    out = []
    for i in range(len(x)):
        a, b = max(0, i - w), min(len(x), i + w + 1)
        out.append(x[i] - sum(x[a:b]) / (b - a))
    return out


for d in sys.argv[1:]:
    d = d.rstrip('/')
    rows = list(csv.DictReader(open(d + '/data.csv')))
    ev = [(float(r['t_s']), r['event']) for r in csv.DictReader(open(d + '/events.csv'))]
    t0 = next(t for t, e in ev if e == 'cal_cap_centre3')
    seg = [r for r in rows if float(r['t_s']) > t0 + 0.5 and r['sonar_yaw_deg'] and r['face_tracked'] == '1']
    s = [float(r['sonar_yaw_deg']) for r in seg]
    f = [-float(r['face_pitch_deg']) for r in seg]
    mins = (float(seg[-1]['t_s']) - float(seg[0]['t_s'])) / 60
    steps = sum(abs(s[i] - s[i - 1]) > 2 for i in range(1, len(s))) / mins
    print(f"{d.split('/')[-1]}: sonar jitter {st.pstdev(hp(s)):.2f}°, face jitter {st.pstdev(hp(f)):.2f}°, "
          f"sonar steps>2°/min {steps:.0f}")
