#!/usr/bin/env python3
"""Replay: tone weights ramp in/out (with an SNR hysteresis gate) instead of
switching, to remove one-block jumps when a tone crosses the SNR threshold.
Usage: python3 scripts/ramp_replay.py runs/<run> [...]"""
import sys
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import replay as R


class RampSide:
    def __init__(s, n, on=13.0, off=10.0, ramp=0.05):
        s.n, s.on, s.off, s.ramp = n, on, off, ramp
        s.w = [0.0] * n; s.active = [False] * n; s.mm = 0.0

    def update(s, mm, db, noise):
        for i in range(s.n):
            snr = db[i] - noise
            if s.active[i] and snr < s.off: s.active[i] = False
            elif not s.active[i] and snr >= s.on: s.active[i] = True
            target = 1.0 if s.active[i] else 0.0
            s.w[i] += max(-s.ramp, min(s.ramp, target - s.w[i]))
        tw = sum(s.w)
        if tw > 1e-6: s.mm = sum(w * m for w, m in zip(s.w, mm)) / tw
        return s.mm


def run(rows, tones, **kw):
    L, Rr = RampSide(len(tones['L']), **kw), RampSide(len(tones['R']), **kw)
    return [L.update(r['Lmm'], r['Ldb'], r['noise']) - Rr.update(r['Rmm'], r['Rdb'], r['noise']) for r in rows]


def jumps(rows, diff, k=1.7, thr=3.0):
    """One-block steps in degrees bigger than thr, per minute."""
    n = sum(abs(diff[i] - diff[i - 1]) / k > thr for i in range(1, len(diff)))
    return n / ((rows[-1]['t'] - rows[0]['t']) / 60)


def main():
    for d in sys.argv[1:]:
        rows, ev, tones = R.load(d.rstrip('/'))
        out = []
        base = R.variant(rows, tones, 'equal', snap=False)
        t = R.truth_score(rows, ev, base)
        out.append(f"app: {t[2]:.1f}° jumps/min {jumps(rows, base, t[0]):.0f}")
        for ramp in (0.1, 0.05, 0.02):
            for on in (10.0, 13.0):
                diff = run(rows, tones, on=on, ramp=ramp)
                t = R.truth_score(rows, ev, diff)
                out.append(f"ramp {ramp} on {on:.0f}: {t[2]:.1f}° jumps/min {jumps(rows, diff, t[0]):.0f}")
        print(d.rstrip('/').split('/')[-1][16:] + '\n   ' + '\n   '.join(out))


if __name__ == '__main__':
    main()
