"""TEMPORARY EXPERIMENT, never merged: where does the Swift suite spend its time? Modes in .exp-mode."""
import base64, collections, ctypes, gzip, importlib.util, json, os, re, resource, subprocess, sys, threading, time
from pathlib import Path
REPO = Path(__file__).resolve().parent.parent
os.chdir(REPO)
spec = importlib.util.spec_from_file_location("runner", REPO / "scripts/run_tests_in_parallel.py")
runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
libc.mach_host_self.restype = ctypes.c_uint
HOST = libc.mach_host_self()
def busy():
    a = (ctypes.c_uint * 4)(); n = ctypes.c_uint(4)
    libc.host_statistics(HOST, 3, a, ctypes.byref(n))
    return (a[0] + a[1] + a[3]) / 100.0   # user+system+nice seconds over all cores
def own(pid):
    b = (ctypes.c_uint64 * 40)()
    if libc.proc_pid_rusage(pid, 0, ctypes.byref(b)) != 0: return None
    return (b[2] + b[3])  # mach units
class TB(ctypes.Structure): _fields_ = [("n", ctypes.c_uint32), ("d", ctypes.c_uint32)]
tb = TB(); libc.mach_timebase_info(ctypes.byref(tb))
def say(*a): print("[exp]", *a, flush=True)
def dump(name, obj):
    s = base64.b64encode(gzip.compress(json.dumps(obj).encode())).decode()
    for i in range(0, len(s), 6000): print(f"@@{name}@@{s[i:i+6000]}", flush=True)
def cpu():
    r = resource.getrusage(resource.RUSAGE_CHILDREN); return r.ru_utime + r.ru_stime
P = runner.test_programs()
per_type, xct = runner.listed_tests({"ControlsContractGuardTests"})

def traced(cmd, tag):
    """One process; samples system-wide busy CPU and the process's own CPU every 0.1 s."""
    log = open(f"/tmp/{tag}.log", "w"); samples = []
    t0, b0, c0 = time.time(), busy(), cpu()
    p = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
    while p.poll() is None:
        o = own(p.pid)
        samples.append((round(time.time() - t0, 2), round(busy() - b0, 2), round((o or 0) * tb.n / tb.d / 1e9, 2)))
        time.sleep(0.1)
    say(tag, "exit", p.returncode, f"wall {time.time()-t0:.1f}s busy {busy()-b0:.1f} cpu(with children) {cpu()-c0:.1f}")
    return t0, samples

def events(path, t0):
    start, out = {}, []
    for line in open(path, errors="replace"):
        try: r = json.loads(line)
        except ValueError: continue
        pl = r.get("payload", {})
        if r.get("kind") != "event": continue
        k, tid, at = pl.get("kind"), pl.get("testID"), pl.get("instant", {}).get("since1970", 0) - t0
        if k == "testStarted": start[tid] = at
        elif k == "testEnded" and tid in start: out.append((tid, round(start[tid], 3), round(at, 3)))
    return out

def serial():
    st = sorted(t for t in per_type if t not in xct)
    regex = "^" + runner.MODULE + r"\."
    cmd = P["swift-testing"](regex) + ["--no-parallel", "--event-stream-output-path", "/tmp/ev.jsonl", "--event-stream-version", "0"]
    t0, s = traced(cmd, "serial")
    e = events("/tmp/ev.jsonl", t0); say("events", len(e)); dump("SERIAL", {"ev": e, "s": s[::2]})
    subprocess.run("grep -E '✘|Test run with' /tmp/serial.log | cut -c1-260 | head -30", shell=True)
    if xct:
        t0, s = traced(P["xctest"](",".join(f"{runner.MODULE}.{t}" for t in sorted(xct))), "xctest")
        x = re.findall(r"Test Case '-\[\w+\.(\w+) (\w+)\]' \w+ \(([\d.]+) seconds\)", open("/tmp/xctest.log", errors="replace").read())
        dump("XCTEST", x)

def only(types):
    for t in types.split("+"):
        if t not in per_type: say("ONLY missing", t); continue
        t0, c0 = time.time(), cpu()
        r = subprocess.run(P["swift-testing"]("^" + runner.MODULE + r"\." + t + "/"), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        say("ONLY", t, "exit", r.returncode, f"wall {time.time()-t0:.1f}s cpu {cpu()-c0:.1f}", (re.findall(r"Test run with .*", r.stdout) or ["?"])[0], *re.findall(r"✘ Test .* failed after.*", r.stdout)[:5], "| settle ok", r.stdout.count("SETTLE-OK"), "diff", r.stdout.count("SETTLE-DIFF"), re.findall(r"SETTLE-DIFF.*", r.stdout)[:3], re.findall(r"recorded an issue at (MobileResearch.*)", r.stdout)[:4])

def parallel(tag, workers, per_worker=3, env=None, bal=False):
    e = dict(os.environ, SPINLAB_TEST_WORKERS=str(workers), SPINLAB_KEEP_TEST_LOGS="1", SPINLAB_TEST_ALL_CHUNKS="1", **(env or {}))
    src = (REPO / "scripts/run_tests_in_parallel.py").read_text()
    f = REPO / "scripts/exp_runner.py"
    src = re.sub(r"CHUNKS_PER_WORKER = \d+", f"CHUNKS_PER_WORKER = {per_worker}", src)
    if bal:  # groups of equal measured seconds, in place of equal test counts
        a, b = src.index("def make_chunks"), src.index("def load_json")
        src = src[:a] + """def make_chunks(per_type, count):
    w = json.loads((REPO / ".exp/times.json").read_text()); chunks = [[] for _ in range(count)]; load = [0.0] * count
    for t in sorted(per_type, key=lambda t: (-w.get(t, 0.01 * per_type[t]), t)):
        i = min(range(count), key=lambda k: load[k]); chunks[i].append(t); load[i] += w.get(t, 0.01 * per_type[t])
    print("[tests] loads", [round(x) for x in load], flush=True)
    return [c for c in chunks if c]


""" + src[b:].replace("chunks = suspects + slowest_first(make_chunks(rest, count - len(suspects)), times)", "chunks = make_chunks(rest, count)")
    f.write_text(src)
    t0, b0 = time.time(), busy()
    r = subprocess.run([sys.executable, "-u", str(f), "--skip", "ControlsContractGuardTests"], env=e, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    say("PAR", tag, f"workers {workers} chunks/worker {per_worker}: exit {r.returncode} wall {time.time()-t0:.1f}s busy {busy()-b0:.1f}")
    for l in r.stdout.splitlines():
        if re.search(r"chunk \d+: exit|tests ran|tests in|✘ Test .* failed after", l): say("  ", l[:260])

mode = (REPO / ".exp-mode").read_text().split()
say("cores", os.cpu_count(), "load", os.getloadavg(), "types", len(per_type), "tests", sum(per_type.values()), "xctest types", len(xct), sum(per_type[t] for t in xct))
for m in mode:
    if m == "serial": serial()
    elif m.startswith("patch:") or m.startswith("undo:"):
        t = time.time()
        a = subprocess.run(["git", "apply", *(["-R"] if m[0] == "u" else []), m.split(":")[1]], capture_output=True, text=True); say("apply", m, a.returncode, a.stderr[:300])
        b = subprocess.run(["swift", "build", "--build-tests"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        say("rebuild", b.returncode, f"{time.time()-t:.0f}s", "" if b.returncode == 0 else "\n".join(l for l in b.stdout.splitlines() if "error:" in l)[:3000])
        if b.returncode: sys.exit(1)
        P = runner.test_programs(); per_type, xct = runner.listed_tests({"ControlsContractGuardTests"})
    elif m.startswith("par:"):
        _, w, c = m.split(":"); parallel(m, int(w), int(c))
    elif m.startswith("shared:"):  # the temporary folder shared, as before 12-23, in place of one per process
        os.makedirs("/tmp/shared-test-files", exist_ok=True)
        _, w, c = m.split(":"); parallel(m, int(w), int(c), env={"SPINLAB_TEST_FILES": "/tmp/shared-test-files"})
    elif m.startswith("only:"): only(m[5:])
    elif m.startswith("bal:"):
        _, w, c = m.split(":"); parallel(m, int(w), int(c), bal=True)
