import csv,sys,glob
import numpy as np
sys.path.insert(0, __import__("os").path.dirname(__file__))
from offline_ild import load, smooth
def events(r):
    ev={}
    for x in csv.DictReader(open(r+'/events.csv')):
        ev.setdefault(x['event'].split()[0],float(x['t_s']))
    return ev
def calfit(x,y,m):
    m=m&~np.isnan(x)&~np.isnan(y)
    return np.polyfit(x[m],y[m],1)
taus=[None,60,30,15,8,4]
print(f"{'run':30s} "+" ".join(f"{('phase' if t is None else f'tau{t}s'):>8s}" for t in taus)+"   (RMS error vs face after calibration, °; ILD alone last)")
tot={t:[] for t in taus}; tot['ild']=[]
for r in sorted(glob.glob(sys.argv[1]+'/runs/2026120[5]*')):
    t,ild,dmm,fy=load(r)
    if np.isnan(fy).mean()>0.5: continue
    ev=events(r)
    c0=ev.get('cal_look',t[0]); c1=ev.get('cal_cap_centre3',t[0]+30)
    cal=(t>=c0)&(t<=c1); post=t>c1
    ilds=smooth(ild,30)
    kp=calfit(dmm,fy,cal); ka=calfit(ilds,fy,cal)
    yp=np.polyval(kp,dmm); ya=np.polyval(ka,ilds)
    dt=np.median(np.diff(t))
    out=[]
    for tau in taus:
        if tau is None: y=yp
        else:
            y=np.empty_like(yp); y[0]=yp[0]; a=dt/tau
            for i in range(1,len(yp)):
                y[i]=y[i-1]+(yp[i]-yp[i-1]); y[i]+= (ya[i]-y[i])*a
        e=(y-fy)[post]; e=e[~np.isnan(e)]
        rms=np.sqrt(np.mean((e-np.median(e))**2)); out.append(rms); tot[tau].append(rms)
    e=(ya-fy)[post]; e=e[~np.isnan(e)]; ri=np.sqrt(np.mean((e-np.median(e))**2)); tot['ild'].append(ri)
    print(f"{r.split('/')[-1][9:]:30s} "+" ".join(f"{v:8.2f}" for v in out)+f"   {ri:6.2f}")
print(f"{'mean':30s} "+" ".join(f"{np.mean(tot[t]):8.2f}" for t in taus)+f"   {np.mean(tot['ild']):6.2f}")
