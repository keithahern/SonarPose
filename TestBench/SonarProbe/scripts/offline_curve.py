import sys,glob,numpy as np
sys.path.insert(0, __import__("os").path.dirname(__file__))
from offline_ild import load
from offline_fuse import events
print(f"{'run':30s} {'range°':>9s} {'linear':>7s} {'L/R slopes':>11s} {'cubic':>7s}   slope L, R (°/mm)   (RMS resid °, first 60 s after cal start)")
for r in sorted(glob.glob(sys.argv[1]+'/runs/2026120[5]*')):
    t,ild,dmm,fy=load(r)
    if np.isnan(fy).mean()>0.5: continue
    ev=events(r); c0=ev.get('cal_look',t[0])
    m=(t>=c0)&(t<c0+60)&~np.isnan(fy)
    x=dmm[m]; y=fy[m]
    def rms(p): return np.sqrt(np.mean((y-p)**2))
    lin=np.polyval(np.polyfit(x,y,1),x)
    cub=np.polyval(np.polyfit(x,y,3),x)
    x0=np.median(x); X=np.vstack([np.maximum(x-x0,0),np.minimum(x-x0,0),np.ones_like(x)]).T
    c=np.linalg.lstsq(X,y,rcond=None)[0]; pw=X@c
    print(f"{r.split('/')[-1][9:]:30s} {np.percentile(y,2):4.0f}..{np.percentile(y,98):<4.0f} {rms(lin):7.2f} {rms(pw):11.2f} {rms(cub):7.2f}   {c[0]:.2f}, {c[1]:.2f}")
