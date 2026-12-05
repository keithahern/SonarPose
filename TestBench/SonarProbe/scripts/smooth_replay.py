#!/usr/bin/env python3
"""Replay output smoothing on a run's sonar_yaw_deg; compare with ARKit.
Usage: python3 scripts/smooth_replay.py runs/<run> [...]
jitter = sd of high-passed signal (0.3 s), err = RMS vs face after removing
the mean offset, lag = best-fit delay vs face (ms)."""
import csv, math, statistics as st, sys
sys.path.insert(0, __file__.rsplit('/', 1)[0])
from jitter import hp


def ema(x, tau, dt=0.01):
    a = 1 - math.exp(-dt / tau); y = x[0]; out = []
    for v in x:
        y += a * (v - y); out.append(y)
    return out


def one_euro(x, mincut, beta, dcut=1.0, dt=0.01):
    """1€ filter: cutoff rises with speed, so still = smooth, moving = responsive."""
    def alpha(c): r = 2 * math.pi * c * dt; return r / (r + 1)
    y = x[0]; dx = 0.0; prev = x[0]; out = []
    for v in x:
        d = (v - prev) / dt; prev = v
        dx += alpha(dcut) * (d - dx)
        c = mincut + beta * abs(dx)
        y += alpha(c) * (v - y); out.append(y)
    return out


def score(s, f):
    off = st.mean(a - b for a, b in zip(s, f))
    err = (sum((a - b - off) ** 2 for a, b in zip(s, f)) / len(s)) ** 0.5
    best = min(range(0, 40), key=lambda k: sum((s[i] - f[i - k] - off) ** 2 for i in range(40, len(s), 5)))
    return st.pstdev(hp(s)), err, best * 10


for d in sys.argv[1:]:
    d = d.rstrip('/')
    rows = list(csv.DictReader(open(d + '/data.csv')))
    ev = [(float(r['t_s']), r['event']) for r in csv.DictReader(open(d + '/events.csv'))]
    t0 = next(t for t, e in ev if e == 'cal_cap_centre3')
    seg = [r for r in rows if float(r['t_s']) > t0 + 0.5 and r['sonar_yaw_deg'] and r['face_tracked'] == '1']
    s = [float(r['sonar_yaw_deg']) for r in seg]
    f0 = -float(seg[0]['face_pitch_deg'])
    f = [-float(r['face_pitch_deg']) - f0 for r in seg]
    # Pick the face sign that matches the sonar (it depends on how the phone is propped).
    if sum(a * b for a, b in zip(s, f)) < 0:
        f = [-v for v in f]
    print(d.split('/')[-1])
    print(f"   {'filter':28} jitter   err    lag")
    print("   {:28} {:5.2f}° {:5.1f}° {:4d} ms   (face jitter {:.2f}°)".format('none', *score(s, f), st.pstdev(hp(f))))
    for tau in (0.03, 0.06, 0.1, 0.2):
        print("   {:28} {:5.2f}° {:5.1f}° {:4d} ms".format(f'EMA τ={tau*1000:.0f} ms', *score(ema(s, tau), f)))
    for mc, b in ((0.5, 0.05), (1.0, 0.05), (0.5, 0.2), (1.0, 0.2), (0.3, 0.1)):
        print("   {:28} {:5.2f}° {:5.1f}° {:4d} ms".format(f'1€ min {mc} Hz, beta {b}', *score(one_euro(s, mc, b), f)))
