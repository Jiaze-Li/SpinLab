"""A stand-in `gh` that answers for one open PR whose HEAD is the current commit.

``$HOME/review`` may hold the state of that PR: ``READY`` (also when the file is missing), any other
review status, ``draft``, ``old`` (reviewed at an earlier commit), ``none`` (no PR) or ``offline``.
A full run dispatched to GitHub waits for a machine, or passes at once when ``$HOME/github-mac`` exists.
The writes it got are listed in ``$HOME/github-writes``.
``$HOME/linux`` may hold the result of GitHub's part of the Python suite: ``success`` (also when the
file is missing), any other conclusion, ``in_progress`` or ``none`` (never started).
"""
import sys
from pathlib import Path

SCRIPT = '''#!{python}
import json, os, pathlib, subprocess, sys
note = pathlib.Path(os.environ["HOME"], "review")
state = note.read_text().strip() if note.exists() else "READY"
head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
home = pathlib.Path(os.environ["HOME"])
if state == "offline":
    sys.exit("error connecting to api.github.com")
if "-X" in sys.argv:
    with open(home / "github-writes", "a") as writes:
        writes.write(sys.argv[2].split("/")[-1] + "\\n")
    sys.exit()
free = (home / "github-mac").exists()
if "/cloud-test.yml/runs" in sys.argv[2]:
    started = (home / "github-writes").exists()
    print(json.dumps({{"workflow_runs": started * [{{
        "id": 1, "display_title": "Full Swift run (github)", "html_url": "run/1",
        "status": "completed" if free else "queued", "conclusion": "success" if free else None}}]}}))
    sys.exit()
if sys.argv[2].endswith("/runs/1/jobs"):
    print(json.dumps({{"jobs": [{{"id": 1, "name": "Cloud Test", "labels": ["macos-latest"], "runner_id": 5 if free else 0,
                                 "status": "completed" if free else "queued",
                                 "conclusion": "success" if free else None,
                                 "created_at": "2099-01-01T00:00:00+00:00"}}]}}))
    sys.exit()
if sys.argv[2].endswith("/logs"):
    print("2026-12-24T01:00:00.0Z [tests] 12 of 12 tests ran, passed")
    sys.exit()
if sys.argv[-1].endswith("/pulls"):
    pull = {{"number": 7, "state": "open", "draft": state == "draft",
            "head": {{"sha": head, "ref": "claude/x", "repo": {{"full_name": "Jiaze-Li/SpinLab"}}}}}}
    print(json.dumps([] if state == "none" else [pull]))
elif "/check-runs?" in sys.argv[-1]:
    note = pathlib.Path(os.environ["HOME"], "linux")
    state = note.read_text().strip() if note.exists() else "success"
    done = state != "in_progress"
    run = {{"id": 1, "app": {{"slug": "github-actions"}}, "status": "completed" if done else state,
           "conclusion": state if done else None}}
    print(json.dumps({{"check_runs": [] if state == "none" else [run]}}))
else:
    result = {{"head_sha": "0" * 40 if state == "old" else head, "status": "READY" if state == "old" else state}}
    body = "<!-- agent-delivery:v1 -->\\n```json\\n" + json.dumps(result) + "\\n```"
    print(json.dumps([[{{"user": {{"login": "jiaze-claude-review-bot[bot]"}}, "body": body}}]]))
'''


def install(folder: Path) -> None:
    gh = folder / "gh"
    gh.write_text(SCRIPT.format(python=sys.executable))
    gh.chmod(0o755)
