"""A stand-in `gh` that answers for one open PR whose HEAD is the current commit.

``$HOME/review`` may hold the state of that PR: ``READY`` (also when the file is missing), any other
review status, ``draft``, ``old`` (reviewed at an earlier commit), ``none`` (no PR) or ``offline``.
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
if "issues?labels=" in sys.argv[-1]:  # merged pull requests that wait for Jack's Mac
    print("[]")
    sys.exit()
if state == "offline":
    sys.exit("error connecting to api.github.com")
if sys.argv[-1].endswith("/pulls"):
    pull = {{"number": 7, "state": "open", "draft": state == "draft", "head": {{"sha": head}}}}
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
