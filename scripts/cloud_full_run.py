#!/usr/bin/env python3
"""The full Swift run and the research end-to-end test on a GitHub Mac, for a session that cannot do them itself.

`./scripts/run_full_tests.sh --final` uses it through scripts/test_machine_guard.py. It starts Cloud Test
(.github/workflows/cloud-test.yml) on the pull request's branch and waits for the result. Started again
on the same commit it goes on with the run that exists, so a session that was cut off loses nothing.

- Without Swift: run().
- On Jack's Mac, while another task holds it: SecondQueue. The run waits for a GitHub Mac as well, and
  whichever comes first does it. The other one is given up.
- A few tests read real AFM files that only Jack's Mac has (Tests/SpinLabAppTests/Support/JacksMacTrait.swift). A
  change to AFM code therefore passes only with a full run started there; run() refuses it. Any other change does
  not need them, and a GitHub Mac names them as not run.

    python3 scripts/cloud_full_run.py acceptance

starts what this commit needs from GitHub's Macs: the full Swift run and the research end-to-end test where
scripts/delivery_checks requires them, on one Mac when it requires both. It also looks after the required Controls
Contract check. A suite that already has a pass is not started again, whether at GitHub, on Jack's Mac or in one run of several
pull requests (scripts/required_tests.py). At the end it lists every required test, and any without such a pass fails.

    python3 scripts/cloud_full_run.py research-e2e

does scripts/research_e2e.py alone. Both are for a session that cannot do it itself. Exit code 0 only when everything
passed; for the research test that means that the run says that every one of its checks passed.

Waiting for a Mac (Asking): GitHub looks for a free one when a job is new and then only every 5 minutes, and gives up
after 15. So a job that has none after a minute is cancelled and asked for again, in the same run.
"""
from __future__ import annotations

import importlib.util
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from importlib.machinery import SourceFileLoader
from pathlib import Path

import ci_mac
from run_tests_in_parallel import NOT_RUN

WORKFLOW = "actions/workflows/cloud-test.yml"

@dataclass(frozen=True)
class Suite:
    title: str  # run-name in cloud-test.yml
    filter: str  # the input that starts it


SWIFT = Suite("Full Swift run", "ALL")
RESEARCH = Suite("Research end-to-end", "RESEARCH_E2E")
BOTH = Suite("Full Swift run and research end-to-end", "ALL+RESEARCH_E2E")  # at the same time on one Mac
JOB = "Cloud Test"  # the job that builds and runs Swift tests
# What the `.onJacksMac` tests check.
MAC_AREAS = re.compile(r"^(Sources|Tests)/.*(AFM|IBW)")
CHECK_WORKFLOW = "actions/workflows/controls-contract-guard.yml"
CHECK_JOB = "Controls Contract checks (GitHub Mac)"
AFM_REFUSAL = ("This changes AFM code, whose tests read real files that only Jack's Mac has, so a GitHub Mac cannot "
               "pass it. NOT VERIFIED until ./scripts/run_full_tests.sh --final has passed for this commit on his Mac.")
POLL = 10
ASK_AGAIN = 60  # a Mac comes within seconds of a look or not at that look
MAX_ASKS = 40  # about an hour; GitHub allows 50 attempts of a run


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout.strip()


def changed_files(head: str, base: str | None = None) -> list[str]:
    return git("diff", "--name-only", "--no-renames", base or git("merge-base", "origin/main", head), head).splitlines()


def needs_jacks_mac(head: str, base: str | None = None) -> bool:
    return any(map(MAC_AREAS.search, changed_files(head, base)))


def next_step(job: dict | None) -> str:
    """`passed`, `failed`, `unneeded` (skipped by its own rule), `wait`, or `again` (it ended without a Mac)."""
    if job is None:
        return "wait"
    if job["conclusion"] == "skipped":
        return "unneeded"
    if ci_mac.got_no_github_mac(job):
        return "again" if job["status"] == "completed" else "wait"
    if job["status"] != "completed":
        return "wait"
    return "passed" if job["conclusion"] == "success" else "failed"


def pushed_branch(head: str) -> str | None:
    """A branch of this repository that ends at ``head``: GitHub runs branches, not commits."""
    for pull in ci_mac.api(f"commits/{head}/pulls"):
        if pull["state"] == "open" and pull["head"]["sha"] == head and (pull["head"]["repo"] or {}).get("full_name") == ci_mac.REPO:
            return pull["head"]["ref"]
    branch = git("branch", "--show-current")
    refs = ci_mac.api(f"git/matching-refs/heads/{branch}") if branch else []
    return branch if any(r["ref"] == f"refs/heads/{branch}" and r["object"]["sha"] == head for r in refs) else None


def runs_of(head: str) -> list[dict]:
    """The runs of Cloud Test that were started by hand on this commit, newest first."""
    runs = ci_mac.api(f"{WORKFLOW}/runs?event=workflow_dispatch&head_sha={head}&per_page=100")["workflow_runs"]
    return sorted(runs, key=lambda r: -r["id"])


def full_runs(head: str, suite: Suite = SWIFT) -> list[dict]:
    """The runs of this commit at GitHub that count, newest first: no full Swift run for AFM code. A run of both
    suites counts for each."""
    return [] if suite is not RESEARCH and needs_jacks_mac(head) else suite_runs(head, suite)


def suite_runs(head: str, suite: Suite) -> list[dict]:
    titles = {f"{s.title} (github)" for s in (suite, BOTH)}
    return [r for r in runs_of(head) if r["display_title"] in titles]


def dispatch(branch: str, suite: Suite = SWIFT) -> None:
    ci_mac.api(f"{WORKFLOW}/dispatches", "-X", "POST", "-f", f"ref={branch}", "-f", f"inputs[filter]={suite.filter}")


def start(head: str, suite: Suite = SWIFT) -> dict:
    """Dispatch Cloud Test and return the run it became."""
    branch = pushed_branch(head)
    if branch is None:
        raise ValueError(f"Push {head[:8]} to a branch of {ci_mac.REPO} first: GitHub can only test what it has.")
    known = {r["id"] for r in full_runs(head, suite)}
    dispatch(branch, suite)
    for _ in range(30):
        time.sleep(5)
        if new := [r for r in full_runs(head, suite) if r["id"] not in known]:
            print(f"[tests] {suite.title} on a GitHub Mac: {new[0]['html_url']}", flush=True)
            return new[0]
    raise ValueError(f"GitHub started no run of {head[:8]}. Is it pushed to {branch}?")


def job_of(run: dict, name: str = JOB) -> dict | None:
    """The job of the newest attempt. None while it does not exist yet."""
    return next((j for j in ci_mac.api(f"actions/runs/{run['id']}/jobs")["jobs"] if j["name"] == name), None)


def cancel(run: dict) -> None:
    ci_mac.api(f"actions/runs/{run['id']}/cancel", "-X", "POST")


class Asking:
    """Keeps asking GitHub for a Mac for one run. look() is called again and again."""
    def __init__(self, head: str):
        self.head, self.asks, self.attempt, self.since = head, 1, None, 0.0

    def look(self, run: dict, job: dict | None) -> str:
        """next_step(), after asking again when it is time. `none` when it has asked MAX_ASKS times."""
        step = next_step(job)
        if step == "wait" and job and not job["runner_id"]:
            if job["run_attempt"] != self.attempt:
                self.attempt, self.since = job["run_attempt"], time.monotonic()
            elif time.monotonic() - self.since >= ASK_AGAIN:
                self.still_the_branch()
                cancel(run)  # the next look finds it ended without a Mac
        elif step == "again":
            if self.asks >= MAX_ASKS:
                return "none"
            self.still_the_branch()
            # The other jobs of a cancelled run may take a moment to end, and a new attempt to be listed.
            if ci_mac.api(f"actions/runs/{run['id']}")["status"] == "completed":
                self.asks += 1
                ci_mac.api(f"actions/runs/{run['id']}/rerun-failed-jobs", "-X", "POST")
            return "wait"
        return step

    def still_the_branch(self) -> None:
        """A new attempt for an old commit would cancel the run of the new one: a branch has one group."""
        if pushed_branch(self.head) is None:
            raise ValueError(f"Push {self.head[:8]} to a branch of {ci_mac.REPO} first: it is not the end of one any more.")


def rerun(run: dict) -> str:
    return f"gh api -X POST repos/{ci_mac.REPO}/actions/runs/{run['id']}/rerun-failed-jobs"


def test_lines(job: dict) -> list[str]:
    """What run_tests_in_parallel.py reported in a job."""
    command = ["gh", "api", f"repos/{ci_mac.REPO}/actions/jobs/{job['id']}/logs"]
    read = {"capture_output": True, "text": True, "errors": "replace"}
    # The log has colour codes. gh 2.105 refuses to print them without this flag, and an older gh does not know it.
    done = subprocess.run([*command, "--allow-escape-sequences"], **read)
    if "unknown flag" in done.stderr:
        done = subprocess.run(command, **read)
    done.check_returncode()
    log = done.stdout
    return [line.split(" ", 1)[-1] for line in log.splitlines() if re.match(r"\S+Z \[tests\] ", line)]


def every_check_passed(lines: list[str]) -> bool:
    """Whether research_e2e.py counted its checks and all of them passed. A green job alone does not say so."""
    counts = [m for line in lines if (m := re.search(r"(\d+)/(\d+) checks passed", line))]
    return len(counts) == 1 and counts[0][1] == counts[0][2] != "0" and not any(line.startswith("[tests] FAIL") for line in lines)


def run(head: str, suite: Suite = SWIFT) -> int:
    """The whole run for a session that cannot do it itself."""
    if suite is SWIFT and needs_jacks_mac(head):
        raise ValueError(AFM_REFUSAL)
    known = full_runs(head, suite)
    return follow(head, known[0] if known else start(head, suite), suite)


def follow(head: str, current: dict, suite: Suite = SWIFT) -> int:
    """Wait for a run and report its result."""
    return follow_all(head, [(suite, current)])


def follow_all(head: str, runs: list[tuple[Suite | None, dict]]) -> int:
    """Wait for several runs side by side and report each as it ends. The suite None is the required check."""
    waiting = []
    for suite, run in runs:
        print(f"[tests] waiting for {run['html_url']}", flush=True)
        waiting.append((suite, run, Asking(head), []))
    status = 0
    while waiting:
        for item in list(waiting):
            suite, run, asking, said = item
            job = job_of(run, JOB if suite else CHECK_JOB)
            step = asking.look(run, job)
            if suite is None and step in ("passed", "unneeded"):
                step = whole_check(run, step)
            if step != "wait":
                waiting.remove(item)
                status |= report(head, suite, run, job, step)
            elif job and job["runner_id"] and not said:
                said.append(True)
                print(f"[tests] {title(suite)} has a Mac (asked {asking.asks} times). If this command is cut off, start it "
                      "again: it goes on with this run", flush=True)
        if waiting:
            time.sleep(POLL)
    return status


def whole_check(run: dict, step: str) -> str:
    """The required check also needs its Linux jobs, and a Mac job is skipped both when no Mac is needed and when the
    decision about that failed. So the result of the whole run counts."""
    now = ci_mac.api(f"actions/runs/{run['id']}")
    if now["status"] != "completed":
        return "wait"
    return step if now["conclusion"] == "success" else "failed"


def title(suite: Suite | None) -> str:
    return suite.title if suite else CHECK_JOB


def report(head: str, suite: Suite | None, run: dict, job: dict, step: str) -> int:
    """Print the result of a run that ended. 0 only for a pass."""
    if step == "none":
        print(f"[tests] NOT VERIFIED: no GitHub Mac came free for {title(suite)} in {MAX_ASKS} tries. Start this command again "
              "later.", flush=True)
        return 1
    if suite and step == "unneeded":
        print(f"[tests] NOT VERIFIED: GitHub skipped {title(suite)}: {run['html_url']}", flush=True)
        return 1
    lines = test_lines(job) if suite else []
    if step == "failed":
        print("\n".join(lines))
        print(f"[tests] {title(suite)} failed: {run['html_url']}\n[tests] after classifying the failure, repeat it on this "
              f"commit with: {rerun(run)}", flush=True)
        return 1
    if suite is not None and suite is not SWIFT:
        print("\n".join(lines))
        if not every_check_passed(lines):
            print(f"[tests] NOT VERIFIED: the job is green but does not show that every check passed: {run['html_url']}", flush=True)
            return 1
    print("\n".join(line for line in lines if " tests ran" in line or "opt-in" in line or NOT_RUN in line))
    print(f"[tests] {title(suite)} of {head} {'passed' if step == 'passed' else 'is not needed'}: {run['html_url']}", flush=True)
    return 0


def needed_suites(checks: list) -> list[Suite]:
    """What the minimum check list (scripts/delivery_checks) wants from a Mac."""
    swift = ["./scripts/run_full_tests.sh", "--final"] in checks
    research = any(isinstance(c, dict) and c["id"] == "research-e2e" and c["required"] for c in checks)
    return [suite for suite, needed in ((SWIFT, swift), (RESEARCH, research)) if needed]


def minimum_checks(head: str, base: str | None = None) -> list:
    loader = SourceFileLoader("delivery_checks", str(Path(__file__).resolve().parent / "delivery_checks"))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    sys.dont_write_bytecode = True
    loader.exec_module(module)
    return module.minimum(base or git("merge-base", "origin/main", head), head)


def acceptance(head: str, needed: list[Suite]) -> int:
    """Everything this commit needs from GitHub's Macs."""
    status, runs = 0, []
    if SWIFT in needed and needs_jacks_mac(head):
        status = 1
        print(f"[tests] {AFM_REFUSAL}", flush=True)
        needed = [suite for suite in needed if suite is not SWIFT]
    if len(needed) == 2 and not any(full_runs(head, suite) for suite in needed):
        needed = [BOTH]
    checks = ci_mac.api(f"{CHECK_WORKFLOW}/runs?event=pull_request&head_sha={head}&per_page=100")["workflow_runs"]
    if checks:
        runs.append((None, max(checks, key=lambda r: r["id"])))
    else:
        status = 1
        print(f"[tests] NOT VERIFIED: GitHub has no Controls Contract run for {head[:8]}. Is the pull request Ready?", flush=True)
    for suite in needed:
        known = full_runs(head, suite)
        run = known[0] if known else start(head, suite)
        if all(run["id"] != other["id"] for _, other in runs):  # one run of both suites
            runs.append((BOTH if run["display_title"].startswith(BOTH.title) else suite, run))
    return status | follow_all(head, runs)


def accept(head: str) -> int:
    """`acceptance`: start what has no pass yet, then ask for the evidence of every required test."""
    import required_tests

    before = {r.test: r.state for r in required_tests.of_head(head)}
    missing = [suite for suite in needed_suites(minimum_checks(head))
               if before.get(next(t for t, s in required_tests.CLOUD.items() if s is suite)) != required_tests.PASSED]
    status = acceptance(head, missing)
    results = required_tests.of_head(head)
    print("\n".join(f"[tests] {result}" for result in results), flush=True)
    if required_tests.gaps(results):
        print("[tests] NOT VERIFIED: a required test has no pass that can be checked. Do not call this commit accepted.", flush=True)
        return 1
    return status


class SecondQueue:
    """The place in GitHub's queue of a full run that also waits for this Mac.

    poll() is called again and again while the Mac is busy. It says True once a GitHub Mac has the run; the
    caller then stops waiting here and calls result(). give_up() cancels the run when this Mac came first.
    Every look asks GitHub afresh, so a run started by an earlier, cut-off command counts too. A GitHub
    problem only means waiting for this Mac, as without a second queue.
    """
    def __init__(self, head: str):
        self.head, self.branch, self.current = head, None, None
        self.asking, self.started, self.next_look, self.said = Asking(head), False, 0.0, set()

    def say(self, text: str) -> None:
        if text not in self.said:
            self.said.add(text)
            print(f"[tests] {text}", flush=True)

    def running(self) -> bool:
        """Whether a GitHub Mac works on this commit or has passed it. A run without a Mac is asked for again."""
        for run in full_runs(self.head):
            job = job_of(run)
            if next_step(job) == "failed":
                continue
            self.current = run
            if self.started and self.asking.look(run, job) == "none":
                self.say("no GitHub Mac came free: waiting for this Mac only")
            return bool(job and job["runner_id"])
        self.current = None
        return False

    def look(self, start: bool) -> bool:
        try:
            with ci_mac.one_try():
                if self.running():
                    return True
                if start and not self.started:
                    self.started = True
                    self.branch = None if needs_jacks_mac(self.head) else pushed_branch(self.head)
                    if self.branch:
                        if self.current is None:
                            dispatch(self.branch)
                        self.say("this Mac is busy: also waiting for a GitHub Mac, the first one free does the run")
                        self.next_look = time.monotonic() + 3 * POLL  # a new run takes a moment to be listed
        except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
            self.say(f"no second queue at GitHub for now ({type(error).__name__})")
        return False

    def poll(self) -> bool:
        if time.monotonic() < self.next_look:
            return False
        self.next_look = time.monotonic() + POLL
        return self.look(start=True)

    def give_up(self) -> None:
        if not self.branch:
            return
        for _ in range(4):  # a run that was started a moment ago is not listed yet
            self.look(start=False)
            if self.current or time.monotonic() >= self.next_look:
                break
            time.sleep(5)
        if self.current:
            try:
                cancel(self.current)
                print("[tests] this Mac came first: the run waiting at GitHub is cancelled", flush=True)
            except subprocess.CalledProcessError:
                print(f"[tests] could not cancel {self.current['html_url']}; its result is not needed", flush=True)
        self.branch = None

    def result(self) -> int:
        print("[tests] a GitHub Mac has this commit: not running it here", flush=True)
        return follow(self.head, self.current)


def main(args: list[str]) -> int:
    if args not in (["acceptance"], ["research-e2e"]):
        print(__doc__, file=sys.stderr)
        return 2
    import test_machine_guard

    try:
        head = test_machine_guard.candidate()
        test_machine_guard.require_review(head)
        if args == ["research-e2e"]:
            return run(head, RESEARCH)
        return accept(head)
    except (ValueError, subprocess.CalledProcessError) as error:
        print(f"[tests] NOT VERIFIED: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    import cloud_full_run  # the one copy that required_tests also imports

    sys.exit(cloud_full_run.main(sys.argv[1:]))
