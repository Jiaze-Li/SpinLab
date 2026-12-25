
import collections, glob, os, re, subprocess, sys, time
sys.path.insert(0, "scripts")
import run_tests_in_parallel as R
per, xc = R.listed_tests({"ControlsContractGuardTests"})
prog = R.test_programs()
import shutil; shutil.rmtree("explogs", ignore_errors=True); os.makedirs("explogs", exist_ok=True)
FOLDER = os.path.abspath("explogs/records")
def go(tag, types, n, **env):
    cmd = R.chunk_commands(types, xc, prog)[-1]
    e = dict(os.environ, SPINLAB_TEST_FAILURES=f"{FOLDER}/{tag}", SPINLAB_WATCHDOG_KEEP_ARTIFACTS="1", SPINLAB_WATCHDOG_ARTIFACT_DIR=os.path.abspath(f"explogs/art-{tag}"), **env)
    ps = [subprocess.Popen([sys.executable, "scripts/swift_test_watchdog.py", "--", *cmd], env=e, stdout=open(f"explogs/{tag}-{i}.log", "w"), stderr=subprocess.STDOUT) for i in range(n)]
    return [p.wait() for p in ps]
def show(tag, most=1):
    for f in sorted(glob.glob(f"{FOLDER}/{tag}/*.txt"))[:most]: print(open(f).read(), flush=True)
def notes(tag):
    c = collections.Counter(); top = collections.defaultdict(list)
    for f in glob.glob(f"explogs/art-{tag}/*/notes.tsv"):
        for line in open(f):
            r = line.rstrip("\n").split("\t", 4)
            c[r[2]] += 1
            if r[2] in ("queue", "tasks", "main", "paused", "slept") and not r[4].startswith("waiting"): top[r[2]].append(float(r[4].split()[1]))
            elif r[2] in ("misread", "late", "moved", "redrawn", "still", "screen", "screen-changed", "slept") and c[r[2]] <= 6: print("   ", r[2:], flush=True)
    print("   [NOTES]", tag, dict(c), {k: sorted(v)[-6:] for k, v in top.items()}, flush=True)
for step in os.environ["EXP"].split():
    t = time.time()
    if step == "queue": print("[EXP] queue", go("queue", ["ExpOldQueueTests"], 1, EXP_FILL="30"), flush=True); show("queue"); notes("queue"); os.system("grep -c . explogs/queue-0.log; tail -5 explogs/queue-0.log")
    if step == "late": print("[EXP] late", go("late", ["ExpLateTests"], 1), flush=True); show("late", 3); os.system("tail -5 explogs/late-0.log")
    if step == "tasks": print("[EXP] tasks", go("tasks", ["ExpTaskPoolTests"], 1), flush=True); show("tasks"); notes("tasks")
    if step == "taller": print("[EXP] taller", go("taller", ["ControlsSurfaceWorkflowTests"], 1, EXP_TALLER="1"), flush=True); show("taller"); notes("taller")
    if step == "layout":
        hogs = [subprocess.Popen(["nice", "-n", "10", sys.executable, "-c", "while True: pass"]) for _ in range(4)]
        bad = 0; runs = 0
        while bad == 0 and time.time() - t < float(os.environ.get("EXP_SEC", "600")):
            codes = go("layout", ["ControlsSurfaceWorkflowTests"], 6, EXP_NO_REBUILD="1"); runs += 6; bad += sum(map(bool, codes))
        for h in hogs: h.kill()
        print("[EXP] layout", runs, "runs", bad, "failed", flush=True); show("layout", 3); notes("layout")
    if step == "all":
        for mode in ("on", "off"):
            e = dict(os.environ, SPINLAB_TEST_WORKERS=os.environ.get("SPINLAB_TEST_WORKERS", "4"))
            if mode == "off": e["EXP_NOTES_OFF"] = "1"
            else: e.update(SPINLAB_WATCHDOG_KEEP_ARTIFACTS="1", SPINLAB_WATCHDOG_ARTIFACT_DIR=os.path.abspath("explogs/art-all"))
            s = time.time(); r = subprocess.run([sys.executable, "scripts/run_tests_in_parallel.py", "--skip", "ControlsContractGuardTests", "--skip", "ExpLateTests", "--skip", "ExpTaskPoolTests", "--skip", "ExpOldQueueTests"], env=e, capture_output=True, text=True)
            print(f"[EXP] all notes {mode}: exit {r.returncode}, {time.time()-s:.0f}s, load {os.getloadavg()[0]:.0f}", flush=True)
            print("\n".join(l for l in r.stdout.splitlines() if "✘" in l or "record:" in l or "ran" in l or "chunk" in l)[:9000], flush=True)
        notes("all")
    print(f"[EXP] {step} took {time.time()-t:.0f}s", flush=True)
if os.environ["EXP"].strip() == "pytests":
    d = os.path.abspath("explogs/clean")
    subprocess.run(["git", "worktree", "prune"]); subprocess.run(["git", "worktree", "add", "--force", "--detach", d, "d7a1267cd2862ba98c6ddf67610e54102e7dd652"], check=True, stdout=subprocess.DEVNULL)
    r = subprocess.run([sys.executable, "-m", "pytest", "-q", "-rs", "scripts/tests/test_swift_test_watchdog.py", "scripts/tests/test_test_failure_record.py", "scripts/tests/test_run_tests_in_parallel.py"], cwd=d)
    subprocess.run(["git", "worktree", "remove", "--force", d]); sys.exit(r.returncode)
