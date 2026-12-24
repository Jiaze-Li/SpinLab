#!/usr/bin/env python3
"""The full Swift run on a GitHub Mac, for a session without a Mac and for one whose Mac is busy.

`./scripts/run_full_tests.sh --final` uses it through scripts/test_machine_guard.py. It starts Cloud Test
(.github/workflows/cloud-test.yml) on the pull request's branch and waits for the result. Started again
on the same commit it goes on with the run that exists, so a session that was cut off loses nothing.

- Without Swift: run(). No GitHub Mac within ci_mac.WAIT seconds: the run moves to Jack's Mac.
- On Jack's Mac, while another task holds it: SecondQueue. The run waits for a GitHub Mac as well, and
  whichever comes first does it. The other one is given up.
- A few tests read real AFM files on Jack's Mac (Tests/SpinLabAppTests/Support/JacksMacTrait.swift). A change
  to AFM code runs only there. Any other change does not need them, and a GitHub Mac names them as not run.
"""
from __future__ import annotations

import datetime
import re
import subprocess
import time

import ci_mac
from run_tests_in_parallel import NOT_RUN

WORKFLOW = "actions/workflows/cloud-test.yml"
TITLE = "Full Swift run"  # run-name in cloud-test.yml
# What the `.onJacksMac` tests check.
MAC_AREAS = re.compile(r"^(Sources|Tests)/.*(AFM|IBW)")
POLL = 20
MACS = {"github": "a GitHub Mac", "mac": "Jack's Mac"}  # the runner input of cloud-test.yml


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout.strip()


def needs_jacks_mac(head: str) -> bool:
    base = git("merge-base", "origin/main", head)
    return any(map(MAC_AREAS.search, git("diff", "--name-only", "--no-renames", base, head).splitlines()))


def next_step(job: dict | None, now: datetime.datetime) -> str:
    """`passed`, `failed`, `wait`, or `move` (no GitHub Mac came, or GitHub gave up waiting for one)."""
    if job is None:
        return "wait"
    if ci_mac.got_no_github_mac(job):
        waited = (now - datetime.datetime.fromisoformat(job["created_at"])).total_seconds()
        return "move" if job["status"] == "completed" or waited >= ci_mac.WAIT else "wait"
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


def full_runs(head: str) -> list[dict]:
    """The full runs of this commit that count, newest first: for AFM code only those on Jack's Mac."""
    runs = ci_mac.api(f"{WORKFLOW}/runs?event=workflow_dispatch&head_sha={head}&per_page=100")["workflow_runs"]
    title = f"{TITLE} (mac)" if needs_jacks_mac(head) else TITLE
    return sorted((r for r in runs if r["display_title"].startswith(title)), key=lambda r: -r["id"])


def dispatch(branch: str, runner: str) -> None:
    ci_mac.api(f"{WORKFLOW}/dispatches", "-X", "POST", "-f", f"ref={branch}",
               "-f", "inputs[filter]=ALL", "-f", f"inputs[runner]={runner}")


def start(branch: str, head: str, runner: str) -> dict:
    known = {r["id"] for r in full_runs(head)}
    dispatch(branch, runner)
    for _ in range(30):
        time.sleep(5)
        if new := [r for r in full_runs(head) if r["id"] not in known]:
            print(f"[tests] full run on {MACS[runner]}: {new[0]['html_url']}", flush=True)
            return new[0]
    raise ValueError(f"GitHub started no full run of {head[:8]}. Is it pushed to {branch}?")


def job_of(run: dict) -> dict | None:
    jobs = ci_mac.api(f"actions/runs/{run['id']}/jobs")["jobs"]
    return jobs[0] if jobs else None


def cancel(run: dict) -> None:
    ci_mac.api(f"actions/runs/{run['id']}/cancel", "-X", "POST")


def test_lines(job: dict) -> list[str]:
    """What run_tests_in_parallel.py reported in a job."""
    log = subprocess.run(["gh", "api", f"repos/{ci_mac.REPO}/actions/jobs/{job['id']}/logs"],
                         capture_output=True, text=True, errors="replace", check=True).stdout
    return [line.split(" ", 1)[-1] for line in log.splitlines() if re.match(r"\S+Z \[tests\] ", line)]


def run(head: str) -> int:
    """The whole run for a session without Swift."""
    if known := full_runs(head):
        return follow(head, known[0])
    branch = pushed_branch(head)
    if branch is None:
        raise ValueError(f"Push {head[:8]} to a branch of {ci_mac.REPO} first: GitHub can only test what it has.")
    if needs_jacks_mac(head):
        print("[tests] this changes AFM code, whose real files are on Jack's Mac", flush=True)
        return follow(head, start(branch, head, "mac"))
    return follow(head, start(branch, head, "github"))


def follow(head: str, current: dict) -> int:
    """Wait for a run and report its result."""
    print(f"[tests] waiting for {current['html_url']}", flush=True)
    said = None
    while True:
        job = job_of(current)
        step = next_step(job, datetime.datetime.now(datetime.timezone.utc))
        if step == "move":
            print("[tests] no GitHub Mac came free: moving to Jack's Mac", flush=True)
            branch = pushed_branch(head)
            if branch is None:
                raise ValueError(f"No branch ends at {head[:8]} any more. Replan verification on the current commit.")
            if job["status"] != "completed":
                cancel(current)
            current = start(branch, head, "mac")
        elif step != "wait":
            break
        elif job and job["status"] != said:
            said = job["status"]
            print(f"[tests] {said}. If this command is cut off, start it again: it goes on with this run", flush=True)
        time.sleep(POLL)
    lines = test_lines(job)
    if step == "failed":
        print("\n".join(lines))
        print(f"[tests] the full run failed: {current['html_url']}\n[tests] after classifying the failure, repeat it on this "
              f"commit with: gh api -X POST repos/{ci_mac.REPO}/actions/runs/{current['id']}/rerun-failed-jobs", flush=True)
        return 1
    print("\n".join(line for line in lines if " tests ran" in line or "opt-in" in line or NOT_RUN in line))
    print(f"[tests] full run of {head} passed: {current['html_url']}", flush=True)
    return 0


class SecondQueue:
    """The place in GitHub's queue of a full run that also waits for this Mac.

    poll() is called again and again while the Mac is busy. It says True once a GitHub Mac has the run; the
    caller then stops waiting here and calls result(). give_up() cancels the run when this Mac came first.
    Every look asks GitHub afresh, so a run started by an earlier, cut-off command counts too. A GitHub
    problem only means waiting for this Mac, as without a second queue.
    """
    MAX_STARTS = 4  # GitHub itself gives up a run that had no Mac for 15 minutes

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
                if start and self.current is None and self.starts < self.MAX_STARTS:
                    if self.starts == 0:
                        self.branch = None if needs_jacks_mac(self.head) else pushed_branch(self.head)
                    self.starts += 1
                    if self.branch:
                        dispatch(self.branch, "github")
                        self.say("this Mac is busy: also waiting for a GitHub Mac, the first one free does the run")
                        self.next_look = time.monotonic() + 3 * POLL  # a new run takes a moment to be listed
                    else:
                        self.starts = self.MAX_STARTS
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
        self.starts, self.branch = self.MAX_STARTS, None

    def result(self) -> int:
        print("[tests] a GitHub Mac has this commit: not running it here", flush=True)
        return follow(self.head, self.current)
