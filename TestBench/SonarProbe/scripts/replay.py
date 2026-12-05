#!/usr/bin/env python3
"""Replay tracker variants offline from a run's per-tone columns.

Needs a run recorded with left_tones_mm / right_tones_mm columns (each tone's
ungated, uncorrected displacement since zero) and *_tones_dbfs.

Usage: python3 scripts/replay.py runs/<run-folder>

For each variant it prints:
  centre sd  - spread of L-R across 'centre'/'still' holds after the first turn
               (lower = less drift)
  nod shift  - mean |L-R change| from the hold before each nod to the nod hold
               (lower = pitch leaks less into yaw)
  left/right - mean (and sd) of turn holds relative to the preceding centre
"""
import csv
import math
import statistics as st
import sys

LAMBDA = {}  # filled per tone from frequency list in meta.txt


def load(d):
    rows = list(csv.DictReader(open(d + '/data.csv')))
    out = []
    for r in rows:
        if not r.get('left_tones_mm'):
            continue
        out.append({
            't': float(r['t_s']),
            'noise': float(r['noise_dbfs']),
            'Lmm': [float(x) for x in r['left_tones_mm'].split(';')],
            'Rmm': [float(x) for x in r['right_tones_mm'].split(';')],
            'Ldb': [float(x) for x in r['left_tones_dbfs'].split(';')],
            'Rdb': [float(x) for x in r['right_tones_dbfs'].split(';')],
            'diff_app': float(r['diff_mm']),
            'face': r.get('face_tracked') == '1',
            'yaw': float(r['face_yaw_deg']) if r.get('face_tracked') == '1' else None,
            'pitch': float(r['face_pitch_deg']) if r.get('face_tracked') == '1' else None,
        })
    ev = [(float(r['t_s']), r['event']) for r in csv.DictReader(open(d + '/events.csv'))]
    # ARKit camera axes are landscape-based. With the phone upright (face roll
    # near ±90°), the logged face pitch is really head yaw and vice versa.
    rolls = [float(r['face_roll_deg']) for r in rows if r.get('face_tracked') == '1']
    if rolls and abs(st.median(rolls)) > 45:
        sign = -1 if st.median(rolls) < 0 else 1
        for o in out:
            if o['face']:
                o['yaw'], o['pitch'] = sign * o['pitch'], o['yaw']
    tones = {}
    for line in open(d + '/meta.txt'):
        if line.startswith('tones:'):
            # tones: L 18000;18600;19200 / R 18300;18900;19500 Hz
            parts = line.split()
            tones['L'] = [float(x) for x in parts[2].split(';')]
            tones['R'] = [float(x) for x in parts[5].split(';')]
    return out, ev, tones


class Side:
    """Same idea as SideTracker in DSP.swift, with pluggable weighting."""

    def __init__(self, freqs, weighting, snap=True, min_snr=10.0, smooth=0.0):
        self.lam = [343.0 / f * 1000 for f in freqs]
        self.off = [0.0] * len(freqs)
        self.w_avg = [None] * len(freqs)
        self.weighting, self.snap, self.min_snr, self.smooth = weighting, snap, min_snr, smooth
        self.mm = 0.0

    def update(self, mm, db, noise):
        n = len(mm)
        vals = [mm[i] + self.off[i] for i in range(n)]
        snr = [db[i] - noise for i in range(n)]
        amp2 = [10 ** (db[i] / 10) for i in range(n)]
        raw = []
        for i in range(n):
            if snr[i] < self.min_snr:
                raw.append(0.0)
            elif self.weighting == 'amp2':
                raw.append(amp2[i])
            elif self.weighting in ('equal', 'median'):
                raw.append(1.0)
            elif self.weighting == 'amp':
                raw.append(math.sqrt(amp2[i]))
            else:
                raise ValueError(self.weighting)
        # Optional smoothing of the weights (EMA, coefficient per 10 ms block).
        w = []
        for i in range(n):
            if self.smooth > 0:
                self.w_avg[i] = raw[i] if self.w_avg[i] is None else self.w_avg[i] + (raw[i] - self.w_avg[i]) * self.smooth
                w.append(self.w_avg[i] if raw[i] > 0 else 0.0)
            else:
                w.append(raw[i])
        good = [i for i in range(n) if w[i] > 0]
        if not good:
            return self.mm
        if self.snap and len(good) >= 2:
            for i in range(n):
                others = [vals[j] for j in good if j != i]
                if not others:
                    continue
                ref = st.median(others)
                diff = vals[i] - ref
                if abs(diff) > 0.6 * self.lam[i]:
                    self.off[i] -= round(diff / self.lam[i]) * self.lam[i]
                    vals[i] = mm[i] + self.off[i]
        if self.weighting == 'median':
            self.mm = st.median(vals[i] for i in good)
        else:
            self.mm = sum(w[i] * vals[i] for i in good) / sum(w[i] for i in good)
        return self.mm


def variant(rows, tones, kind, **kw):
    if kind == 'naive-mid':
        iL, iR = len(tones['L']) // 2, len(tones['R']) // 2
        return [r['Lmm'][iL] - r['Rmm'][iR] for r in rows]
    if kind.startswith('pair'):
        _, iL, iR = kind.split(':')
        return [r['Lmm'][int(iL)] - r['Rmm'][int(iR)] for r in rows]
    if kind == 'app':
        return [r['diff_app'] for r in rows]
    L, R = Side(tones['L'], kind, **kw), Side(tones['R'], kind, **kw)
    return [L.update(r['Lmm'], r['Ldb'], r['noise']) - R.update(r['Rmm'], r['Rdb'], r['noise']) for r in rows]


def score(rows, ev, diff):
    z = [t for t, e in ev if e == 'zero'][0]
    steps = [(t, e) for t, e in ev if t >= z and e != 'zero']
    ends = [t for t, _ in steps[1:]] + [steps[-1][0] + 8]
    ts = [r['t'] for r in rows]
    holds = []
    for (t, e), t2 in zip(steps, ends):
        v = [d for tt, d in zip(ts, diff) if t2 - 3 <= tt < t2]
        if v:
            holds.append((e, st.median(v)))
    centres, lefts, rights, nods = [], [], [], []
    seen_turn = False
    prev_centre = None
    for e, v in holds:
        if e.startswith('head_left') or e.startswith('head_right'):
            seen_turn = True
            if prev_centre is not None:
                (lefts if 'left' in e else rights).append(v - prev_centre)
        elif e.startswith('nod'):
            if prev_centre is not None:
                nods.append(abs(v - prev_centre))
        elif e in ('head_centre', 'still'):
            if seen_turn:
                centres.append(v)
            prev_centre = v
    f = lambda xs: f"{st.mean(xs):+6.1f} (sd {st.pstdev(xs):4.1f})" if xs else "   n/a"
    return (st.pstdev(centres) if len(centres) > 1 else float('nan'),
            st.mean(nods) if nods else float('nan'), f(lefts), f(rights))


def solve3(A, b):
    # Gaussian elimination for a 3x3 system.
    M = [row[:] + [bb] for row, bb in zip(A, b)]
    for c in range(3):
        p = max(range(c, 3), key=lambda r: abs(M[r][c]))
        M[c], M[p] = M[p], M[c]
        for r in range(3):
            if r != c:
                f = M[r][c] / M[c][c]
                M[r] = [x - f * y for x, y in zip(M[r], M[c])]
    return [M[i][3] / M[i][i] for i in range(3)]


def truth_score(rows, ev, diff):
    """Fit diff = k*yaw + p*pitch + c over face-tracked rows after zero.
    Returns (k mm/deg, pitch leak deg-per-deg, rms error deg, max error deg)."""
    z = [t for t, e in ev if e == 'zero'][0]
    pts = [(r['yaw'], r['pitch'], d) for r, d in zip(rows, diff) if r['face'] and r['t'] >= z]
    if len(pts) < 100:
        return None
    A = [[0.0] * 3 for _ in range(3)]
    b = [0.0] * 3
    for y, p, d in pts:
        x = (y, p, 1.0)
        for i in range(3):
            b[i] += x[i] * d
            for j in range(3):
                A[i][j] += x[i] * x[j]
    k, pc, c = solve3(A, b)
    res = [(d - (k * y + pc * p + c)) / k for y, p, d in pts]
    rms = (sum(r * r for r in res) / len(res)) ** 0.5
    return k, pc / k, rms, max(abs(r) for r in res), len(pts) / len([r for r in rows if r['t'] >= z])


def main():
    d = sys.argv[1].rstrip('/')
    rows, ev, tones = load(d)
    variants = [
        ('naive middle tone (old method)', 'naive-mid', {}),
        ('as run on phone', 'app', {}),
        ('amp² weights', 'amp2', {}),
        ('amp² weights, smoothed 1 s', 'amp2', {'smooth': 0.01}),
        ('amp weights', 'amp', {}),
        ('equal weights', 'equal', {}),
        ('equal weights, SNR≥20', 'equal', {'min_snr': 20.0}),
        ('median of tones', 'median', {}),
        ('amp² weights, no snapping', 'amp2', {'snap': False}),
        ('equal, no snapping', 'equal', {'snap': False}),
        ('equal, SNR≥20, no snapping', 'equal', {'snap': False, 'min_snr': 20.0}),
        ('amp², SNR≥20, no snapping', 'amp2', {'snap': False, 'min_snr': 20.0}),
        ('median, no snapping', 'median', {'snap': False}),
    ]
    # Each tone on its own (ungated): which frequencies behave best?
    for side, other in (('L', 'R'), ('R', 'L')):
        pass
    for i in range(len(tones['L'])):
        variants.append((f"single pair L{tones['L'][i]/1000:.1f}/R{tones['R'][i]/1000:.1f}k", f'pair:{i}:{i}', {}))
    has_truth = any(r['face'] for r in rows)
    hdr = f"{'variant':34} {'centre sd':>9} {'nod shift':>9}   {'left turn (mm)':>18}   {'right turn (mm)':>18}"
    if has_truth:
        hdr += f"   {'mm/deg':>6} {'pitch leak':>10} {'RMS err':>8} {'max err':>8}"
    print(hdr)
    cover = None
    for name, kind, kw in variants:
        diff = variant(rows, tones, kind, **kw)
        c, n, l, r = score(rows, ev, diff)
        line = f"{name:34} {c:9.1f} {n:9.1f}   {l:>18}   {r:>18}"
        if has_truth:
            t = truth_score(rows, ev, diff)
            if t:
                k, leak, rms, mx, cover = t
                line += f"   {k:6.2f} {leak:10.2f} {rms:7.1f}° {mx:7.1f}°"
        print(line)
    if cover is not None:
        print(f"(face tracked in {cover * 100:.0f}% of rows after zero; errors are in degrees of head yaw)")


if __name__ == '__main__':
    main()
