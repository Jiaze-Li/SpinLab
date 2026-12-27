#!/usr/bin/env python3
"""GitHub API calls and what a job without a GitHub Mac looks like, for scripts/cloud_full_run.py."""
import contextlib
import json
import subprocess
import sys
import time

REPO = "Jiaze-Li/SpinLab"
GITHUB = "macos-latest"


def got_no_github_mac(job):
    return GITHUB in job["labels"] and not job["runner_id"]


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
