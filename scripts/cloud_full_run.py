#!/usr/bin/env python3
"""The full Swift run and the research end-to-end test on a GitHub Mac, for a session that cannot do them itself.

`./scripts/run_full_tests.sh --final` uses it through scripts/test_machine_guard.py. It starts Cloud Test
(.github/workflows/cloud-test.yml) on the pull request's branch and waits for the result. Started again
on the same commit it goes on with the run that exists, so a session that was cut off loses nothing.

- Without Swift: run(). When GitHub gives a run up because no Mac came, it is started again a few times.
- On Jack's Mac, while another task holds it: SecondQueue. The run waits for a GitHub Mac as well, and
  whichever comes first does it. The other one is given up.
- A few tests read real AFM files that only Jack's Mac has (Tests/SpinLabAppTests/Support/JacksMacTrait.swift). A
  change to AFM code therefore passes only with a full run started there; run() refuses it. Any other change does
  not need them, and a GitHub Mac names them as not run.

    python3 scripts/cloud_full_run.py research-e2e

does scripts/research_e2e.py there, for a session that cannot start Chrome or an app. Exit code 0 only when the
run says that every one of its checks passed.
"""
from __future__ import annotations

import re
import subprocess
import sys
import time
from dataclasses import dataclass

import ci_mac
from run_tests_in_parallel import NOT_RUN

WORKFLOW = "actions/workflows/cloud-test.yml"

@dataclass(frozen=True)
class Suite:
    title: str  # run-name in cloud-test.yml
    filter: str  # the input that starts it


SWIFT = Suite("Full Swift run", "ALL")
RESEARCH = Suite("Research end-to-end", "RESEARCH_E2E")
JOB = "Cloud Test"  # the job that builds and runs Swift tests
# What the `.onJacksMac` tests check.
MAC_AREAS = re.compile(r"^(Sources|Tests)/.*(AFM|IBW)")
POLL = 20
MAX_STARTS = 4  # GitHub gives up a run that had no Mac for 15 minutes


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout.strip()


def changed_files(head: str) -> list[str]:
    return git("diff", "--name-only", "--no-renames", git("merge-base", "origin/main", head), head).splitlines()


def needs_jacks_mac(head: str) -> bool:
    return any(map(MAC_AREAS.search, changed_files(head)))


def next_step(job: dict | None) -> str:
    """`passed`, `failed`, `wait`, or `again` (GitHub gave up waiting for a Mac)."""
    if job is None:
        return "wait"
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
    """The runs of this commit at GitHub that count, newest first: no full Swift run for AFM code."""
    if suite is SWIFT and needs_jacks_mac(head):
        return []
    return [r for r in runs_of(head) if r["display_title"].startswith(suite.title)]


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


def job_of(run: dict) -> dict | None:
    """None while the job does not exist yet."""
    return next((j for j in ci_mac.api(f"actions/runs/{run['id']}/jobs")["jobs"] if j["name"] == JOB), None)


def cancel(run: dict) -> None:
    ci_mac.api(f"actions/runs/{run['id']}/cancel", "-X", "POST")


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
        raise ValueError("This changes AFM code, whose tests read real files that only Jack's Mac has, so a GitHub Mac cannot "
                         "pass it. NOT VERIFIED until ./scripts/run_full_tests.sh --final has passed for this commit on his Mac.")
    known = full_runs(head, suite)
    return follow(head, known[0] if known else start(head, suite), suite)


def follow(head: str, current: dict, suite: Suite = SWIFT) -> int:
    """Wait for a run and report its result."""
    print(f"[tests] waiting for {current['html_url']}", flush=True)
    said, starts = None, 1
    while True:
        job = job_of(current)
        step = next_step(job)
        if step == "again":
            if starts == MAX_STARTS:
                print(f"[tests] NOT VERIFIED: no GitHub Mac came free in {starts} tries. Start this command again later.", flush=True)
                return 1
            starts += 1
            print("[tests] no GitHub Mac came free: asking again", flush=True)
            current = start(head, suite)
        elif step != "wait":
            break
        elif job and job["status"] != said:
            said = job["status"]
            print(f"[tests] {said}. If this command is cut off, start it again: it goes on with this run", flush=True)
        time.sleep(POLL)
    lines = test_lines(job)
    if step == "failed":
        print("\n".join(lines))
        print(f"[tests] {suite.title} failed: {current['html_url']}\n[tests] after classifying the failure, repeat it on this "
              f"commit with: {rerun(current)}", flush=True)
        return 1
    if suite is RESEARCH:
        print("\n".join(lines))
        if not every_check_passed(lines):
            print(f"[tests] NOT VERIFIED: the job is green but does not show that every check passed: {current['html_url']}", flush=True)
            return 1
    print("\n".join(line for line in lines if " tests ran" in line or "opt-in" in line or NOT_RUN in line))
    print(f"[tests] {suite.title} of {head} passed: {current['html_url']}", flush=True)
    return 0


class SecondQueue:
    """The place in GitHub's queue of a full run that also waits for this Mac.

    poll() is called again and again while the Mac is busy. It says True once a GitHub Mac has the run; the
    caller then stops waiting here and calls result(). give_up() cancels the run when this Mac came first.
    Every look asks GitHub afresh, so a run started by an earlier, cut-off command counts too. A GitHub
    problem only means waiting for this Mac, as without a second queue.
    """
    def __init__(self, head: str):
        self.head, self.branch, self.current = head, None, None
        self.starts, self.next_look, self.said = 0, 0.0, set()

    def say(self, text: str) -> None:
        if text not in self.said:
            self.said.add(text)
            print(f"[tests] {text}", flush=True)

    def running(self) -> bool:
        """Whether a GitHub Mac works on this commit or has passed it. A run that still waits in GitHub's queue
        is listed too, but its job has no runner_id, so it does not count."""
        for run in full_runs(self.head):
            if run["status"] == "completed" and run["conclusion"] != "success":
                continue
            job = job_of(run)
            if job is None or ci_mac.GITHUB in job["labels"]:
                self.current = run
                return bool(job and job["runner_id"])
        self.current = None
        return False

    def look(self, start: bool) -> bool:
        try:
            with ci_mac.one_try():
                if self.running():
                    return True
                if start and self.current is None and self.starts < MAX_STARTS:
                    if self.starts == 0:
                        self.branch = None if needs_jacks_mac(self.head) else pushed_branch(self.head)
                    self.starts += 1
                    if self.branch:
                        dispatch(self.branch)
                        self.say("this Mac is busy: also waiting for a GitHub Mac, the first one free does the run")
                        self.next_look = time.monotonic() + 3 * POLL  # a new run takes a moment to be listed
                    else:
                        self.starts = MAX_STARTS
        except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
            self.say(f"no second queue at GitHub for now ({type(error).__name__})")
        return False

    def poll(self) -> bool:
        if time.monotonic() < self.next_look:
            return False
        self.next_look = time.monotonic() + POLL
        return self.look(start=True)

    def give_up(self) -> None:
        if not self.starts or not self.branch:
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
        self.starts, self.branch = MAX_STARTS, None

    def result(self) -> int:
        print("[tests] a GitHub Mac has this commit: not running it here", flush=True)
        return follow(self.head, self.current)


def main(args: list[str]) -> int:
    if args != ["research-e2e"]:
        print(__doc__, file=sys.stderr)
        return 2
    import test_machine_guard

    try:
        head = test_machine_guard.candidate()
        test_machine_guard.require_review(head)
        return run(head, RESEARCH)
    except (ValueError, subprocess.CalledProcessError) as error:
        print(f"[tests] NOT VERIFIED: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
