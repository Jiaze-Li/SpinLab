import collections, os, re, subprocess, sys, time
sys.path.insert(0, "scripts")
import run_tests_in_parallel as R
PLAN = sys.argv[1]
per, xc = R.listed_tests({"ControlsContractGuardTests"})
prog = R.test_programs()
os.makedirs("explogs", exist_ok=True)
def chunk_with(name, count):
    return next(c for c in R.make_chunks(per, count) if name in c)
def load(n):
    return [subprocess.Popen([sys.executable, "-c", "while True: pass"]) for _ in range(n)]
def run_many(tag, types, env, parallel, rounds, nice=10):
    cmds = R.chunk_commands(types, xc, prog)[-1:]
    if "ONLY" in env: cmds = [[x if not x.startswith("^SpinLab") else "ControlsSurfaceWorkflowTests/cartesianPlotIdentity" for x in cmds[0]]]
    e = dict(os.environ, **env); out = []; t0 = time.time(); k = 0
    for r in range(rounds):
        ps = []
        for _ in range(parallel):
            f = f"explogs/{tag}-{k}.log"; k += 1
            ps.append((f, subprocess.Popen(["nice", "-n", str(nice), *cmds[0]], env=e, stdout=open(f, "w"), stderr=subprocess.STDOUT)))
        for f, p in ps:
            try: p.wait(420)
            except subprocess.TimeoutExpired: p.kill()
            out.append((f, p.returncode)); print(f"   {f} exit {p.returncode} at {time.time()-t0:.0f}s", flush=True)
    bad = collections.Counter(); late = settles = same = sub = 0; msgs = []; rd = []
    for f, code in out:
        text = open(f, errors="replace").read()
        for m in re.finditer(r'✘ Test "([^"]+)" failed after', text): bad[m.group(1)[:80]] += 1
        settles += len(re.findall(r"\[SETTLE(?:-LATE)?\]", text))
        l = re.findall(r"\[SETTLE-LATE\].*", text); late += len(l); msgs += l
        if "✘" in text: msgs += [x[:1500] for x in re.findall(r"✘ Test .*recorded an issue.*(?:\n(?![✘✔◇]).*){0,3}", text)[:6]]
        rd += re.findall(r"\[(?:RECHECK-DIFF|STATE)\].*", text); same += len(re.findall(r"\[RECHECK-SAME\]", text)); sub += len(re.findall(r"\[RECHECK-SUBPIXEL\]", text))
    print(f"   recheck: same {same}, subpixel {sub}, other lines:", flush=True)
    for x, n in collections.Counter(rd).most_common(30): print(f"     x{n} {x[:900]}", flush=True)
    print(f"[EXP] {tag}: {len(out)} runs, {sum(1 for _, c in out if c)} failed, {time.time()-t0:.0f}s, load {os.getloadavg()[0]:.0f}; settles watched {settles}, late {late}; failing tests {dict(bad)}", flush=True)
    tr = []
    for f, _ in out: tr += [(f, x) for x in re.findall(r"\[TREE\].*", open(f, errors="replace").read())]
    seen = set()
    for f, x in tr:
        key = x[:40] if "BAD" in x else "good"
        if key != "good" or key not in seen: print("  ", f, x[:9000], flush=True)
        seen.add(key)
    print(f"   trees: bad first {sum('BAD first' in x for _, x in tr)}", flush=True)
    for m in msgs[:25]: print("    ", m, flush=True)
C = ["ControlsSurfaceWorkflowTests", "ControlsSurfaceLayoutTests", "HeatmapSharedRowsLayoutTests", "AFMSpecificLayoutTests"]
W = ["ControlsSurfaceWorkflowTests"]
F = ["ResearchFigureOriginTests"]
exec(open(PLAN).read())
