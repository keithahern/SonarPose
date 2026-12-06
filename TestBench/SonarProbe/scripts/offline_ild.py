import csv,sys,glob,math
import numpy as np
def load(r):
    rows=list(csv.DictReader(open(r+'/data.csv')))
    t=[];ild=[];dmm=[];fy=[];ok=[];lv=[];rv=[]
    for x in rows:
        try:
            L=[float(v) for v in x['left_tones_dbfs'].split(';')]; R=[float(v) for v in x['right_tones_dbfs'].split(';')]
        except: continue
        t.append(float(x['t_s'])); ild.append(np.mean(L)-np.mean(R)); dmm.append(float(x['diff_mm']))
        f=x['face_yaw_deg']; ro=x['face_roll_deg']
        if x['face_tracked']=='1' and f and ro:
            # Phone propped sideways (roll ~ -90): head yaw shows as face pitch.
            fy.append(-float(x['face_pitch_deg']) if abs(float(ro))>45 else float(f))
        else: fy.append(np.nan)
    return np.array(t),np.array(ild),np.array(dmm),np.array(fy)
def smooth(x,n):
    k=np.ones(n)/n; return np.convolve(x,k,mode='same')
def fit(x,y):
    m=~np.isnan(x)&~np.isnan(y)
    A=np.vstack([x[m],np.ones(m.sum())]).T
    c,res,_,_=np.linalg.lstsq(A,y[m],rcond=None)
    pred=A@c; r=y[m]-pred
    r2=1-np.var(r)/np.var(y[m])
    return c,r2,np.std(r),m,r
if __name__=="__main__":
    print(f"{'run':34s} {'ILD dB/deg':>10s} {'R2':>5s} {'resid°':>6s} | {'phase R2':>8s} {'resid°':>6s} {'drift°/min':>10s} | ILD resid first/second half")
    for r in sorted(glob.glob(sys.argv[1]+'/runs/2026120[5]*')):
        t,ild,dmm,fy=load(r)
        if np.isnan(fy).mean()>0.5: continue
        ilds=smooth(ild,30)   # 300 ms
        # face yaw as reference (x), predict from ILD: yaw = a*ild + b
        c,r2,sd,m,res=fit(ilds,fy)
        c2,r22,sd2,m2,res2=fit(dmm,fy)
        # phase drift: slope of residual over time
        tt=t[m2]; dr=np.polyfit(tt,res2,1)[0]*60
        h=len(res)//2
        print(f"{r.split('/')[-1][9:]:34s} {1/c[0] if c[0] else 0:10.3f} {r2:5.2f} {sd:6.2f} | {r22:8.2f} {sd2:6.2f} {dr:10.2f} | {np.mean(res[:h]):+.1f}/{np.mean(res[h:]):+.1f}")
