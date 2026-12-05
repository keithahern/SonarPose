#!/usr/bin/env python3
"""Compare tone-combining / drift fixes on face-tracked runs.

Usage: python3 scripts/compare_fixes.py runs/<run> [...]

fit   = RMS error (deg) of a free linear fit of L-R to ARKit yaw over the run
check = calibrate runs only: scales from the run's own marker captures, then
        RMS error over the free-looking phase (what the user would see)
"""
import statistics as st
import sys
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import replay as R
from fade_replay import FadeSide


def good(mm, db, noise):
    v = [m for m, x in zip(mm, db) if x - noise >= 10]
    return v or mm


def mean(v): return sum(v) / len(v)


def drop(v, thr=9.0):
    if len(v) < 3: return mean(v)
    m = st.median(v)
    k = [x for x in v if abs(x - m) < thr]
    return mean(k or v)


def stateless(fn):
    def run(rows, tones):
        return [fn(good(r['Lmm'], r['Ldb'], r['noise'])) - fn(good(r['Rmm'], r['Rdb'], r['noise'])) for r in rows]
    return run


def fade(X):
    def run(rows, tones):
        L, Rr = FadeSide(len(tones['L']), X), FadeSide(len(tones['R']), X)
        return [L.update(r['Lmm'], r['Ldb'], r['noise']) - Rr.update(r['Rmm'], r['Rdb'], r['noise']) for r in rows]
    return run


VARIANTS = [('mean (app)', stateless(mean)), ('median', stateless(st.median)),
            ('drop >9 mm', stateless(drop))] + [(f'fade X={x}', fade(x)) for x in (15, 20, 25)]


def check(rows, ev, diff):
    caps = [t for t, e in ev if e.startswith('cal_cap')]
    if len(caps) != 5: return None
    te = [t for t, e in ev if e == 'end'][0]
    T = [r['t'] for r in rows]
    def cap(t, vals): return st.median([v for tt, v in zip(T, vals) if t - 1.5 <= tt < t and v is not None])
    c1, rr, c2, l, c3 = [cap(t, diff) for t in caps]
    kR = ((c1 + c2) / 2 - rr) / 20; kL = (l - (c2 + c3) / 2) / 20
    face = [r['yaw'] for r in rows]
    f = [cap(t, face) for t in caps]
    sign = -1 if f[1] - f[0] > 0 else 1
    err = []
    for r, d in zip(rows, diff):
        if not (caps[4] + 0.5 <= r['t'] < te) or r['yaw'] is None: continue
        x = d - c3; y = x / kL if x >= 0 else x / kR
        err.append(y - sign * (r['yaw'] - f[4]))
    return (sum(e * e for e in err) / len(err)) ** 0.5


def main():
    runs = sys.argv[1:]
    names = [r.rstrip('/').split('/')[-1][16:] for r in runs]
    print(f"{'variant':14}" + ''.join(f"{n[:16]:>18}" for n in names) + "   mean fit")
    for vname, fn in VARIANTS:
        line, fits = f"{vname:14}", []
        for d in runs:
            rows, ev, tones = R.load(d.rstrip('/'))
            diff = fn(rows, tones)
            fit = R.truth_score(rows, ev, diff)[2]; fits.append(fit)
            c = check(rows, ev, diff)
            line += f"{fit:7.1f}" + (f" ck {c:5.1f}" if c is not None else " " * 9) + "  "
        print(line + f" {mean(fits):6.1f}")


if __name__ == '__main__':
    main()
