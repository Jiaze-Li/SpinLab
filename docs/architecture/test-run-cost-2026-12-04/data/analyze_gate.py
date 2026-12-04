import re,glob,sys
L,S=sys.argv[1],sys.argv[2]
names={}
for f in glob.glob(S+"/Tests/**/*.swift",recursive=True):
    s=open(f).read()
    for m in re.finditer(r'@Suite\(\s*"([^"]+)"[^\n]*rulesGlobalState[^\n]*\)\s*\n(?:@\w+\s*\n)*\s*(?:final )?(?:struct|class|enum|actor) (\w+)',s):
        names[m[2]]=m[1]
def durs(n):
    d={}
    for l in open(f"{L}/{n}.log",errors="replace"):
        m=re.match(r'[✔✘] Suite "(.+?)" (?:passed|failed) after ([\d.]+)',l)
        if m:d[m[1]]=float(m[2])
    return d
gated={l.split("\t")[2].split("/")[0].split(".")[1] for l in open(L+"/gate.tsv") if l.count("\t")>=2}
d=durs("serial_test")
print("gated types",len(gated),"mapped",sum(g in names for g in gated))
print("serial sum of gated suites",round(sum(d.get(names.get(g,""),0) for g in gated),1))
print("unmapped",[g for g in gated if g not in names])
