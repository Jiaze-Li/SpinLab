#!/usr/bin/env python3
"""Local, restartable acceptance queue for scripted GUI replay (Tart guest by default).

State lives on the Mac (SPINLAB_GUI_QUEUE_DIR, default ~/Library/Caches/spinlab-gui-queue), never on the
external disk, so enqueueing and checking work with the disk unplugged. A task binds a PR, an exact commit,
the flows to replay, input fingerprints (source, fixture+harness, environment) and the evidence produced by
the verifier. No daemon, no timer: every command runs once and exits.

  enqueue  --pr N --sha <sha|HEAD> [--flows all|every|a,b]   queue (supersedes older tasks of that PR)
  run      [--wait-busy SEC]                           one batch: one VM for every pending task
  check    --pr N --sha <sha|HEAD> [--flows ...]       exit 0 only with valid evidence (the deliver check)
  status   [--pr N]                                    JSON of all tasks
  retry    --id ID                                     failed -> pending (same commit only)
  unblock  --pr N --flows a,b --reason TEXT            lift a repeated-failure stop (controller only, recorded)
  busy                                                 exit 1 while a host full test run is active
  finalize --id ID --result-dir D --guest-prefix P     (called by the executor after each task)

Exit codes: 0 ok, 1 failed/invalid, 3 queued but not accepted (PENDING_ACCEPTANCE), 4 stopped (a flow of this
PR failed twice in a row at the same step: change the verification method or report it), 75 host busy, 77 refused. The executor (tart_batch.sh) is the only thing that starts a VM; see README.md.
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.realpath(os.path.join(HERE, "..", ".."))
VERIFY_REPLAY = os.path.join(HERE, "verify_replay.py")
ALL_FLOWS = ["area_smoke", "sample_gallery", "three_omega_batch_screening"]
# Flows a task may name with --flows; "all" stays the default three and "every" is this whole list (the checkup).
# A change that needs only one of these names it.
KNOWN_FLOWS = ALL_FLOWS + ["archive_folders_settings", "archive_folders_failure", "inbox_discard", "publish_page", "sample_history_warning",
                           "three_omega_sample_result"]
MAX_ATTEMPTS = 3

EXIT_PENDING = 3
EXIT_STOPPED = 4
EXIT_BUSY = 75
EXIT_TART_UNAVAILABLE = 76
EXIT_REFUSED = 77

SOURCE_PATHS = ["Sources", "Package.swift", "Package.resolved", "Resources"]
# Harness files that do not change what the GUI replay does (docs, offline tests, the queue itself).
HARNESS_EXCLUDE = {"README.md", "test_harness_offline.py", "gui_queue.py", "tart_batch.sh", "tart_guest_task.sh"}
FIXTURE_EXTRA_PATHS = ["docs/architecture/spinlab/rules"]
FIXTURE_TEST_RE = re.compile(r"(SampleGalleryTests|ThreeOmegaBatchOverviewTests|P5bResultProvenanceTests|P5bThreeOmegaStoreFlowTests)")
# Consecutive failures of one flow at the same step (across commits of a PR) that stop it.
STOP_AFTER_SAME_STEP_FAILURES = 2
RUN_LEVEL = "(run)"  # failures not tied to one flow (VM, bundle identity, ...): kept for diagnosis, never counted
DEFAULT_HEAVY_RE = r"(^|/)(swift-test|swiftpm-testing-helper|xctest|xcodebuild)( |$)|run_full_tests\.sh|swift test"


# ---------------------------------------------------------------- paths / state

def queue_dir():
    d = os.environ.get("SPINLAB_GUI_QUEUE_DIR") or os.path.expanduser("~/Library/Caches/spinlab-gui-queue")
    os.makedirs(os.path.join(d, "tasks"), exist_ok=True)
    os.makedirs(os.path.join(d, "evidence"), exist_ok=True)
    return d


def now_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


@contextlib.contextmanager
def locked(name="state.lock"):
    fd = os.open(os.path.join(queue_dir(), name), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def atomic_write(path, data):
    tmp = f"{path}.tmp{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, sort_keys=True, ensure_ascii=False)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def task_path(tid):
    return os.path.join(queue_dir(), "tasks", f"{tid}.json")


def load_task(tid):
    with open(task_path(tid), "r", encoding="utf-8") as f:
        return json.load(f)


def save_task(t):
    t["updated_at"] = now_iso()
    atomic_write(task_path(t["id"]), t)


def all_tasks():
    out = []
    d = os.path.join(queue_dir(), "tasks")
    for n in sorted(os.listdir(d)):
        if n.endswith(".json"):
            try:
                with open(os.path.join(d, n), "r", encoding="utf-8") as f:
                    out.append(json.load(f))
            except Exception:
                continue
    return sorted(out, key=lambda t: (t.get("created_at", ""), t["id"]))


def log_event(t, event, detail=""):
    t.setdefault("history", []).append({"at": now_iso(), "event": event, "detail": detail})


def load_config():
    p = os.path.join(queue_dir(), "config.json")
    if not os.path.isfile(p):
        return {}
    try:
        with open(p, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


# ---------------------------------------------------------------- git fingerprints

def git(repo, *args):
    p = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {p.stderr.strip()}")
    return p.stdout


def resolve_sha(repo, ref):
    return git(repo, "rev-parse", "--verify", f"{ref}^{{commit}}").strip()


def _tree_ids(repo, sha, paths):
    lines = []
    for p in paths:
        q = subprocess.run(["git", "-C", repo, "rev-parse", "--verify", "--quiet", f"{sha}:{p}"],
                           capture_output=True, text=True)
        lines.append(f"{p} {q.stdout.strip() or 'absent'}")
    return lines


def source_fp(repo, sha):
    """Everything compiled into the app."""
    return hashlib.sha256("\n".join(_tree_ids(repo, sha, SOURCE_PATHS)).encode()).hexdigest()


def fixture_fp(repo, sha):
    """Synthetic fixtures, flows and the replay harness (not docs, offline tests or this queue)."""
    lines = []
    for entry in git(repo, "ls-tree", "-r", sha, "--", "scripts/gui_validation").splitlines():
        meta, path = entry.split("\t", 1)
        if os.path.basename(path) in HARNESS_EXCLUDE or "tart_pilot" in path:
            continue
        lines.append(f"{path} {meta.split()[2]}")
    for entry in git(repo, "ls-tree", "-r", sha, "--", "Tests").splitlines():
        meta, path = entry.split("\t", 1)
        if FIXTURE_TEST_RE.search(path):
            lines.append(f"{path} {meta.split()[2]}")
    lines += _tree_ids(repo, sha, FIXTURE_EXTRA_PATHS)
    return hashlib.sha256("\n".join(sorted(lines)).encode()).hexdigest()


# ---------------------------------------------------------------- environment fingerprint

def _run_text(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return (p.stdout or p.stderr).strip()
    except Exception:
        return ""


def guest_image_id(cfg):
    """Identity of the guest master image; cached so check also works with the disk unplugged."""
    cache = os.path.join(queue_dir(), "env_current.json")
    home, master = cfg.get("home"), cfg.get("master_vm", "spinlab-master")
    vm = os.path.join(home or "/nonexistent", "vms", master)
    if os.path.isfile(os.path.join(vm, "config.json")) and os.path.isfile(os.path.join(vm, "disk.img")):
        with open(os.path.join(vm, "config.json"), "rb") as f:
            cfg_hash = hashlib.sha256(f.read()).hexdigest()
        st = os.stat(os.path.join(vm, "disk.img"))
        ident = hashlib.sha256(f"{cfg_hash} {st.st_size} {int(st.st_mtime)}".encode()).hexdigest()
        atomic_write(cache, {"guest_image": ident})
        return ident
    if os.path.isfile(cache):
        try:
            return json.load(open(cache, "r", encoding="utf-8")).get("guest_image")
        except Exception:
            return None
    return None


def current_env(cfg=None):
    cfg = cfg if cfg is not None else load_config()
    cua = os.environ.get("SPINLAB_GUI_QUEUE_CUA_VERSION") or _run_text(["cua-driver", "--version"])
    tart_bin = cfg.get("bin") or "tart"
    tart = os.environ.get("SPINLAB_GUI_QUEUE_TART_VERSION") or _run_text([tart_bin, "--version"])
    env = {"guest_image": guest_image_id(cfg), "cua_version": cua, "tart_version": tart}
    env["fingerprint"] = hashlib.sha256(json.dumps(env, sort_keys=True).encode()).hexdigest()
    return env


# ---------------------------------------------------------------- host load

def _process_tree(root_pid, table):
    kids = {}
    for pid, ppid, _ in table:
        kids.setdefault(ppid, []).append(pid)
    seen, stack = set(), [root_pid]
    while stack:
        p = stack.pop()
        if p in seen:
            continue
        seen.add(p)
        stack.extend(kids.get(p, []))
    return seen


def busy_reason():
    """Name of a heavy host job (full test run and the like) that is not part of this runner, or ''."""
    rx = re.compile(os.environ.get("SPINLAB_GUI_QUEUE_HEAVY_REGEX") or DEFAULT_HEAVY_RE)
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
    table = []
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            table.append((int(parts[0]), int(parts[1]), parts[2]))
    own = set()
    for key in ("SPINLAB_GUI_QUEUE_RUNNER_PID",):
        if os.environ.get(key, "").isdigit():
            own |= _process_tree(int(os.environ[key]), table)
    own.add(os.getpid())
    me = os.getpid()
    # never count this very command line or its shell wrapper
    for pid, ppid, cmd in table:
        if pid in own or pid == me or "gui_queue.py" in cmd:
            continue
        if rx.search(cmd):
            return f"pid {pid}: {cmd[:80]}"
    return ""


# ---------------------------------------------------------------- repeated-failure stop

def _verify_replay_module():
    import importlib.util
    spec = importlib.util.spec_from_file_location("spinlab_verify_replay", VERIFY_REPLAY)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


_WAIT_RE = re.compile(r"timeout waiting for ([^:]+)")


def _step_of(metrics_row):
    """The step a failed phase stopped at, from what the flow itself recorded (stable across script edits)."""
    reason = str(metrics_row.get("failure_reason") or "")
    hit = _WAIT_RE.search(reason)
    if hit:
        return f"waiting for {hit.group(1).strip()}"
    steps = (metrics_row.get("flow_metrics") or {}).get("steps") or []
    names = [s.get("name") for s in steps if isinstance(s, dict) and s.get("name")]
    return f"after step {names[-1]}" if names else "before the first recorded step"


def _normalize(text):
    return re.sub(r"\d+", "N", str(text))[:120]


def failed_steps(result_dir, guest_prefix, task_flows, report, task_failures):
    """({flow: "phase: step"}, {flow: why}) read from the run's own records.

    The first dict holds the steps where a flow itself failed; they count toward a stop. The second holds failures
    that say nothing about a flow's steps (the flow never started or left no result, or the run failed outside any
    flow: VM proof, bundle identity, ... under RUN_LEVEL); they are kept for diagnosis and never count.
    """
    out, not_counted = {}, {}
    try:
        vr = _verify_replay_module()
        manifest = json.load(open(os.path.join(result_dir, "work", "manifest.json"), "r", encoding="utf-8"))
        manifest = vr.remap_manifest_paths(manifest, [f"{guest_prefix}={os.path.join(result_dir, 'work')}"])
        specs = vr.FLOW_SPECS
    except Exception:
        manifest, specs = {}, {}
    report_failures = [str(f) for f in (report.get("failures") or [])]
    for flow in task_flows:
        frec = (manifest.get("flows") or {}).get(flow) if isinstance(manifest, dict) else None
        run_dir = frec.get("run_dir") if isinstance(frec, dict) else None
        if not run_dir or not os.path.isdir(run_dir):
            if frec is not None or any(f.startswith(f"flow {flow}") for f in report_failures):
                not_counted[flow] = "-: flow did not start"
            continue
        for phase in (specs.get(flow) or {}).get("phases", []):
            mp = os.path.join(run_dir, f"{phase}.metrics.jsonl")
            try:
                rows = [json.loads(ln) for ln in open(mp, "r", encoding="utf-8") if ln.strip()]
            except Exception:
                rows = []
            if not rows:
                not_counted[flow] = f"{phase}: no flow result"
                break
            if rows[-1].get("ok") is not True:
                out[flow] = f"{phase}: {_step_of(rows[-1])}"
                break
        if flow not in out and flow not in not_counted:
            mine = [f for f in report_failures if f.startswith(f"flow {flow}")]
            if mine:
                phase = mine[0][len(f"flow {flow}"):].lstrip("/").split(":", 1)[0] or "-"
                out[flow] = f"{phase}: evidence check"
    if not out:
        rest = [f for f in report_failures if not f.startswith("flow ")]
        rest += [f for f in task_failures if not f.startswith("verifier failed")]
        if rest:
            not_counted[RUN_LEVEL] = f"-: {_normalize(rest[0])}"
    return out, not_counted


def _unblocks_path():
    return os.path.join(queue_dir(), "unblocks.json")


def _load_unblocks():
    try:
        with open(_unblocks_path(), "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return []


def active_stops(pr, flows, tasks=None):
    """[(flow, step, [task ids])] for flows of `pr` whose last finished runs failed at the same step twice in a row.

    Runs are counted across commits (a new commit, a rewritten flow script or a retry does not reset the count);
    a run where the flow passed, or failed at another step, does. A run that says nothing about the flow's steps
    (it never started, or the run failed outside the flows) is skipped. Only `unblock` lifts a stop.
    """
    tasks = tasks if tasks is not None else all_tasks()
    lifted = {}
    for u in _load_unblocks():
        if u.get("pr") == pr:
            lifted[u["flow"]] = max(lifted.get(u["flow"], 0), u.get("at_ts", 0))
    runs = sorted((t for t in tasks if t["pr"] == pr and t.get("outcome")), key=lambda t: t["outcome"]["at_ts"])
    stops = []
    for flow in flows:
        seq = []
        for t in runs:
            if flow not in t["flows"] or t["outcome"]["at_ts"] <= lifted.get(flow, 0):
                continue
            steps = t["outcome"].get("failed_steps") or {}
            neutral = t["outcome"].get("not_counted") or {}
            if flow not in steps and (flow in neutral or RUN_LEVEL in neutral):
                continue
            seq.append((steps.get(flow), t["id"]))
        tail = seq[-STOP_AFTER_SAME_STEP_FAILURES:]
        if len(tail) == STOP_AFTER_SAME_STEP_FAILURES and tail[0][0] and all(k == tail[0][0] for k, _ in tail):
            stops.append((flow, tail[0][0], [tid for _, tid in tail]))
    return stops


def stop_message(pr, stops, tasks=None):
    by_id = {t["id"]: t for t in (tasks if tasks is not None else all_tasks())}
    parts = []
    for flow, step, ids in stops:
        diag = ", ".join(f"{i} ({by_id.get(i, {}).get('evidence_dir') or 'no evidence dir'})" for i in ids)
        parts.append(f"flow {flow} failed {len(ids)} times in a row at {step} [{diag}]")
    return (f"STOPPED: PR {pr}: " + "; ".join(parts) +
            ". Do not retry this step: change the verification method or report it (换验证方式或上报)."
            " A GUI operation that stays unverified must be listed as unverified in the PR."
            " Other flows can still be queued with --flows; lifting the stop is `unblock` (controller only).")


# ---------------------------------------------------------------- commands

def parse_flows(arg):
    if arg == "all":
        return list(ALL_FLOWS)
    if arg == "every":
        return list(KNOWN_FLOWS)
    flows = [f for f in arg.split(",") if f]
    if not flows or any(f not in KNOWN_FLOWS for f in flows):
        raise SystemExit(f"refuse: invalid --flows {arg!r}")
    return flows


def cmd_enqueue(a):
    repo = os.path.realpath(a.repo)
    sha = resolve_sha(repo, a.sha)
    flows = parse_flows(a.flows)
    sfp, ffp = source_fp(repo, sha), fixture_fp(repo, sha)
    env_now = current_env()
    with locked():
        tasks = all_tasks()

        def supersede_older():  # a newer commit makes older unfinished work worthless, also when evidence is reused
            for t in tasks:
                if t["pr"] == a.pr and t["sha"] != sha and t["status"] in ("pending", "running", "failed"):
                    t["status"] = "superseded"
                    t["superseded_by"] = sha
                    log_event(t, "superseded", f"newer commit {sha[:12]}")
                    save_task(t)
        for t in tasks:  # already accepted with valid evidence? (same rule as check; STALE evidence is re-queued)
            if t["pr"] == a.pr and passed_task_stale_reason(t, flows, sfp, ffp, env_now) is None:
                supersede_older()
                print(f"ACCEPTED id={t['id']} (evidence of the same inputs already valid)")
                return 0
        for t in tasks:
            if t["pr"] == a.pr and t["sha"] == sha and t["status"] in ("pending", "running") and t["flows"] == flows:
                print(f"PENDING_ACCEPTANCE id={t['id']} (already queued)")
                return EXIT_PENDING
        supersede_older()
        stops = active_stops(a.pr, flows, tasks)
        if stops:
            print(stop_message(a.pr, stops, tasks))
            return EXIT_STOPPED
        stamp = int(time.time())
        while os.path.exists(task_path(f"pr{a.pr}-{sha[:12]}-{stamp}")):
            stamp += 1  # re-enqueue within the same second as an older task of this commit
        tid = f"pr{a.pr}-{sha[:12]}-{stamp}"
        t = {"id": tid, "pr": a.pr, "sha": sha, "flows": flows, "status": "pending", "attempts": 0,
             "source_fp": sfp, "fixture_fp": ffp, "created_at": now_iso(), "history": []}
        log_event(t, "enqueued", "")
        save_task(t)
    print(f"PENDING_ACCEPTANCE id={tid}")
    return EXIT_PENDING


def _batch_path():
    return os.path.join(queue_dir(), "batch.json")


def _pid_alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError, TypeError):
        return False


def recover(executor_env):
    """After a crash/power loss/unplug: clean the leftover batch and put interrupted tasks back in line."""
    notes = []
    bp = _batch_path()
    if os.path.isfile(bp):
        try:
            b = json.load(open(bp, "r", encoding="utf-8"))
        except Exception:
            b = {}
        if not _pid_alive(b.get("runner_pid")):
            exe = os.environ.get("SPINLAB_GUI_QUEUE_EXECUTOR") or os.path.join(HERE, "tart_batch.sh")
            subprocess.run([exe, "cleanup", b.get("batch_id", "unknown")], env=executor_env, check=False)
            os.remove(bp)
            notes.append(f"cleaned leftover batch {b.get('batch_id')}")
        else:
            raise SystemExit("refuse: another queue runner is active")
    with locked():
        for t in all_tasks():
            if t["status"] == "running":
                if t["attempts"] >= MAX_ATTEMPTS:
                    t["status"] = "failed"
                    log_event(t, "failed", f"interrupted {t['attempts']} times")
                else:
                    t["status"] = "pending"
                    log_event(t, "recovered", f"interrupted during attempt {t['attempts']}; back in line")
                save_task(t)
                notes.append(f"recovered {t['id']}")
    return notes


def cmd_run(a):
    cfg = load_config()
    exe = os.environ.get("SPINLAB_GUI_QUEUE_EXECUTOR") or os.path.join(HERE, "tart_batch.sh")
    env = dict(os.environ)
    env.update({"SPINLAB_GUI_QUEUE_DIR": queue_dir(), "SPINLAB_GUI_QUEUE_RUNNER_PID": str(os.getpid()),
                "SPINLAB_GUI_QUEUE_PY": os.path.abspath(__file__)})
    for k, v in cfg.items():
        env[f"SPINLAB_TART_{k.upper()}"] = str(v)
    run_lock = os.open(os.path.join(queue_dir(), "run.lock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(run_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("another queue runner is active", file=sys.stderr)
        return EXIT_BUSY
    for note in recover(env):
        print(f"recover: {note}")
    with locked():  # a stopped flow is never replayed again, even by a task queued before the stop
        tasks = all_tasks()
        for t in tasks:
            stops = active_stops(t["pr"], t["flows"], tasks) if t["status"] == "pending" else []
            if stops:
                t["status"] = "stopped"
                log_event(t, "stopped", stop_message(t["pr"], stops, tasks))
                save_task(t)
                print(f"not run: {t['id']}: {stop_message(t['pr'], stops, tasks)}")
    pending = [t for t in all_tasks() if t["status"] == "pending"]
    if not pending:
        print("nothing pending")
        return 0
    marker = cfg.get("storage_marker")
    if not marker or not os.path.exists(marker):
        print(f"PENDING_ACCEPTANCE: Tart storage offline; {len(pending)} task(s) stay queued")
        return EXIT_PENDING
    deadline = time.time() + a.wait_busy
    while True:
        why = busy_reason()
        if not why:
            break
        if time.time() >= deadline:
            print(f"BUSY: host heavy job running ({why}); not starting a batch")
            return EXIT_BUSY
        time.sleep(5)
    pre = subprocess.run([exe, "preflight"], env=env, capture_output=True, text=True)
    if pre.returncode != 0:
        detail = (pre.stderr or pre.stdout).strip() or f"preflight exited {pre.returncode}"
        print(f"PENDING_ACCEPTANCE: Tart unavailable ({detail}); {len(pending)} task(s) stay queued")
        return EXIT_PENDING
    batch_id = time.strftime("b%Y%m%d%H%M%S")
    env["SPINLAB_GUI_BATCH_ID"] = batch_id
    with locked():
        ids = []
        for t in all_tasks():
            if t["status"] == "pending":
                t["status"] = "running"
                t["attempts"] += 1
                t["batch_id"] = batch_id
                log_event(t, "claimed", f"batch {batch_id} attempt {t['attempts']}")
                save_task(t)
                ids.append(t["id"])
        atomic_write(_batch_path(), {"batch_id": batch_id, "runner_pid": os.getpid(), "tasks": ids,
                                     "started_at": now_iso()})
    t0 = time.time()
    proc = subprocess.Popen([exe, "run", batch_id, *ids], env=env)

    def forward(signum, _frame):
        proc.send_signal(signum)
    signal.signal(signal.SIGINT, forward)
    signal.signal(signal.SIGTERM, forward)
    rc = proc.wait()
    total = int(time.time() - t0)
    with locked():
        for tid in ids:
            t = load_task(tid)
            if t["status"] == "running":
                if rc == EXIT_TART_UNAVAILABLE:
                    t["attempts"] = max(0, t["attempts"] - 1)
                    t["status"] = "pending"
                    log_event(t, "released", f"batch {batch_id} Tart unavailable (rc={rc}); attempt not counted")
                else:
                    t["status"] = "pending" if t["attempts"] < MAX_ATTEMPTS else "failed"
                    log_event(t, "released", f"batch {batch_id} ended (rc={rc}) before this task finished")
                save_task(t)
    if os.path.isfile(_batch_path()):
        os.remove(_batch_path())
    summary = {ids_t: load_task(ids_t)["status"] for ids_t in ids}
    print(json.dumps({"batch_id": batch_id, "executor_rc": rc, "total_s": total, "tasks": summary}, indent=2))
    if rc == EXIT_TART_UNAVAILABLE:
        return EXIT_PENDING
    ok = rc == 0 and all(s == "passed" for s in summary.values())
    return 0 if ok else 1


def _sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _tree_manifest(root):
    out = {}
    for dp, _dn, fns in os.walk(root):
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            if os.path.islink(p) or fn == "evidence.sha256.json":
                continue
            out[os.path.relpath(p, root)] = {"sha256": _sha256_file(p), "bytes": os.path.getsize(p)}
    return out


def cmd_finalize(a):
    """Turn one task's guest result into a verdict, using only programs (verifier, hashes), never typed values."""
    rd = os.path.realpath(a.result_dir)
    with locked():
        t = load_task(a.id)
        if t["status"] == "superseded":
            print(f"task {a.id} superseded; result ignored")
            return 0
        failures = []
        work = os.path.join(rd, "work")
        manifest = os.path.join(work, "manifest.json")
        report_path = os.path.join(rd, "report.json")
        vr = subprocess.run([sys.executable, VERIFY_REPLAY, "--manifest", manifest, "--out", report_path,
                             "--path-map", f"{a.guest_prefix}={work}"], capture_output=True, text=True)
        report = {}
        try:
            report = json.load(open(report_path, "r", encoding="utf-8"))
        except Exception:
            failures.append("verifier produced no report")
        if vr.returncode != 0 or report.get("pass") is not True:
            failures.append(f"verifier failed ({report.get('failure_count', '?')} failures)")
        if report.get("head_sha") != t["sha"]:
            failures.append("report head_sha does not match the task commit")
        bv = str(report.get("bundle_version", ""))
        if t["sha"][:12] not in bv:
            failures.append("bundle version does not carry the task commit")
        if sorted(report.get("requested_flows") or []) != sorted(t["flows"]):
            failures.append("replayed flows differ from the task flows")
        meta = {}
        try:
            meta = json.load(open(os.path.join(rd, "meta.json"), "r", encoding="utf-8"))
        except Exception:
            failures.append("meta.json missing")
        if meta.get("guest_hv_vmm_present") != 1:
            failures.append("run was not proven to be inside a VM guest")
        t["bundle_fp"] = meta.get("bundle_fp")
        t["env"] = meta.get("env", {})
        if not t["bundle_fp"]:
            failures.append("bundle fingerprint missing")
        try:
            manifest_files = _tree_manifest(rd)
            atomic_write(os.path.join(rd, "evidence.sha256.json"), manifest_files)
            t["evidence_dir"] = rd
            t["report_sha256"] = _sha256_file(report_path)
            t["evidence_sha256"] = _sha256_file(os.path.join(rd, "evidence.sha256.json"))
            t["screenshot_count"] = sum(len(s) for p in (report.get("screenshots") or {}).values() for s in p.values())
        except Exception as exc:
            failures.append(f"evidence hashing failed: {exc}")
        t["status"] = "passed" if not failures else "failed"
        t["failures"] = failures
        # kept when the task is later superseded: the repeated-failure stop counts finished runs across commits
        counted, neutral = failed_steps(rd, a.guest_prefix, t["flows"], report, failures) if failures else ({}, {})
        t["outcome"] = {"at_ts": time.time(), "status": t["status"], "failed_steps": counted, "not_counted": neutral}
        log_event(t, t["status"], "; ".join(failures))
        save_task(t)
    print(f"{t['status'].upper()} id={a.id}" + (f" ({'; '.join(failures)})" if failures else ""))
    return 0 if t["status"] == "passed" else 1


def validate_evidence(t):
    """Re-check a recorded pass against the files and the world as they are now. Returns failure strings."""
    why = []
    rd = t.get("evidence_dir")
    if not rd or not os.path.isdir(rd):
        return ["evidence directory missing"]
    report = os.path.join(rd, "report.json")
    try:
        if _sha256_file(report) != t.get("report_sha256"):
            why.append("report.json changed since the run")
        if _sha256_file(os.path.join(rd, "evidence.sha256.json")) != t.get("evidence_sha256"):
            why.append("evidence file list changed since the run")
        recorded = json.load(open(os.path.join(rd, "evidence.sha256.json"), "r", encoding="utf-8"))
        for rel, m in recorded.items():
            p = os.path.join(rd, rel)
            if not os.path.isfile(p) or _sha256_file(p) != m["sha256"]:
                why.append(f"evidence file changed or missing: {rel}")
                break
    except Exception as exc:
        return [f"evidence unreadable: {exc}"]
    vr = subprocess.run([sys.executable, VERIFY_REPLAY, "--verify-report", report], capture_output=True, text=True)
    if vr.returncode != 0:
        why.append("screenshot verification failed")
    return why


def passed_task_stale_reason(t, flows, sfp, ffp, env_now):
    """The one rule for whether a passed task still counts as acceptance for these inputs.

    Returns None when it does, else a string saying why not (a task that is not a passed task
    covering `flows`, or the reason its evidence is STALE).
    """
    if t["status"] != "passed" or not set(flows) <= set(t["flows"]):
        return "not a passed task for these flows"
    if t["source_fp"] != sfp:
        return f"{t['id']}: app sources changed since that run"
    if t["fixture_fp"] != ffp:
        return f"{t['id']}: fixture/flow/harness fingerprint changed"
    old = (t.get("env") or {})
    if not env_now.get("guest_image") or old.get("fingerprint") != env_now["fingerprint"]:
        return f"{t['id']}: environment changed or unverifiable (guest image, Cua or Tart version)"
    bad = validate_evidence(t)
    if bad:
        return f"{t['id']}: " + "; ".join(bad)
    return None


def cmd_check(a):
    repo = os.path.realpath(a.repo)
    sha = resolve_sha(repo, a.sha)
    flows = parse_flows(a.flows)
    sfp, ffp = source_fp(repo, sha), fixture_fp(repo, sha)
    env_now = current_env()
    tasks = [t for t in all_tasks() if t["pr"] == a.pr]
    reasons = []
    for t in tasks:
        if t["status"] != "passed" or not set(flows) <= set(t["flows"]):
            continue
        why = passed_task_stale_reason(t, flows, sfp, ffp, env_now)
        if why:
            reasons.append(why)
            continue
        print(f"ACCEPTED id={t['id']} run_sha={t['sha'][:12]} head={sha[:12]} flows={','.join(t['flows'])} "
              f"report_sha256={t['report_sha256']} screenshots={t.get('screenshot_count')}")
        return 0
    stops = active_stops(a.pr, flows, tasks)
    if stops:
        print(stop_message(a.pr, stops, tasks))
        return 1
    current = [t for t in tasks if t["sha"] == sha and t["status"] in ("pending", "running")]
    if current:
        print(f"PENDING_ACCEPTANCE id={current[0]['id']}: queued, not yet replayed in the Tart guest")
        return EXIT_PENDING if a.pending_exit_3 else 1
    failed = [t for t in tasks if t["sha"] == sha and t["status"] == "failed"]
    if failed:
        print(f"FAILED id={failed[0]['id']}: {'; '.join(failed[0].get('failures', []))}")
        return 1
    if reasons:
        print("STALE: " + " | ".join(reasons))
        return 1
    print(f"NOT_QUEUED: no accepted GUI replay for PR {a.pr} at {sha[:12]}; run: gui_queue.py enqueue --pr {a.pr} --sha {sha[:12]}")
    return 1


def cmd_status(a):
    rows = [t for t in all_tasks() if a.pr is None or t["pr"] == a.pr]
    keys = ("id", "pr", "sha", "flows", "status", "attempts", "superseded_by", "failures", "report_sha256", "evidence_dir")
    out = []
    for t in rows:
        row = {k: t.get(k) for k in keys}
        row["failed_steps"] = (t.get("outcome") or {}).get("failed_steps")
        row["not_counted"] = (t.get("outcome") or {}).get("not_counted")
        out.append(row)
    print(json.dumps(out, indent=2))
    return 0


def cmd_retry(a):
    with locked():
        t = load_task(a.id)
        if t["status"] != "failed":
            print(f"refuse: task is {t['status']}, not failed")
            return 1
        newer = [x for x in all_tasks() if x["pr"] == t["pr"] and x["sha"] != t["sha"] and x["created_at"] > t["created_at"]]
        if newer:
            t["status"] = "superseded"
            log_event(t, "superseded", "newer commit exists; retry refused")
            save_task(t)
            print("refuse: superseded by a newer commit")
            return 1
        stops = active_stops(t["pr"], t["flows"])
        if stops:
            print(stop_message(t["pr"], stops))
            return EXIT_STOPPED
        t["status"] = "pending"
        t["attempts"] = 0
        log_event(t, "retry", "")
        save_task(t)
    print(f"PENDING_ACCEPTANCE id={a.id}")
    return EXIT_PENDING


def cmd_unblock(a):
    reason = (a.reason or "").strip()
    if not reason:
        print("refuse: --reason is required (what changed in the verification method, or who decided)")
        return EXIT_REFUSED
    flows = parse_flows(a.flows)
    with locked():
        stopped = {f for f, _s, _ids in active_stops(a.pr, flows)}
        if not stopped:
            print(f"nothing to unblock: PR {a.pr} has no stopped flow among {','.join(flows)}")
            return 0
        rows = _load_unblocks()
        at = time.time()
        rows += [{"pr": a.pr, "flow": f, "at_ts": at, "at": now_iso(), "reason": reason} for f in sorted(stopped)]
        atomic_write(_unblocks_path(), rows)
    print(f"UNBLOCKED PR {a.pr}: {','.join(sorted(stopped))} ({reason})")
    return 0


def cmd_busy(_a):
    why = busy_reason()
    if why:
        print(f"BUSY: {why}")
        return 1
    print("idle")
    return 0


def cmd_env(_a):
    print(json.dumps(current_env(), sort_keys=True))
    return 0


def cmd_task_info(a):
    t = load_task(a.id)
    print(json.dumps({k: t[k] for k in ("id", "pr", "sha", "flows", "status")}))
    return 0


def cmd_task_status(a):
    print(load_task(a.id)["status"])
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(p, need_pr=True):
        p.add_argument("--pr", type=int, required=need_pr)
        p.add_argument("--sha", default="HEAD")
        p.add_argument("--flows", default="all")
        p.add_argument("--repo", default=REPO_ROOT)

    p = sub.add_parser("enqueue"); common(p); p.set_defaults(fn=cmd_enqueue)
    p = sub.add_parser("check"); common(p)
    p.add_argument("--pending-exit-3", action="store_true", help="exit 3 instead of 1 for queued-but-not-run")
    p.set_defaults(fn=cmd_check)
    p = sub.add_parser("run"); p.add_argument("--wait-busy", type=int, default=0); p.set_defaults(fn=cmd_run)
    p = sub.add_parser("status"); p.add_argument("--pr", type=int); p.set_defaults(fn=cmd_status)
    p = sub.add_parser("retry"); p.add_argument("--id", required=True); p.set_defaults(fn=cmd_retry)
    p = sub.add_parser("unblock")
    p.add_argument("--pr", type=int, required=True)
    p.add_argument("--flows", default="all")
    p.add_argument("--reason", default="")
    p.set_defaults(fn=cmd_unblock)
    p = sub.add_parser("busy"); p.set_defaults(fn=cmd_busy)
    p = sub.add_parser("finalize")
    p.add_argument("--id", required=True)
    p.add_argument("--result-dir", required=True)
    p.add_argument("--guest-prefix", required=True)
    p.set_defaults(fn=cmd_finalize)
    p = sub.add_parser("env"); p.set_defaults(fn=cmd_env)
    p = sub.add_parser("task-info"); p.add_argument("--id", required=True); p.set_defaults(fn=cmd_task_info)
    p = sub.add_parser("task-status"); p.add_argument("--id", required=True); p.set_defaults(fn=cmd_task_status)
    a = ap.parse_args()
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
