"""Replay: freeze a tone while it is faded (> X dB below the strongest tone on
its side, or SNR < 10), re-anchor it to the other tones when it recovers.
Usage: python3 scripts/fade_replay.py runs/<run> [...]"""
import sys
sys.path.insert(0,'scripts'); import replay as R

class FadeSide:
    def __init__(s,n,X=15.0,min_snr=10.0):
        s.n=n; s.X=X; s.min_snr=min_snr
        s.off=[0.0]*n; s.faded=[False]*n; s.rel=[0.0]*n; s.mm=0.0; s.prev=None; s.events=0
    def update(s,mm,db,noise):
        vals=[mm[i]+s.off[i] for i in range(s.n)]
        top=max(db)
        bad=[db[i]<top-s.X or db[i]-noise<s.min_snr for i in range(s.n)]
        for i in range(s.n):
            others=[j for j in range(s.n) if j!=i and not bad[j] and not s.faded[j]]
            if bad[i] and not s.faded[i]:
                s.faded[i]=True; s.events+=1
                ref=s.prev if s.prev else vals
                o=[j for j in range(s.n) if j!=i and not s.faded[j]]
                s.rel[i]=ref[i]-(sum(ref[j] for j in o)/len(o)) if o else 0.0
            elif not bad[i] and s.faded[i]:
                if others:
                    g=sum(vals[j] for j in others)/len(others)
                    s.off[i]+=g+s.rel[i]-vals[i]; vals[i]=g+s.rel[i]
                s.faded[i]=False
        good=[i for i in range(s.n) if not s.faded[i]]
        if good: s.mm=sum(vals[i] for i in good)/len(good)
        s.prev=vals
        return s.mm

def main():
  for d in sys.argv[1:]:
      rows,ev,tones=R.load(d)
      base=R.variant(rows,tones,'equal',snap=False)
      t=R.truth_score(rows,ev,base); out=[f"app: {t[2]:.1f}° (max {t[3]:.0f})"]
      for X in (10,15,20,25):
          L,Rr=FadeSide(3,X),FadeSide(3,X)
          diff=[L.update(r['Lmm'],r['Ldb'],r['noise'])-Rr.update(r['Rmm'],r['Rdb'],r['noise']) for r in rows]
          t=R.truth_score(rows,ev,diff); out.append(f"X={X}: {t[2]:.1f}° (max {t[3]:.0f}, k {t[0]:.2f}, fades {L.events+Rr.events})")
      print(d.split('/')[-1][9:]); print('   '+'\n   '.join(out))

if __name__ == '__main__':
    main()
