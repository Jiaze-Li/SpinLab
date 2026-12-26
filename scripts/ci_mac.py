#!/usr/bin/env python3
"""Which Mac does the macOS checks of a Ready pull request or the daily run: a GitHub Mac or Jack's Mac.

  ci_mac.py first <run id> <attempt>    waits until one of them can start, and prints `github` or `own`

Controls Contract Guard asks for both Macs at once, with the same steps. The first one that is free does the
work, and the workflow then cancels the other job. A GitHub Mac is free when the job has a machine. Jack's Mac
is free when the job has the runner and no other heavy task holds the Mac (the step FREE). Only this repository
reaches Jack's Mac: the workflow never asks for it for a fork.
"""
import contextlib
import json
import subprocess
import sys
import time

REPO = "Jiaze-Li/SpinLab"
GITHUB = "macos-latest"
FREE = "Wait until this Mac is free"  # a step of the job on Jack's Mac
POLL = 10
# How long a full Swift run waits for a GitHub Mac before it moves (scripts/cloud_full_run.py). Of 167 jobs that
# got one in December 2026, 135 had it within 2 minutes; most others took 5 or 10. Jack chose 8 minutes.
WAIT = 8 * 60


def got_no_github_mac(job):
    return GITHUB in job["labels"] and not job["runner_id"]


def first(jobs):
    """`github` or `own` once it is known which Mac does the work, else None."""
    places = {}
    for job in jobs:
        if job["conclusion"] == "skipped":  # a job for other events
            continue
        if GITHUB in job["labels"]:
            places["github"] = job, not got_no_github_mac(job)
        elif "spinlab-mac" in job["labels"]:
            places["own"] = job, any(s["name"] == FREE and s["conclusion"] == "success" for s in job["steps"] or [])
    for place in ("github", "own"):  # both at once: leave Jack's Mac to him
        if place in places and places[place][1]:
            return place
    # GitHub gives up a job that had no Mac for 15 minutes. Then only the other one is left, if it did not end too.
    left = [place for place, (job, _) in places.items() if job["status"] != "completed"]
    if len(places) < 2 or len(left) == 2:
        return None
    return left[0] if left else "github"


PAUSES = (5, 15, 30, 60)


@contextlib.contextmanager
def one_try():
    """Without retries, for a caller that has something better to do than wait for GitHub."""
    global PAUSES
    before, PAUSES = PAUSES, ()
    try:
        yield
    finally:
        PAUSES = before


def api(path, *args):
    """One GitHub API call. A server error is retried."""
    for pause in (*PAUSES, None):
        done = subprocess.run(["gh", "api", f"repos/{REPO}/{path}", *args], capture_output=True, text=True)
        if done.returncode == 0:
            return json.loads(done.stdout) if done.stdout.strip() else None
        print(done.stderr.strip(), file=sys.stderr, flush=True)
        if "HTTP 409" in done.stderr:  # already cancelled, for example by a retry whose answer was lost
            return None
        if pause is None or "HTTP 4" in done.stderr:
            done.check_returncode()
        time.sleep(pause)


def wait_for_first(run_id, attempt):
    """GitHub's answer can fail for a while; the time limit of the job ends the wait."""
    while True:
        try:
            with one_try():
                if place := first(api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]):
                    return place
        except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
            print(f"GitHub did not answer ({type(error).__name__}), asking again", file=sys.stderr, flush=True)
        time.sleep(POLL)


if __name__ == "__main__":
    if sys.argv[1:2] != ["first"] or len(sys.argv) != 4:
        sys.exit(__doc__)
    print(wait_for_first(*sys.argv[2:]))
