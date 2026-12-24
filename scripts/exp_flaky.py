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
    bad = collections.Counter(); late = settles = stale = 0; msgs = []
    for f, code in out:
        text = open(f, errors="replace").read()
        for m in re.finditer(r'✘ Test "([^"]+)" failed after', text): bad[m.group(1)[:80]] += 1
        settles += len(re.findall(r"\[SETTLE(?:-LATE)?\]", text))
        l = re.findall(r"\[SETTLE-LATE\].*", text); late += len(l); msgs += l
        if "✘" in text: msgs += [x[:700] for x in re.findall(r"✘ Test .*recorded an issue.*(?:\n(?![✘✔◇]).*){0,3}", text)[:6]]
    print(f"[EXP] {tag}: {len(out)} runs, {sum(1 for _, c in out if c)} failed, {time.time()-t0:.0f}s, load {os.getloadavg()[0]:.0f}; settles watched {settles}, late {late}; failing tests {dict(bad)}", flush=True)
    for m in msgs[:25]: print("    ", m, flush=True)
C = ["ControlsSurfaceWorkflowTests", "ControlsSurfaceLayoutTests", "HeatmapSharedRowsLayoutTests", "AFMSpecificLayoutTests"]
W = ["ControlsSurfaceWorkflowTests"]
F = ["ResearchFigureOriginTests"]
exec(open(PLAN).read())
