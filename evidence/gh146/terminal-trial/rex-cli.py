import subprocess, time, statistics, json, sys
import os
SES=os.environ["TRIAL_SESSION"]; BLK=os.environ["TRIAL_BLOCK"]
def rex(*a):
    t=time.perf_counter(); r=subprocess.run(["rex",*a],capture_output=True,text=True); return (time.perf_counter()-t)*1000, r
def stats(x):
    x=sorted(x); return {"n":len(x),"median_ms":round(statistics.median(x),1),"p95_ms":round(x[int(len(x)*0.95)-1],1),"min_ms":round(x[0],1),"max_ms":round(x[-1],1)}
out={}
out["capture"]=stats([rex("capture","-s",SES,"-b",BLK,"--trim")[0] for _ in range(30)])
out["capture_vt"]=stats([rex("capture","-s",SES,"-b",BLK,"--trim","--format=vt")[0] for _ in range(30)])
out["client_ls"]=stats([rex("client","ls","--json")[0] for _ in range(20)])
out["block_focus"]=stats([rex("block","focus","-s",SES,BLK)[0] for _ in range(20)])
out["window_ls"]=stats([rex("window","ls","-s",SES,"--json")[0] for _ in range(20)])
send=[]; seen=[]
for i in range(20):
    m="k%02dz"%i
    t=time.perf_counter(); d,_=rex("send","-s",SES,"-b",BLK,"--",m); send.append(d)
    while True:
        _,r=rex("capture","-s",SES,"-b",BLK,"--trim")
        if m in r.stdout: break
        if time.perf_counter()-t>5: break
    seen.append((time.perf_counter()-t)*1000)
out["send_text"]=stats(send); out["send_then_seen_in_capture"]=stats(seen)
out["send_key"]=stats([rex("send-key","-s",SES,"-b",BLK,"ctrl+u" if i%2==0 else "escape")[0] for i in range(20)])
json.dump(out,open("rexcli.json","w"),indent=1); print(json.dumps(out,indent=1))
