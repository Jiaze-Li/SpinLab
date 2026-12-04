import re,sys,collections
L=sys.argv[1]
def rd(n): return open(f"{L}/{n}.log",errors="replace").read().splitlines()
for n in ["full_test_1","full_test_2"]:
    fl=[l for l in rd(n) if l.startswith("✘ Test \"")  and "recorded" in l]
    print(n,"issues",len(fl),"lease-related",sum(bool(re.search("lease|libraryChange",l,re.I)) for l in fl), "files",sorted({m.group(1) for l in fl for m in [re.search(r" at (\w+\.swift)",l)] if m}))
tests=[];suites=[]
for l in rd("serial_test"):
    m=re.match(r'[✔✘] (Test|Suite) (.+?) (?:passed|failed) after ([\d.]+) seconds',l)
    if m and not m[2].startswith("run with"):
        (tests if m[1]=="Test" else suites).append((float(m[3]),m[2]))
tests.sort(reverse=True);suites.sort(reverse=True)
tot=sum(t for t,_ in tests); print("serial tests",len(tests),"sum",round(tot,1))
for k in (10,20,50,100,200): print("top",k,round(sum(t for t,_ in tests[:k]),1))
print("over1s",sum(t>1 for t,_ in tests),round(sum(t for t,_ in tests if t>1),1))
for t,n in tests[:20]: print(t,n[:130])
print("--suites")
for t,n in suites[:25]: print(t,n[:110])
# gate
def sec(s):
    v=float(s.split()[0]); return v
w=[];h=[]
rows=[l.split("\t") for l in open(f"{L}/gate.tsv").read().splitlines() if l.count("\t")>=2]
for r in rows: w.append(sec(r[0]));h.append((sec(r[1]),r[2]))
print("gate cases",len(rows),"hold total",round(sum(x for x,_ in h),1),"max wait",round(max(w),1),"mean wait",round(sum(w)/len(w),1),"sample",rows[0][:2])
by=collections.defaultdict(float);c=collections.Counter()
for x,i in h:
    k=i.split("/")[0]+"/"+(i.split("/")[1] if "/" in i else ""); by[k]+=x;c[k]+=1
for k,v in sorted(by.items(),key=lambda a:-a[1])[:15]: print(round(v,1),c[k],k[:120])
hw=[l for l in rd("hotspot_build") if "took" in l and "limit" in l]
u={}
for l in hw:
    m=re.search(r"([^/\s]+\.swift:\d+):\d+: warning: (.*?) took (\d+)ms",l)
    if m: u[(m[1],m[2][:60])]=int(m[3])
print("--hot",len(u),"sum ms",sum(u.values()))
for k,v in sorted(u.items(),key=lambda a:-a[1])[:15]: print(v,k)
