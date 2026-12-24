import glob
def load(n): return [subprocess.Popen(["nice", "-n", "10", sys.executable, "-c", "while True: pass"]) for _ in range(n)]
def count(tag):
    ts = [open(f, errors="replace").read() for f in glob.glob(f"explogs/{tag}-*.log")]
    c = collections.Counter(m for t in ts for m in re.findall(r"\[MISREAD\] (\S+)", t))
    print(f"  [COUNT] {tag}: processes {len(ts)}, that ran the test {sum('share one Plot layout' in t and 'Test run with 1 test' in t for t in ts)}, with a misread surface {sum('[MISREAD]' in t for t in ts)}, misread surfaces {dict(c)}, most in one process {max(t.count('[MISREAD]') for t in ts)}", flush=True)
ps = load(12)
try:
    run_many("before", W, {"EXP_NOFIX": "1", "ONLY": "1"}, 6, 16); count("before")
    run_many("after", W, {"ONLY": "1"}, 6, 40); count("after")
finally:
    for p in ps: p.kill()
