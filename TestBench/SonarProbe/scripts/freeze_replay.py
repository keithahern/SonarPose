#!/usr/bin/env python3
"""Replay: ramped weights + freeze each tone's unwrapping while it is below
the SNR gate; on recovery take the shortest (wrapped) step from its last good
phase. Phase mod lambda is recoverable from the ungated per-tone mm columns.
Usage: python3 scripts/freeze_replay.py runs/<run> [...]"""
import sys
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import replay as R
from ramp_replay import RampSide, jumps


def wrap(x, lam):
    return (x + lam / 2) % lam - lam / 2


class FreezeSide(RampSide):
    def __init__(s, freqs, **kw):
        super().__init__(len(freqs), **kw)
        s.lam = [343.0 / f * 1000 for f in freqs]
        s.val = None; s.last = None

    def update(s, mm, db, noise):
        if s.val is None:
            s.val = list(mm); s.last = list(mm)
        for i in range(s.n):
            snr = db[i] - noise
            if s.active[i] and snr < s.off: s.active[i] = False
            elif not s.active[i] and snr >= s.on: s.active[i] = True
            if s.active[i]:
                s.val[i] += wrap(mm[i] - s.last[i], s.lam[i])
                s.last[i] = mm[i]
            target = 1.0 if s.active[i] else 0.0
            s.w[i] += max(-s.ramp, min(s.ramp, target - s.w[i]))
        tw = sum(s.w)
        if tw > 1e-6: s.mm = sum(w * v for w, v in zip(s.w, s.val)) / tw
        return s.mm


def run(rows, tones, cls, **kw):
    if cls is RampSide:
        L, Rr = RampSide(len(tones['L']), **kw), RampSide(len(tones['R']), **kw)
    else:
        L, Rr = cls(tones['L'], **kw), cls(tones['R'], **kw)
    return [L.update(r['Lmm'], r['Ldb'], r['noise']) - Rr.update(r['Rmm'], r['Rdb'], r['noise']) for r in rows]


if __name__ == '__main__':
    print(f"{'run':24} {'ramp (app now)':>22} {'ramp+freeze 10/13':>22} {'ramp+freeze 15/18':>22}")
    for d in sys.argv[1:]:
        rows, ev, tones = R.load(d.rstrip('/'))
        cells = []
        for cls, kw in ((RampSide, {}), (FreezeSide, {}), (FreezeSide, {'off': 15.0, 'on': 18.0})):
            diff = run(rows, tones, cls, **kw)
            t = R.truth_score(rows, ev, diff)
            cells.append(f"{t[2]:5.1f}° (max {t[3]:3.0f}) j{jumps(rows, diff, t[0]):3.0f}")
        print(f"{d.rstrip('/').split('/')[-1][16:]:24} " + ' '.join(f"{c:>22}" for c in cells))


class BurstSide(RampSide):
    """Ramped weights; freeze every tone's unwrapping only during a noise burst
    (noise > its recent baseline + burst_db), e.g. a cough."""
    def __init__(s, freqs, burst_db=12.0, **kw):
        super().__init__(len(freqs), **kw)
        s.lam = [343.0 / f * 1000 for f in freqs]
        s.val = None; s.last = None; s.burst_db = burst_db
        s.base = None; s.frozen = 0

    def update(s, mm, db, noise, burst):
        if s.val is None:
            s.val = list(mm); s.last = list(mm)
        for i in range(s.n):
            snr = db[i] - noise
            if s.active[i] and snr < s.off: s.active[i] = False
            elif not s.active[i] and snr >= s.on: s.active[i] = True
            if not burst:
                s.val[i] += wrap(mm[i] - s.last[i], s.lam[i])
                s.last[i] = mm[i]
            target = 1.0 if s.active[i] and not burst else 0.0
            s.w[i] += max(-s.ramp, min(s.ramp, target - s.w[i]))
        if burst: s.frozen += 1
        tw = sum(s.w)
        if tw > 1e-6 and not burst: s.mm = sum(w * v for w, v in zip(s.w, s.val)) / tw
        return s.mm


class Burst:
    """Burst = median noise over the last 50 ms is burst_db above the median
    over the last 2 s. (Single-block noise readings swing by ~30 dB.)"""
    def __init__(s, burst_db=15.0, hold=10):
        from collections import deque
        s.short = deque(maxlen=5); s.long = deque(maxlen=200)
        s.burst_db = burst_db; s.hold = hold; s.left = 0

    def __call__(s, noise):
        import statistics as st
        s.short.append(noise)
        b = len(s.long) > 50 and st.median(s.short) > st.median(s.long) + s.burst_db
        if not b: s.long.append(noise)   # keep bursts out of the baseline
        if b: s.left = s.hold
        elif s.left > 0: s.left -= 1; b = True
        return b


def run_burst(rows, tones, burst_db=12.0):
    L, Rr, B = BurstSide(tones['L']), BurstSide(tones['R']), Burst(burst_db)
    out = []
    for r in rows:
        b = B(r['noise'])
        out.append(L.update(r['Lmm'], r['Ldb'], r['noise'], b) - Rr.update(r['Rmm'], r['Rdb'], r['noise'], b))
    return out, L.frozen
