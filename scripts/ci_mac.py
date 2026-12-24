#!/usr/bin/env python3
"""GitHub's Macs first, Jack's Mac as backup, for the macOS jobs of Controls Contract Guard.

  ci_mac.py choose <event> <head repository> <run id> <attempt>   prints the JSON value for `runs-on`
  ci_mac.py watch <run id>                                        moves a pull request's run that got no Mac

A run starts on a GitHub Mac. `watch` (workflow mac-backup.yml) cancels and restarts a run whose macOS
job still has no machine after WAIT seconds; `choose` sees that the attempt before got none and picks
Jack's Mac. Any other re-run starts on a GitHub Mac again. Only pull requests from this repository can
reach Jack's Mac: a fork's code never does.
"""
import contextlib
import datetime
import json
import subprocess
import sys
import time

REPO = "Jiaze-Li/SpinLab"
GITHUB, OWN = "macos-latest", ["self-hosted", "spinlab-mac"]
# Of 167 jobs that got a GitHub Mac in December 2026, 135 had it within 2 minutes; most others took 5 or 10.
# Jack chose 8 minutes: a job moved earlier often only queues on his Mac behind other work.
WAIT = 8 * 60


def got_no_github_mac(job):
    return GITHUB in job["labels"] and not job["runner_id"]


def choose(event, head_repo, previous_jobs):
    if event == "pull_request" and head_repo == REPO and any(map(got_no_github_mac, previous_jobs)):
        return OWN
    return GITHUB


def next_step(run, jobs, now):
    """`move` the run to Jack's Mac, `wait`, or `done` (nothing left to watch)."""
    if run["status"] == "completed":
        return "done"
    macs = [job for job in jobs if GITHUB in job["labels"]]
    waiting = [job for job in macs if job["status"] != "completed" and got_no_github_mac(job)]
    if any((now - datetime.datetime.fromisoformat(job["created_at"])).total_seconds() >= WAIT for job in waiting):
        return "move"
    return "wait" if waiting or not macs else "done"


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
    """One GitHub API call. A server error is retried: failing between cancel and restart would lose the run."""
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


def watch(run_id):
    path = f"actions/runs/{run_id}"
    while True:
        run = api(path)
        step = next_step(run, api(f"{path}/jobs")["jobs"], datetime.datetime.now(datetime.timezone.utc))
        print(f"{run['status']}: {step}", flush=True)
        if step == "done":
            return
        if step == "move":
            break
        time.sleep(15)
    api(f"{path}/cancel", "-X", "POST")
    while api(path)["status"] != "completed":
        time.sleep(5)
    # A newer push has its own run, which restarting this one would cancel.
    if api(f"git/ref/heads/{run['head_branch']}")["object"]["sha"] != run["head_sha"]:
        print("a newer commit was pushed: not restarted")
        return
    api(f"{path}/rerun", "-X", "POST")
    print("restarted on Jack's Mac")


def main(argv):
    if argv[0] == "watch":
        watch(argv[1])
        return
    event, head_repo, run_id, attempt = argv[1:]
    previous = int(attempt) - 1
    jobs = api(f"actions/runs/{run_id}/attempts/{previous}/jobs")["jobs"] if previous else []
    print(json.dumps(choose(event, head_repo, jobs)))


if __name__ == "__main__":
    main(sys.argv[1:])
