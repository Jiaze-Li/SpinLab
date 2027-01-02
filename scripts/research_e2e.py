#!/usr/bin/env python3
"""End-to-end acceptance of one research request, #666 part G.

It starts from two plain-language requests (week 1: Samples 1-10, week 2: Samples 11-20 of the same topic) and uses only
the documented commands of the built product binary (docs/SCIENCE_OPERATIONS.md, docs/architecture/inbox/AGENT_CLI.md),
all in isolation:

  - a synthetic V2 Library built by `ResearchEndToEndFixtureTests` (20 Samples, 3ω loops of a 0° and a 30° device at 30 K
    and 70 K, one counterexample, one condition mismatch, one missing reference, one 3ω-only device, two sweeps of 2001 rows),
    and one more Sample with 0°, 30° and 60° devices for the harmonic batch report;
  - a second such Library without a publish target, for one topic continued over several rounds (research_e2e_handoff.py);
  - the product binary (`.build/debug/SpinLabApp`) as a command, and as a second real process that holds the Library open
    for the app-open case (launched hidden, in its own isolated folders);
  - a local bare git repository as the remote, a local web server over what its branch holds as the site, and real
    headless Chrome at phone and computer size for the pages.

No real Library, web repository, site or /Applications is touched. Everything is written to `--out` (never committed):
the result JSON of each command, the coverage reconciliation, page captures, timings and sizes, and what was not verified.

    python3 scripts/research_e2e.py [--out DIR] [--skip-build] [--no-app]

Exit code 0 only when every check passed.
"""
from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from pathlib import Path
from typing import Any

import test_files

ROOT = Path(__file__).resolve().parents[1]
GIT_ENV = {**os.environ, "GIT_AUTHOR_NAME": "e2e", "GIT_AUTHOR_EMAIL": "e2e@localhost", "GIT_COMMITTER_NAME": "e2e",
           "GIT_COMMITTER_EMAIL": "e2e@localhost", "GIT_TERMINAL_PROMPT": "0"}
RESEARCH = "public/research"
ISOLATION_REFUSED = 78  # docs/architecture/ISOLATED_LAUNCH.md
CHECKS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = "") -> bool:
    CHECKS.append((name, bool(ok), detail))
    print(("PASS " if ok else "FAIL ") + name + (f"  [{detail}]" if detail and not ok else ""), flush=True)
    return bool(ok)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def git(*args: str, cwd: Path, check_rc: bool = True) -> str:
    result = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, env=GIT_ENV)
    if check_rc and result.returncode != 0:
        raise RuntimeError(f"git {args}: {result.stderr}")
    return result.stdout


class Site:
    """A local web server over the folder the remote's post-receive hook keeps equal to its branch."""

    def __init__(self, folder: Path) -> None:
        folder.mkdir(parents=True, exist_ok=True)

        class Handler(http.server.SimpleHTTPRequestHandler):
            def end_headers(self) -> None:
                self.send_header("Cache-Control", "no-store")
                super().end_headers()

            def log_message(self, *args: object) -> None:
                pass

        class _HTTPServer(http.server.ThreadingHTTPServer):
            # Chrome opens 6+ concurrent connections for CSS/JS/data; Python's default backlog (5) can reset them.
            request_queue_size = 64
            daemon_threads = True

            def handle_error(self, request: object, client_address: object) -> None:
                _, exc, _ = sys.exc_info()
                if isinstance(exc, (BrokenPipeError, ConnectionResetError)):
                    return
                super().handle_error(request, client_address)

        self.server = _HTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(folder)))
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def get(self, path: str) -> bytes:
        with urllib.request.urlopen(f"{self.url}/{path}", timeout=20) as response:
            return response.read()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class World:
    def __init__(self, out: Path, skip_build: bool, use_app: bool, folder: Path | None = None) -> None:
        self.out = out
        self.use_app = use_app
        self.skip_build = skip_build
        self.tmp = (folder or Path(tempfile.mkdtemp(prefix="spinlab-e2e-"))).resolve()
        self.iso = self.tmp / "iso"
        self.cfg = self.iso / "config"
        self.lib = self.iso / "library"
        self.web = self.cfg / "web"           # inside the isolated folders: the publish scope only accepts these
        self.remote = self.web / "remote.git"
        self.checkout = self.web / "repo"
        self.deploy = self.tmp / "deploy"
        self.shots = out / "captures"
        self.results = out / "results"
        self.step = 0
        self.timings: list[dict[str, Any]] = []
        self.bin: Path = ROOT / ".build" / "debug" / "SpinLabApp"
        self.app: subprocess.Popen | None = None
        self.app_pid: int | None = None
        self.site: Site | None = None

    # -- running the product ---------------------------------------------------------------------------------------

    def argv(self, words: list[str]) -> list[str]:
        return [str(self.bin), "--inbox-agent", *words, "--spinlab-isolated-config", str(self.cfg), "--spinlab-isolated-library", str(self.lib)]

    def spin(self, name: str, *words: str, timeout: int = 900, record: bool = True) -> tuple[int, Any, float]:
        """Runs one documented command; returns (exit code, parsed JSON or None, seconds) and keeps its result JSON."""
        started = time.monotonic()
        result = subprocess.run(self.argv(list(words)), capture_output=True, text=True, timeout=timeout, cwd=ROOT, env=GIT_ENV)
        seconds = time.monotonic() - started
        if result.returncode == ISOLATION_REFUSED:
            raise SystemExit(f"FAIL isolation refused at {name}, so the run stopped: {result.stderr.strip()[-400:]}")
        parsed: Any = None
        try:
            parsed = json.loads(result.stdout) if result.stdout.strip() else None
        except ValueError:
            parsed = None
        if record:
            self.step += 1
            stem = f"{self.step:02d}-{name}"
            self.results.mkdir(parents=True, exist_ok=True)
            (self.results / f"{stem}.json").write_text(json.dumps({
                "command": ["SpinLab", "--inbox-agent", *[w if not w.startswith(str(self.tmp)) else "<tmp>" + w[len(str(self.tmp)):] for w in words]],
                "exitCode": result.returncode, "seconds": round(seconds, 2), "result": parsed,
                "stderr": result.stderr.strip()[-2000:] if result.returncode not in (0, 1) else "",
            }, indent=2, ensure_ascii=False), encoding="utf-8")
            self.timings.append({"step": stem, "seconds": round(seconds, 2), "exitCode": result.returncode})
        if parsed is None and result.returncode not in (0, 1):
            print(f"  ({name}) exit {result.returncode}: {result.stderr.strip()[-400:]}", flush=True)
        return result.returncode, parsed, seconds

    def selftest(self) -> tuple[int, str]:
        """The real start-up path in isolation, without a window: exit 0 only when both folders are accepted."""
        result = subprocess.run([str(self.bin), "--spinlab-isolated-config", str(self.cfg), "--spinlab-isolated-library", str(self.lib),
                                 "--spinlab-isolated-selftest"], capture_output=True, text=True, timeout=300, cwd=ROOT, env=GIT_ENV)
        return result.returncode, (result.stdout + result.stderr)[-600:]

    # -- the world -------------------------------------------------------------------------------------------------

    def build_product(self) -> None:
        if self.skip_build and self.bin.exists():
            return
        subprocess.run(["swift", "build", "-c", "debug", "--build-tests"], cwd=ROOT, check=True, timeout=3000)

    def fixture(self, step: str) -> None:
        env = {**os.environ, "SPINLAB_RESEARCH_E2E_DIR": str(self.iso), "SPINLAB_RESEARCH_E2E_STEP": step}
        subprocess.run(["swift", "test", "--skip-build", "--filter", "ResearchEndToEndFixtureTests"], cwd=ROOT, check=True,
                       env=env, capture_output=True, text=True, timeout=1800)

    def seed_config(self) -> None:
        self.cfg.mkdir(parents=True, exist_ok=True)
        (self.cfg / ".spinlab-isolated-test-root").write_text("spinlab-isolated-test-root-v1")
        book = self.cfg / "rules_book"
        book.mkdir(exist_ok=True)
        for name in ["filename_tokenization", "import_filters", "library_import_rules", "sample_identification", "workflow"]:
            shutil.copy(ROOT / "Sources/SpinLabApp/config" / f"{name}.json", book / f"{name}.json")
        shutil.copy(ROOT / "docs/architecture/spinlab/rules/measurement_mappings.default.json", book / "measurement_mappings.json")
        (self.cfg / "rules_book.json").write_text(json.dumps({"rulesBookPath": str(book)}))
        (self.cfg / "library_settings.json").write_text(json.dumps({
            "allowedBatchPrefixes": ["PN"], "rootPath": str(self.lib), "webLibraryRepoPath": str(self.checkout)}))

    def seed_web(self) -> None:
        self.web.mkdir(parents=True, exist_ok=True)
        git("init", "--bare", "-b", "main", str(self.remote), cwd=self.web)
        hook = self.remote / "hooks" / "post-receive"
        hook.write_text(f"#!/bin/sh\ngit --work-tree='{self.deploy}' checkout -f main\n")
        hook.chmod(0o755)
        git("clone", "-q", str(self.remote), str(self.checkout), cwd=self.web)
        git("checkout", "-q", "-B", "main", cwd=self.checkout)
        (self.checkout / "README.md").write_text("synthetic web repository for the end-to-end acceptance\n")
        git("add", "-A", cwd=self.checkout)
        git("commit", "-q", "-m", "Seed", cwd=self.checkout)
        git("push", "-q", "-u", "origin", "main", cwd=self.checkout)
        self.site = Site(self.deploy / "public")

    def whole_publish(self) -> subprocess.CompletedProcess[str]:
        """The ordinary whole-Library publish (export, validate, page check in Chrome, commit, push)."""
        return subprocess.run(
            ["bash", str(ROOT / "scripts/publish_web_library.sh"), "--library-root", str(self.lib), "--web-repo", str(self.checkout),
             "--rules-book-dir", str(self.cfg / "rules_book"), "--work-dir", str(self.cfg / "research-publish" / "work")],
            capture_output=True, text=True, timeout=900, env={
                **GIT_ENV,
                "SPINLAB_PUBLISH_ROOT": str(ROOT),
                "SPINLAB_ISOLATED_CONFIG_DIR": str(self.cfg),
                "SPINLAB_ISOLATED_LIBRARY_ROOT": str(self.lib),
            })

    # -- the open app ----------------------------------------------------------------------------------------------

    def start_app(self) -> bool:
        """The second real process: the same binary as the app, hidden, holding the Library writable."""
        bundle = self.tmp / "bundle"
        bundle.mkdir(exist_ok=True)
        if not (bundle / "SpinLabGUITest.app").exists():
            subprocess.run(["zsh", str(ROOT / "scripts/gui_validation/build_test_bundle.sh"), str(bundle)], check=True, capture_output=True, timeout=1800, cwd=ROOT)
        before = set(self._app_pids())
        # `open` starts the app outside this process, so it does not inherit the private temporary folder.
        shared = [word for name in test_files.VARIABLES if name in os.environ for word in ("--env", f"{name}={os.environ[name]}")]
        subprocess.run(["open", "-g", "-j", "-n", *shared, str(bundle / "SpinLabGUITest.app"), "--args",
                        "--spinlab-isolated-config", str(self.cfg), "--spinlab-isolated-library", str(self.lib)], check=True)
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            new = [p for p in self._app_pids() if p not in before]
            if new:
                self.app_pid = new[0]
                break
            time.sleep(0.5)
        else:
            return False
        time.sleep(4)   # the app opens the Library and takes the write lease
        return True

    def _app_pids(self) -> list[int]:
        out = subprocess.run(["pgrep", "-f", f"SpinLabGUITest.*--spinlab-isolated-config {self.cfg}"], capture_output=True, text=True).stdout
        return [int(x) for x in out.split()]

    def stop_app(self) -> None:
        if self.app_pid is None:
            return
        try:
            os.kill(self.app_pid, signal.SIGTERM)
            for _ in range(50):
                time.sleep(0.2)
                os.kill(self.app_pid, 0)
            os.kill(self.app_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        self.app_pid = None
        time.sleep(1)

    def close(self) -> None:
        self.stop_app()
        if self.site:
            self.site.close()


# -- Library facts ---------------------------------------------------------------------------------------------------

def tree_hashes(root: Path, skip_research: bool = True) -> dict[str, str]:
    files: dict[str, str] = {}
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.name.endswith(("-wal", "-shm")):
            continue
        rel = path.relative_to(root).as_posix()
        if skip_research and rel.startswith("records/research/"):
            continue
        files[rel] = sha(path.read_bytes())
    return files


def read_update(lib: Path, topic: str, update: str) -> dict:
    return json.loads((lib / "records/research" / topic / "updates" / update / "update.json").read_text())


# -- drafts: what the agent writes from SpinLab's own numbers -------------------------------------------------------------

class Agent:
    """Writes the draft of an update from `analyze run` of its Samples (never from a guess). Week 1 only selects its evidence
    and SpinLab fills the numbers; the other drafts state them too, so SpinLab checks them."""

    def __init__(self, world: World, fixture: dict) -> None:
        self.w = world
        self.fx = fixture
        self.revision: dict[str, int] = {}

    def uids(self, numbers: range | list[int]) -> list[str]:
        return [self.fx["samples"][n - 1]["uid"] for n in numbers]

    def analysis(self, numbers: list[int], name: str) -> dict:
        rc, report, _ = self.w.spin(name, "analyze", "run", "--sample", ",".join(self.uids(numbers)), "--library", str(self.w.lib))
        assert report and report["state"] in ("done", "partial"), (rc, report and report.get("state"))
        return report

    def evidence(self, report: dict, number: int, eid: str, device: str = "30deg", temperature: float = 30, quantity: str = "R_AHE") -> dict:
        uid = self.fx["samples"][number - 1]["uid"]
        sweep = next(s for s in report["sweeps"] if s["sampleUID"] == uid and s["device"] == device and s["harmonic"] == 3
                     and abs(s["temperatureK"] - temperature) < 0.5)
        value = sweep["raheHFEOhm"]
        return {"id": eid, "sampleUID": uid, "sample": self.fx["samples"][number - 1]["name"], "device": device, "harmonic": 3,
                "temperatureK": temperature, "currentRmsA": sweep["currentRmsA"], "frequencyHz": sweep["frequencyHz"],
                "datasets": [{"id": sweep["datasetID"], "revision": self.revision.get(sweep["datasetID"], 1)}],
                "quantity": quantity, "method": "HFE", "value": value, "unit": "Ω"}

    @staticmethod
    def draft(topic: dict, kind: str, title: str, summary: str, claims: list, synthesis: dict, evidence: list) -> dict:
        return {"schema": "spinlab.research-draft/v1", "topic": topic, "kind": kind, "title": title, "summary": summary,
                "author": {"kind": "agent", "name": "e2e-agent"}, "claims": claims, "synthesis": synthesis, "evidence": evidence}

    def week1(self, topic_title: str, question: str) -> dict:
        report = self.analysis(list(range(1, 11)), "analyze-week1")
        ev = [self.evidence(report, n, f"e{n}") for n in range(1, 11)]
        positive = [e["id"] for e in ev if e["value"] > 0]
        self.week1_values = {e["id"]: e["value"] for e in ev}
        ev = [{"id": e["id"], "sampleUID": e["sampleUID"], "harmonic": 3, "datasets": [{"id": e["datasets"][0]["id"]}],
               "quantity": "R_AHE", "method": "HFE"} for e in ev]
        return self.draft(
            {"title": topic_title, "question": question}, "newMeasurement", "Week 1: Samples 1–10",
            "All ten Samples give a positive 3ω R_AHE of about 2 mΩ at 30 K and 2 mA; Sample 9 has no 0° device at 70 K, so it is not compared there.",
            [{"id": "c1", "text": "The 3ω R_AHE of the 30° device is positive at 30 K and 2 mA.", "state": "supported", "change": "new",
              "scope": "30 K, 2 mA, 317 Hz, 30° against 0°, HFE", "limits": ["Samples 1–10 only"], "evidence": positive},
             {"id": "c2", "text": "The 70 K values of Sample 9 cannot be compared with its 0° device: there is none.", "state": "uncertain",
              "change": "new", "limits": ["no 0° device of Sample 9 at 70 K"]}],
            {"known": [{"claimID": "c1"}], "uncertain": [{"claimID": "c2"}], "conflicts": [],
             "next": ["Measure Samples 11–20 under the same conditions.", "Measure the 0° device of Sample 9 at 70 K."]}, ev)

    def week2(self, topic_id: str, first_update: str) -> dict:
        report = self.analysis(list(range(11, 21)), "analyze-week2")
        agree = [11, 12, 13, 14, 16, 17]
        # Sample 20 has only its 0° device: its evidence is that device's R_AHE, and the coverage says nothing was compared.
        ev = [self.evidence(report, n, f"e{n}") for n in agree + [15, 18, 19]] + [self.evidence(report, 20, "e20", device="0deg")]
        earlier = {"updateID": first_update, "claimID": "c1"}
        return self.draft(
            {"id": topic_id}, "newMeasurement", "Week 2: Samples 11–20",
            "Six more Samples agree; Sample 15 has the opposite sign; Samples 18–20 were measured at 5 mA, not 2 mA, so they are reported and not compared.",
            [{"id": "c1", "text": "The 3ω R_AHE of the 30° device is positive at 30 K and 2 mA in Samples 1–14, 16 and 17; Sample 15 is the exception.",
              "state": "supported", "change": "revises", "against": [earlier], "scope": "30 K, 2 mA, Samples 11–14, 16 and 17 measured this week",
              "limits": ["Sample 15 has the opposite sign and is not covered", "Samples 18–20 were measured at 5 mA and are not covered"],
              "evidence": [f"e{n}" for n in agree]},
             {"id": "c2", "text": "Sample 15 has a negative 3ω R_AHE under the same conditions, against week 1.", "state": "conflicting",
              "change": "revises", "against": [earlier], "scope": "30 K, 2 mA", "limits": ["one Sample"], "counterEvidence": ["e15"], "evidence": ["e15"]},
             {"id": "c3", "text": "Samples 18–20 cannot be compared with the rest: they were measured at 5 mA.", "state": "uncertain", "change": "new",
              "limits": ["a different excitation current", "Sample 20 has only its 0° device"], "evidence": ["e18", "e19", "e20"]}],
            {"known": [{"claimID": "c1"}], "uncertain": [{"claimID": "c3"}, {"updateID": first_update, "claimID": "c2"}],
             "conflicts": [{"text": "Sample 15 disagrees with the rest.", "claims": [{"claimID": "c2"}, {"claimID": "c1"}]}],
             "next": ["Repeat Sample 15.", "Measure Samples 18–20 at 2 mA.", "Measure the 0° device of Sample 9 at 70 K."]}, ev)

    def second_topic(self) -> dict:
        report = self.analysis([1], "analyze-topic2")
        e30 = self.evidence(report, 1, "e1")
        e70 = self.evidence(report, 1, "e2", temperature=70)
        return self.draft(
            {"title": "Temperature dependence of the 3ω R_AHE", "question": "How much smaller is the 3ω R_AHE of Sample 1 at 70 K than at 30 K?"},
            "newMeasurement", "Sample 1: 70 K against 30 K", "At 70 K the 3ω R_AHE of Sample 1 is about 80% of its 30 K value.",
            [{"id": "c1", "text": "The 3ω R_AHE of Sample 1 at 70 K is about 0.8 of its 30 K value.", "state": "supported", "change": "new",
              "scope": "30° against 0°, 2 mA", "limits": ["one Sample"], "evidence": ["e1", "e2"]}],
            {"known": [{"claimID": "c1"}], "next": ["Measure a second Sample at 70 K."]}, [e30, e70])

    def judgement_only(self, topic_id: str, previous: str, latest: str) -> dict:
        """The topic home shows the latest update's synthesis, so a later update carries the standing synthesis forward."""
        return self.draft(
            {"id": topic_id}, "correction", "Judgement: Sample 9 cannot yet be decided",
            "Without a 0° device of Sample 9 at 70 K the 70 K comparison for that Sample stays open; nothing new was measured.",
            [{"id": "c1", "text": "The 70 K comparison of Sample 9 stays undecided until its 0° device is measured at 70 K.", "state": "uncertain",
              "change": "supports", "against": [{"updateID": previous, "claimID": "c2"}], "limits": ["no new data in this update"]}],
            {"known": [{"updateID": latest, "claimID": "c1"}],
             "uncertain": [{"claimID": "c1"}, {"updateID": latest, "claimID": "c3"}],
             "conflicts": [{"text": "Sample 15 disagrees with the rest.", "claims": [{"updateID": latest, "claimID": "c2"}, {"updateID": latest, "claimID": "c1"}]}],
             "next": ["Repeat Sample 15.", "Measure Samples 18–20 at 2 mA.", "Measure the 0° device of Sample 9 at 70 K."]}, [])


# -- coverage reconciliation against the synthetic data ------------------------------------------------------------------

def expected_coverage(fx: dict, numbers: list[int]) -> dict[tuple, str]:
    """Which state every Sample x temperature x harmonic must have, derived from the fixture alone.

    One figure holds every device that recorded the harmonic at that temperature (at least two); a 60° device in the
    fixture recorded 3ω only. Nothing else is overlaid, so each combination is a figure or a reason."""
    datasets = [d for d in fx["datasets"] if d["n"] in numbers]
    out: dict[tuple, str] = {}
    for n in numbers:
        mine = [d for d in datasets if d["n"] == n]
        for t in sorted({d["temperatureK"] for d in mine}):
            named = {d["device"] for d in mine if d["temperatureK"] == t}
            for h in (1, 2, 3):
                recorded = {d for d in named if not (d == "60deg" and h in (1, 2))}
                if len(recorded) >= 2:
                    state = "drawn"
                elif len(recorded) == 1 and named - recorded:
                    state = "missingHarmonic"
                else:
                    state = "notComparable"
                out[(fx["samples"][n - 1]["uid"], t, h)] = state
    return out


def reconcile(fx: dict, updates: list[dict], numbers: list[int]) -> dict:
    rows: dict[tuple, dict] = {}
    for update in updates:
        for row in update["coverage"]:
            rows[(row["sampleUID"], row["temperatureK"], row["harmonic"])] = row
    figs = {f["id"] for update in updates for f in update["figures"]}
    expected = expected_coverage(fx, numbers)
    names = {s["uid"]: s["name"] for s in fx["samples"]}
    report = []
    problems = []
    for key in sorted(expected, key=lambda k: (names[k[0]], k[1], k[2])):
        row = rows.get(tuple(key))
        if row is None:
            problems.append(f"no coverage row for {names[key[0]]} {key[1]} K {key[2]}ω")
            report.append({"sample": names[key[0]], "temperatureK": key[1], "harmonic": key[2], "devices": (row or {}).get("devices"), "expected": expected[key], "state": None})
            continue
        has_figure = bool(row["figures"]) and all(f in figs for f in row["figures"])
        ok = row["state"] == expected[key] and (has_figure if row["state"] == "drawn" else bool((row.get("reason") or "").strip()))
        if not ok:
            problems.append(f"{names[key[0]]} {key[1]} K {key[2]}ω: expected {expected[key]}, got {row['state']} ({row.get('reason')})")
        report.append({"sample": names[key[0]], "temperatureK": key[1], "harmonic": key[2], "devices": (row or {}).get("devices"), "expected": expected[key],
                       "state": row["state"], "figures": len(row["figures"]), "reason": row.get("reason")})
    extra = [k for k in rows if k not in expected]
    if extra:
        problems.append(f"{len(extra)} coverage rows for combinations the synthetic data does not have")
    return {"expectedCombinations": len(expected), "rows": report, "problems": problems,
            "byState": {s: sum(1 for r in report if r["state"] == s) for s in sorted({r["state"] for r in report if r["state"]})}}


# -- main ------------------------------------------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=ROOT / ".build" / "research-e2e", help="where the evidence is written (not committed)")
    parser.add_argument("--skip-build", action="store_true", help="use the product and test builds that exist")
    parser.add_argument("--no-app", action="store_true", help="skip the app-open case (it needs the hidden app process)")
    parser.add_argument("--keep", action="store_true", help="keep the temporary world")
    args = parser.parse_args()
    from delivery_evidence import clean_head, print_record
    head = None if args.skip_build or args.no_app else clean_head()  # only a whole run of a commit is evidence
    rc = execute(args)
    if head and clean_head() == head:
        print_record("research-e2e", head, rc)
    else:
        print("[tests] no record for the acceptance map: that needs a whole run of one commit, without uncommitted changes")
    return rc


def execute(args: argparse.Namespace) -> int:
    out = args.out.resolve()
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    if not args.keep:
        test_files.enter()
    w = World(out, args.skip_build, not args.no_app)
    unverified: list[str] = []
    try:
        return run(w, out, unverified)
    finally:
        w.close()


def refused_commands(w: World) -> None:
    """A wrong command line stops the real program at once: no window, no changed file, nothing published (#1010).

    Every line keeps the isolated options, so even a program that wrongly accepts one stays inside the fixture.
    """
    isolated = ["--spinlab-isolated-config", str(w.cfg), "--spinlab-isolated-library", str(w.lib)]
    library = ["--library", str(w.lib)]
    lines = {
        "unknown word before the command": ["--libary", "x", "--inbox-agent", "relay", "off", *library],
        "unknown word after the command": ["--inbox-agent", "relay", "off", *library, "--force"],
        "writing command without its Library": ["--inbox-agent", "relay", "off"],
        "misspelled Library option": ["--inbox-agent", "raw-plots", "draw", "--all", "--libary", str(w.lib)],
        "publish without its Library": ["--inbox-agent", "topics", "publish", "--topic", "t1"],
        "command without its flag": ["raw-plots", "draw", "--all", *library],
        "misspelled background flag": ["--background-intak", "run"],
        "extra word for the background job": ["--background-intake", "run", "now"],
        "unknown single-dash option": ["-library", str(w.lib)],
    }

    def state() -> tuple[dict[str, str], str]:
        return tree_hashes(w.iso, skip_research=False), git("rev-parse", "main", cwd=w.remote)

    before = state()
    with ThreadPoolExecutor(max_workers=3) as pool:
        results = pool.map(lambda words: subprocess.run([str(w.bin), *words, *isolated], capture_output=True, text=True, timeout=60, cwd=ROOT, env=GIT_ENV), lines.values())
        for name, result in zip(lines, results):
            check(f"refused: {name}", result.returncode == 2 and not result.stdout and bool(result.stderr), f"exit {result.returncode}: {result.stderr[-300:]}")
    check("refused commands change no file and publish nothing", state() == before)


def run(w: World, out: Path, unverified: list[str]) -> int:
    started = time.monotonic()
    w.build_product()
    w.iso.mkdir(parents=True)
    w.fixture("library")
    w.seed_config()
    w.seed_web()
    fx = json.loads((w.iso / "fixture.json").read_text())
    check("fixture: 20 Samples with 78 Datasets and the harmonic batch Sample with 11 imported",
          len(fx["samples"]) == 21 and len(fx["datasets"]) == 78 + 11)
    agent = Agent(w, fx)
    lib_url = str(w.lib)

    # Baseline: the ordinary whole-Library publish, so the Library and Compare pages exist and topics are added to a real site.
    whole = w.whole_publish()
    check("the ordinary whole-Library publish works on the synthetic Library", whole.returncode == 0, (whole.stdout + whole.stderr)[-600:])
    (out / "results").mkdir(exist_ok=True)
    (out / "results" / "00-whole-publish.txt").write_text((whole.stdout + whole.stderr)[-4000:])
    git("pull", "-q", "origin", "main", cwd=w.checkout, check_rc=False)

    before_tree = tree_hashes(w.lib)
    refused_commands(w)
    topic1 = {"title": "Sign of the 3ω R_AHE at 30 K", "question": "Is the 3ω R_AHE of these films positive at 30 K and 2 mA?"}

    # ---- week 1, no authorization: kept local with the reason ------------------------------------------------------------
    # ---- unauthorized draft stays local even after authorization is confirmed later ------------------------------
    unauth_draft = agent.draft(
        {"title": "Unauthorized local note", "question": "Does an unauthorized draft stay local?"},
        "newMeasurement",
        "Saved before authorization",
        "Kept on this Mac because no publish authorization was active when saved.",
        [{"id": "c1", "text": "Saved without authorization.", "state": "uncertain", "change": "new", "limits": ["unauthorized"]}],
        {"known": [], "uncertain": [{"claimID": "c1"}], "conflicts": [], "next": []},
        [],
    )
    d_unauth = w.tmp / "draft_unauth.json"
    d_unauth.write_text(json.dumps(unauth_draft, ensure_ascii=False))
    rc, r_unauth, _ = w.spin("submit-unauthorized-before-scope", "topics", "submit", "--draft", str(d_unauth), "--library", lib_url)
    check("unauthorized draft: saved, kept local with the reason", r_unauth and r_unauth["state"] == "localOnly"
          and r_unauth["save"]["state"] == "saved" and "authorization" in (r_unauth["reason"] or "") and rc == 0,
          str(r_unauth and r_unauth.get("reason")))

    # ---- the researcher authorizes (a waiting request, confirmed through the isolated-only entry) ------------------
    rc, scope, _ = w.spin("publish-scope-set-by-researcher", "topics", "publish-scope", "set", "--remote", str(w.remote), "--branch", "main",
                          "--site", w.site.url, "--audience", "the researcher only (isolated test)", "--topics", "all", "--library", lib_url)
    check("the authorization request waits for confirmation", scope and scope["state"] == "pendingConfirmation")
    rc, scope, _ = w.spin("publish-scope-confirm-isolated", "topics", "publish-scope", "confirm-isolated", "--library", lib_url)
    check("the researcher's authorization is confirmed (isolated launch)", scope and scope["state"] == "authorized")
    rc, r_unauth_retry, _ = w.spin("submit-unauthorized-after-scope", "topics", "submit", "--draft", str(d_unauth), "--library", lib_url)
    check("unauthorized draft stays local after authorization is confirmed later",
          r_unauth_retry and r_unauth_retry["state"] == "localOnly" and r_unauth_retry["save"]["state"] == "alreadyStored"
          and not (w.deploy / "public" / f"research/{r_unauth['topicID']}").exists(), json.dumps(r_unauth_retry)[:400])

    # ---- week 1 (authorized): saves, upgrades pages alone, publishes and verifies readability online --------------
    draft1 = agent.week1(topic1["title"], topic1["question"])
    d1 = w.tmp / "draft1.json"
    d1.write_text(json.dumps(draft1, ensure_ascii=False))
    uids1 = ",".join(agent.uids(range(1, 11)))
    rc, r, seconds = w.spin("submit-week1-authorized", "topics", "submit", "--draft", str(d1), "--sample", uids1, "--library", lib_url)
    check("week 1 with authorization: saved, published and the page verified", r and r["save"]["state"] == "saved"
          and r["state"] == "pageVerified" and rc == 0, json.dumps(r)[:500])
    topic_id = r["topicID"]
    update1 = r["updateID"]
    filled = read_update(w.lib, topic_id, update1)["evidence"]
    check("week 1: the draft only selected, and SpinLab filled value, unit, conditions, revision, signal and algorithm",
          len(filled) == 10 and not r["evidenceWithoutFigure"] and all(
              abs(e["value"] - agent.week1_values[e["id"]]) <= 1e-9 * abs(e["value"]) and e["unit"] == "Ω" and e["device"] == "30deg"
              and abs(e["temperatureK"] - 30) < 0.2 and abs(e["currentRmsA"] - 0.002) < 2e-5 and e["frequencyHz"] and e["datasets"][0]["revision"] == 1
              and e["computed"]["signal"] == "3ω X" and e["computed"]["algorithm"] >= 1 for e in filled), json.dumps(filled[:1], ensure_ascii=False))
    check("week 1: coverage counts and every undrawn combination are returned", r["coverage"]["total"] == 60 and len(r["coverage"]["notDrawn"]) == 3
          and all(x["reason"] for x in r["coverage"]["notDrawn"]), json.dumps(r["coverage"]["byState"]))
    check("week 1: 40 Datasets read, none failed", r["inputs"]["selected"] == 40 and r["inputs"]["analyzed"] == 40, json.dumps(r["inputs"]))
    week1_figure_seconds = seconds
    pub1 = (r or {}).get("publish") or {}
    changed1 = pub1.get("changedFiles") or []
    check("week 1 first publish changes only files under public/research/",
          bool(changed1)
          and all(p == "public/research/index.json" or p.startswith(f"public/research/{topic_id}/") for p in changed1)
          and "public/topics.html" not in changed1
          and "public/index.html" not in changed1, json.dumps(changed1))
    check("week 1 page readable verified online on both links; real phone stays notVerified",
          r and r.get("pageReadable") == "readable" and r.get("syncState") == "pageReadable"
          and (pub1.get("checkedWhere") or {}).get("realPhone") == "notVerified", json.dumps({
              "pageReadable": r and r.get("pageReadable"), "syncState": r and r.get("syncState"),
              "checkedWhere": pub1.get("checkedWhere"), "reason": r and r.get("reason")
          }))
    link1 = r["updateLink"]
    topic_link = r["topicLink"]
    week1_files = {p: sha(w.site.get(p)) for p in published_files(w, topic_id, update1)}
    check("week 1 links: topic and update links returned", topic_link.endswith(f"topics.html?topic={topic_id}") and link1.endswith(f"&update={update1}"))

    # ---- week 2, app open, remote offline -> savedLocally; retry finishes ------------------------------------------------
    app_ok = False
    if w.use_app:
        app_ok = w.start_app()
        check("the second real process (the app) is running", app_ok, "could not launch the hidden app")
        if not app_ok:
            unverified.append("The app-open case could not start a hidden app process on this machine; week 2 ran with the app closed.")
    draft2 = agent.week2(topic_id, update1)
    d2 = w.tmp / "draft2.json"
    d2.write_text(json.dumps(draft2, ensure_ascii=False))
    uids2 = ",".join(agent.uids(range(11, 21)))
    offline = Path(str(w.remote) + ".offline")
    w.remote.rename(offline)
    try:
        rc, r, seconds = w.spin("submit-week2-offline", "topics", "submit", "--draft", str(d2), "--sample", uids2, "--library", lib_url)
    finally:
        offline.rename(w.remote)
    check("week 2 offline: saved, not pushed, the step and the reason named", r and r["state"] == "savedLocally" and r["step"] == "publish"
          and r["save"]["state"] == "saved" and rc == 1 and r["reason"], json.dumps(r)[:400])
    if app_ok:
        check("week 2 offline: the open app filled the numbers too", all(e.get("computed") for e in read_update(w.lib, topic_id, r["updateID"])["evidence"]))
        check("week 2 offline: written by the open app (same result as closed)", r["save"]["writer"] == "app", str(r["save"]))
    update2 = r["updateID"]
    rc, r, _ = w.spin("submit-week2-retry", "topics", "submit", "--draft", str(d2), "--sample", uids2, "--library", lib_url)
    check("week 2 retry: no second update, pushed and page verified", r and r["state"] == "pageVerified" and r["save"]["state"] == "alreadyStored"
          and r["updateID"] == update2 and rc == 0, json.dumps(r)[:400])
    link2 = r["updateLink"]
    rc, shown, _ = w.spin("topics-show-topic1", "topics", "show", "--topic", topic_id, "--library", lib_url)
    check("topic 1 has exactly two updates after the failure and the retry", [u["id"] for u in shown["updates"]] == [update1, update2])

    # ---- a second topic that shares Sample 1; an interrupted run finished by a retry -------------------------------------
    draft3 = agent.second_topic()
    d3 = w.tmp / "draft3.json"
    d3.write_text(json.dumps(draft3, ensure_ascii=False))
    hook = w.remote / "hooks" / "pre-receive"
    hook.write_text("#!/bin/sh\nsleep 6\n")
    hook.chmod(0o755)
    process = subprocess.Popen(w.argv(["topics", "submit", "--draft", str(d3), "--sample", agent.uids([1])[0], "--library", lib_url]),
                               cwd=ROOT, env=GIT_ENV, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    saved_seen = False
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline and process.poll() is None:
        topics_now = [p for p in (w.lib / "records/research").glob("*/updates/*/update.json") if p.parent.parent.parent.name != topic_id]
        if topics_now:
            saved_seen = True
            time.sleep(1.5)   # the push is now waiting in the remote's hook
            break
        time.sleep(0.2)
    interrupted = process.poll() is None
    if interrupted:
        os.killpg(process.pid, signal.SIGKILL)
    process.wait()
    hook.unlink()
    check("an interrupted run: the command was stopped after the save, during the publish", saved_seen and interrupted)
    rc, r, _ = w.spin("submit-topic2-retry", "topics", "submit", "--draft", str(d3), "--sample", agent.uids([1])[0], "--library", lib_url)
    check("the interrupted run finished by running it again, without a duplicate", r and r["state"] == "pageVerified" and rc == 0
          and r["save"]["state"] in ("alreadyStored", "saved"), json.dumps(r)[:400])
    topic2 = r["topicID"]
    update3 = r["updateID"]
    link3 = r["updateLink"]
    rc, shown2, _ = w.spin("topics-show-topic2", "topics", "show", "--topic", topic2, "--library", lib_url)
    check("topic 2 has exactly one update; Sample 1's Dataset is shared, not copied", len(shown2["updates"]) == 1)
    index = json.loads(git("show", f"main:{RESEARCH}/index.json", cwd=w.remote))
    check("the published index has each topic once", sorted(t["id"] for t in index["topics"]) == sorted([topic_id, topic2]))
    commits = git("log", "--format=%s", "main", cwd=w.remote).split("\n")
    check("one commit per publish of new content, none for the retry of known content",
          sum(1 for c in commits if f"Publish research topic {topic2}" in c) <= 2, "\n".join(commits[:8]))

    # ---- a Dataset revised later: flagged, the old update unchanged -----------------------------------------------------------
    w.stop_app()
    update1_bytes = (w.lib / f"records/research/{topic_id}/updates/{update1}/update.json").read_bytes()
    w.fixture("revise")
    revised = (w.iso / "revised-dataset.txt").read_text().strip()
    agent.revision[revised] = 2
    after_revise_tree = tree_hashes(w.lib)
    rc, shown, _ = w.spin("topics-show-after-revision", "topics", "show", "--topic", topic_id, "--library", lib_url)
    states = [d for d in shown["datasetsChanged"] if d["datasetID"] == revised]
    check("the revised Dataset is flagged `revised` for the update that used it", states and all(d["state"] == "revised" for d in states), str(states))
    check("the old update is unchanged by the revision", (w.lib / f"records/research/{topic_id}/updates/{update1}/update.json").read_bytes() == update1_bytes)
    rc, recomputed, seconds = w.spin("recompute-week1", "analyze", "recompute", "--topic", topic_id, "--update", update1, "--library", lib_url)
    changed_numbers = [c for c in (recomputed or {}).get("changes", [])]
    check("analyze recompute: no changed number, the revised Dataset named", recomputed and not changed_numbers
          and any(d["id"] == revised and d["state"] == "revised" for d in recomputed["datasets"]), json.dumps(recomputed)[:400])
    recompute_seconds = seconds
    rc, recomputed, _ = w.spin("recompute-week2", "analyze", "recompute", "--topic", topic_id, "--update", update2, "--library", lib_url)
    check("analyze recompute: SpinLab's own numbers of week 2 are unchanged", rc == 0 and recomputed["state"] == "unchanged"
          and recomputed["checked"]["evidence"] == len(read_update(w.lib, topic_id, update2)["evidence"]), json.dumps(recomputed)[:400])

    # ---- one judgement-only update, no figures ---------------------------------------------------------------------------
    draft4 = agent.judgement_only(topic_id, update1, update2)
    d4 = w.tmp / "draft4.json"
    d4.write_text(json.dumps(draft4, ensure_ascii=False))
    rc, r, _ = w.spin("submit-judgement-only", "topics", "submit", "--draft", str(d4), "--library", lib_url)
    check("a judgement-only update: saved without figures and published", bool(r) and r["state"] == "pageVerified" and r.get("figures") is None and r.get("coverage") is None, json.dumps(r)[:400])
    update4 = r["updateID"]
    link4 = r["updateLink"]
    saved4 = read_update(w.lib, topic_id, update4)
    check("the judgement-only update has no figure and no coverage", not saved4["figures"] and not saved4["coverage"])
    rc, r, _ = w.spin("publish-after-revision", "topics", "publish", "--topic", topic_id, "--library", lib_url)
    status = json.loads(w.site.get(f"research/{topic_id}/status.json"))
    check("the published status marks the revised Dataset", status["datasets"].get(revised, {}).get("state") == "revised", json.dumps(status)[:300])

    # ---- reconciliation and evidence ----------------------------------------------------------------------------------------
    updates = [read_update(w.lib, topic_id, update1), read_update(w.lib, topic_id, update2)]
    rec = reconcile(fx, updates, list(range(1, 21)))
    (out / "coverage-reconciliation.json").write_text(json.dumps(rec, indent=2, ensure_ascii=False))
    lines = ["| Sample | T (K) | ω | devices | expected | SpinLab | figures | reason |", "|---|---|---|---|---|---|---|---|"]
    for row in rec["rows"]:
        lines.append(f"| {row['sample']} | {row['temperatureK']:g} | {row['harmonic']} | {', '.join(row.get('devices') or [])} | {row['expected']} | {row['state']} | "
                     f"{row.get('figures', '')} | {(row.get('reason') or '')[:110]} |")
    (out / "coverage-reconciliation.md").write_text("\n".join(lines) + "\n")
    check(f"coverage reconciled against the synthetic data: {rec['expectedCombinations']} combinations, each a figure or a reason",
          not rec["problems"] and rec["expectedCombinations"] == len(rec["rows"]), "; ".join(rec["problems"][:5]))

    sizes = figure_sizes(w, fx, topic_id, [update1, update2])
    (out / "sizes.json").write_text(json.dumps(sizes, indent=2))
    check("figures are PNG images drawn in this run (not prepared pictures)", sizes["pngSignatureOK"] and sizes["figures"] > 100, str(sizes["figures"]))

    # ---- week 1 link unchanged byte for byte, Library records untouched ----------------------------------------------------
    whole2 = w.whole_publish()
    check("the ordinary whole-Library publish still works and keeps public/research", whole2.returncode == 0, (whole2.stdout + whole2.stderr)[-500:])
    git("pull", "-q", "origin", "main", cwd=w.checkout, check_rc=False)
    remote_files = set(git("ls-tree", "-r", "--name-only", "main", cwd=w.remote).split())
    check("public/research is still on the site after the whole publish", f"{RESEARCH}/{topic_id}/topic.json" in remote_files and f"{RESEARCH}/index.json" in remote_files)
    now = {p: sha(w.site.get(p)) for p in week1_files}
    check("week 1's update, figures and curve files are byte-identical on the site", now == week1_files)
    after_tree = tree_hashes(w.lib)
    changed = sorted(k for k in set(after_revise_tree) | set(after_tree) if after_revise_tree.get(k) != after_tree.get(k))
    check("Notes, Sample Results, raw files and unrelated Library records are byte-identical (outside records/research)", not changed, str(changed[:8]))
    sample_files = [k for k in before_tree if k.endswith("sample.json")]
    check("Sample records (Notes, Results) are byte-identical to before the first command", all(before_tree[k] == after_tree.get(k) for k in sample_files) and sample_files)
    only_expected = {k for k in set(before_tree) | set(after_tree) if before_tree.get(k) != after_tree.get(k)}
    # Only what the deliberate correction of one Dataset (and its Source) rewrites may differ: storage and assets of every
    # other Dataset and Source are compared byte for byte too.
    revised_source = next(d["sourceID"] for d in fx["datasets"] if d["datasetID"] == revised)
    unexpected = [k for k in only_expected if revised not in k and revised_source not in k
                  and not k.startswith("index/") and "_spinlab" not in k]
    check("from the start to the end only the deliberate Dataset correction changed the Library", not unexpected, str(sorted(unexpected)[:8]))

    # ---- pages in real headless Chrome ------------------------------------------------------------------------------------------
    pages = {"site": w.site.url, "topic1": topic_id, "topic2": topic2, "week1": update1, "week2": update2, "week4": update4, "week3": update3,
             "revisedDataset": revised, "sample1": fx["samples"][0]["uid"], "sample1Name": fx["samples"][0]["name"], "sampleIDs": [s["uid"] for s in fx["samples"]],
             "names": [s["name"] for s in fx["samples"][:20]], "figureEvidenceSample": fx["samples"][1]["uid"]}
    (out / "page-input.json").write_text(json.dumps(pages, indent=2))
    page = subprocess.run(["node", str(ROOT / "scripts/research_e2e_pages.mjs"), str(out / "page-input.json"), str(w.shots)],
                          capture_output=True, text=True, timeout=900, cwd=ROOT)
    (out / "pages.log").write_text(page.stdout + page.stderr)
    check("pages in real headless Chrome at phone and computer size (finding → figure → Dataset, coverage 1–20, week 2 alone, side by side, Sample links, Library)",
          page.returncode == 0 and "RESEARCH_E2E_PAGES_PASS" in page.stdout, (page.stdout + page.stderr)[-900:])
    harmonic_batch(w, fx, agent, topic_id, week1_files, pages, out)
    tool_result_alone(w, fx, topic_id, week1_files)
    library_check = subprocess.run([sys.executable, str(ROOT / "scripts/check_web_library_page.py"), "--output-dir", str(w.deploy / "public")],
                                   capture_output=True, text=True, timeout=600)
    (out / "library-compare-check.log").write_text(library_check.stdout + library_check.stderr)
    check("the existing Library and Compare pages still work (scripts/check_web_library_page.py)", library_check.returncode == 0, (library_check.stdout + library_check.stderr)[-500:])

    # ---- one topic over several sessions, in a Library of its own without a publish target ---------------------------------------
    import research_e2e_handoff
    research_e2e_handoff.run(World(out / "handoff", True, False))

    # ---- measured time -----------------------------------------------------------------------------------------------------------
    total = time.monotonic() - started
    (out / "timings.json").write_text(json.dumps({"build": "debug build of the product", "commands": w.timings, "totalSeconds": round(total, 1),
                                                    "note": "measured with nothing else of the harness running; the machine's other load is not controlled"}, indent=2))
    unverified += [
        "Measurement files were imported into the synthetic Library by the fixture (the same Library code the Inbox uses: ingest and standardize), not by "
        "`--inbox-agent apply`; the Inbox preview, matching and archive steps are not part of this run.",
        "Real Cloudflare/Pages hosting, its access control and the real site's caching were not involved; the site is a local server over the remote's branch.",
        "The hidden app process is the debug build of the real app, not the installed /Applications build; no window was looked at or driven.",
        "Real measurement data, real Samples and the real Library were not used; all numbers are invented.",
        "Chrome was Google Chrome headless on this machine only; Safari and real phones were not tried (390×844 and 1440×900 emulation).",
        "Timings are of a debug build on a 16 GB machine; a release build was not measured.",
    ]
    (out / "unverified.md").write_text("# Not verified\n\n" + "\n".join(f"- {u}" for u in unverified) + "\n")
    lines = ["# Research request end-to-end", ""] + [f"- {'PASS' if ok else 'FAIL'} {n}" + (f" — {d}" if d and not ok else "") for n, ok, d in CHECKS]
    (out / "summary.md").write_text("\n".join(lines) + "\n")
    failed = [c for c in CHECKS if not c[1]]
    print(f"\n{len(CHECKS) - len(failed)}/{len(CHECKS)} checks passed; evidence in {out}", flush=True)
    return 1 if failed else 0


def harmonic_batch(w: World, fx: dict, agent: Agent, topic_id: str, week1_files: dict[str, str], pages: dict, out: Path) -> None:
    """One Sample with three device angles, submitted once: what Workbench writes is what the published page reads."""
    batch = fx["samples"][20]
    report = agent.analysis([21], "analyze-harmonic-batch")
    evidence = [agent.evidence(report, 21, "e1", device="0deg", temperature=70), agent.evidence(report, 21, "e2", device="60deg", temperature=70)]
    draft = agent.draft(
        {"id": topic_id}, "newMeasurement", "Three angles: the 60° device has the smaller 3ω loop",
        "At 70 K the 3ω loop of the 60° device is half that of the 0° device. One Sample was measured.",
        [{"id": "c1", "text": "At 70 K the 3ω X loop at 60° is smaller than at 0°.", "state": "supported", "change": "new",
          "scope": "70 K, 2 mA", "limits": ["one Sample"], "evidence": ["e1", "e2"]}],
        {"known": [{"claimID": "c1"}], "next": ["Measure a second Sample."]}, evidence)
    path = w.tmp / "draft-harmonic.json"
    path.write_text(json.dumps(draft, ensure_ascii=False))
    words = ["topics", "submit", "--draft", str(path), "--sample", batch["uid"], "--views", "processed", "--library", str(w.lib)]
    rc, r, _ = w.spin("submit-harmonic-batch", *words)
    check("harmonic batch: one submit saves, publishes and verifies the page", bool(r) and rc == 0 and r["state"] == "pageVerified"
          and r.get("syncState") == "pageReadable", json.dumps(r)[:500])
    update = read_update(w.lib, topic_id, r["updateID"])
    base = w.lib / "records/research" / topic_id / "updates" / r["updateID"]
    reports = {(round(f["temperatureK"]), f["harmonic"]): json.loads((base / f["data"]).read_text())["harmonicReport"] for f in update["figures"]}
    angles = {k: [t["device"] for t in v["traces"]] for k, v in reports.items()}
    check("harmonic batch: every angle is in one file per temperature and harmonic, 0° first", len(reports) == 12
          and all(angles[(t, h)] == ["0deg", "30deg", "60deg"] for t in (30, 70) for h in (1, 2, 3)), str(angles))
    groups: dict[int, set[str]] = {}
    for f in update["figures"]:
        groups.setdefault(round(f["temperatureK"]), set()).add(json.dumps(f["conditions"].get("group"), sort_keys=True))
    check("harmonic batch: the three harmonics of one temperature carry one recorded condition", len(groups) == 4
          and all(len(g) == 1 and "null" not in g for g in groups.values()), str(groups))
    difference = {tuple(p["devices"]): p for p in reports[(70, 3)]["pairs"]}[("0deg", "60deg")]["deltaVolts"]
    check("harmonic batch: the difference is 60° minus 0° although 60° was stored first", difference < 0, str(difference))
    commits = git("rev-list", "--count", "main", cwd=w.remote)
    rc, again, _ = w.spin("submit-harmonic-batch-again", *words)
    index = json.loads(git("show", f"main:{RESEARCH}/index.json", cwd=w.remote))
    listed = [u if isinstance(u, str) else u["id"] for t in index["topics"] if t["id"] == topic_id for u in t["updates"]]
    check("harmonic batch: the same request again adds no update and no commit", bool(again) and rc == 0 and again["updateID"] == r["updateID"]
          and again["save"]["state"] == "alreadyStored" and git("rev-list", "--count", "main", cwd=w.remote) == commits
          and listed.count(r["updateID"]) == 1, json.dumps(again)[:400])
    check("harmonic batch: week 1 is still byte-identical on the site", {p: sha(w.site.get(p)) for p in week1_files} == week1_files)
    (out / "page-input-harmonic.json").write_text(json.dumps({**pages, "harmonic": r["updateID"], "harmonicSample": batch["uid"]}, indent=2))
    page = subprocess.run(["node", str(ROOT / "scripts/research_e2e_pages.mjs"), str(out / "page-input-harmonic.json"), str(w.shots)],
                          capture_output=True, text=True, timeout=600, cwd=ROOT)
    (out / "pages-harmonic.log").write_text(page.stdout + page.stderr)
    check("harmonic batch: the page draws Workbench's own files at phone and computer size", page.returncode == 0
          and "RESEARCH_E2E_PAGES_PASS" in page.stdout, (page.stdout + page.stderr)[-900:])


def tool_result_alone(w: World, fx: dict, topic_id: str, week1_files: dict[str, str]) -> None:
    """From the name of a Sample to the page: SpinLab analyses the symmetry, cannot judge it from three angles, and the result goes
    into the topic without a draft."""
    batch = fx["samples"][20]
    rc, answer, _ = w.spin("tool-symmetry-sample", "tool", "symmetry", "--sample", batch["name"], "--harmonic", "3", "--temperature", "70", "--library", str(w.lib))
    results = (answer or {}).get("results") or []
    check("tool result: a Sample is analysed by its name, and three angles are not enough to judge", rc == 0 and len(results) == 1
          and results[0]["state"] == "cannotJudge" and "harmonic 3" in results[0]["conditions"] and results[0]["sampleUID"] == batch["uid"], json.dumps(answer, ensure_ascii=False)[:500])
    tool_id = results[0]["id"] if results else ""
    before = read_update(w.lib, topic_id, latest_update(w, topic_id))
    words = ["topics", "submit", "--topic", topic_id, "--tool-result", tool_id, "--library", str(w.lib)]
    rc, r, _ = w.spin("submit-tool-result", *words)
    check("tool result: one command adds it to the topic, publishes it and verifies the page", bool(r) and rc == 0 and r["state"] == "pageVerified"
          and r["save"]["state"] == "saved" and r.get("syncState") == "pageReadable", json.dumps(r, ensure_ascii=False)[:500])
    update = read_update(w.lib, topic_id, r["updateID"])
    check("tool result: SpinLab wrote it all, and the judgement of the topic stands as before", update["author"]["kind"] == "spinlab" and not update["claims"]
          and update["synthesis"] == before["synthesis"] and [t["id"] for t in update["toolResults"]] == [tool_id])
    online = json.loads(w.site.get(f"research/{topic_id}/updates/{r['updateID']}/update.json"))
    check("tool result: the site has the answer in the tool's own words", online["toolResults"][0]["state"] == "cannotJudge"
          and online["toolResults"][0]["summary"] == results[0]["summary"], json.dumps(online["toolResults"], ensure_ascii=False)[:400])
    commits = git("rev-list", "--count", "main", cwd=w.remote)
    rc, again, _ = w.spin("submit-tool-result-again", *words)
    check("tool result: the same command again adds nothing", bool(again) and rc == 0 and again["save"]["state"] == "alreadyStored" and again["updateID"] == r["updateID"]
          and git("rev-list", "--count", "main", cwd=w.remote) == commits, json.dumps(again)[:400])
    rc, unknown, _ = w.spin("submit-tool-result-unknown", "topics", "submit", "--topic", topic_id, "--tool-result", "sym-00000000", "--library", str(w.lib))
    check("tool result: one this Mac does not have is refused, with the way to calculate it", rc != 0 and "--sample" in json.dumps((unknown or {}).get("save")), json.dumps(unknown)[:400])
    check("tool result: week 1 is still byte-identical on the site", {p: sha(w.site.get(p)) for p in week1_files} == week1_files)


def latest_update(w: World, topic: str) -> str:
    return json.loads((w.lib / "records/research" / topic / "topic.json").read_text())["updateIDs"][-1]


def published_files(w: World, topic: str, update: str) -> list[str]:
    base = w.lib / "records/research" / topic / "updates" / update
    files = [f"research/{topic}/updates/{update}/{p.relative_to(base).as_posix()}" for p in sorted(base.rglob("*")) if p.is_file()]
    return files


def figure_sizes(w: World, fx: dict, topic: str, updates: list[str]) -> dict:
    names = {s["uid"]: s["n"] for s in fx["samples"]}
    long_samples = {2, 12}
    groups: dict[str, dict[str, int]] = {"2001-row sweeps (Samples 2 and 12)": {"images": 0, "imageBytes": 0, "dataBytes": 0},
                                         "41-row sweeps (all other Samples)": {"images": 0, "imageBytes": 0, "dataBytes": 0}}
    signature = True
    total_figures = 0
    for update_id in updates:
        update = read_update(w.lib, topic, update_id)
        base = w.lib / "records/research" / topic / "updates" / update_id
        for figure in update["figures"]:
            total_figures += 1
            image = (base / figure["image"]).read_bytes()
            data = (base / figure["data"]).stat().st_size
            signature = signature and image[:4] == b"\x89PNG"
            group = groups["2001-row sweeps (Samples 2 and 12)" if names.get(figure["sampleUID"]) in long_samples else "41-row sweeps (all other Samples)"]
            group["images"] += 1
            group["imageBytes"] += len(image)
            group["dataBytes"] += data
    for group in groups.values():
        n = max(group["images"], 1)
        group["averageImageBytes"] = group["imageBytes"] // n
        group["averageDataBytes"] = group["dataBytes"] // n
    return {"figures": total_figures, "pngSignatureOK": signature, "groups": groups}


if __name__ == "__main__":
    from research_e2e import main  # one module, one list of checks, also for research_e2e_handoff
    sys.exit(main())
