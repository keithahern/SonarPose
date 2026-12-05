#!/usr/bin/env python3
"""Summarise a guided run: L-R and common during the last 3 s of each hold.
Usage: python3 scripts/analyze.py runs/<run-folder>"""
import csv, statistics as st, sys

d = sys.argv[1].rstrip('/')
rows = list(csv.DictReader(open(d + '/data.csv')))
for r in rows:
    for k in r:
        if k != 'event':
            r[k] = float(r[k])
ev = [(float(r['t_s']), r['event']) for r in csv.DictReader(open(d + '/events.csv'))]
z = [t for t, e in ev if e == 'zero'][0]
steps = [(t, e) for t, e in ev if t >= z and e != 'zero']
ends = [t for t, _ in steps[1:]] + [steps[-1][0] + 8]
print(f"{'cue':16} {'t':>6} {'L-R mm':>7} {'±':>5} {'common':>7} {'minL':>6} {'minR':>6} {'jumps':>5}")
for (t, e), t2 in zip(steps, ends):
    hold = [r for r in rows if t2 - 3 <= r['t_s'] < t2]
    win = [r for r in rows if t <= r['t_s'] < t2]
    if not hold:
        continue
    jumps = sum(1 for a, b in zip(win, win[1:])
                if abs(b['left_mm'] - a['left_mm']) > 2.5 or abs(b['right_mm'] - a['right_mm']) > 2.5)
    print(f"{e:16} {t - z:6.1f} {st.median(r['diff_mm'] for r in hold):7.1f} "
          f"{st.pstdev([r['diff_mm'] for r in hold]):5.1f} {st.median(r['common_mm'] for r in hold):7.1f} "
          f"{min(r['left_dbfs'] for r in win):6.1f} {min(r['right_dbfs'] for r in win):6.1f} {jumps:5d}")
