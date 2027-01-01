#!/usr/bin/env python3
"""Delivery-evidence gaps of merged PRs, read from GitHub records only (read-only).

AGENTS.md › Default delivery: the merge gate leaves three records on the PR:

- ``ready``: a Draft → Ready event;
- ``bot``: a trusted pr-bot result ``READY`` for the merged HEAD;
- ``map``: an ``agent-delivery:acceptance-map head=<merged HEAD>`` comment.

The map records acceptance. The bot reviews a different, earlier step and may
have run before slow checks. These records do not prove the claims in the map.
So the command also shows whether each required test has a pass that can be checked
(scripts/required_tests.py). The periodic checkup lists both and uses the same
timelines for rework leads.

Usage: python3 scripts/delivery_evidence.py PR [PR ...]      (needs `gh`)
       python3 scripts/delivery_evidence.py --records FILE   (offline replay)
Exit: 0 every PR has all records and tests, 1 a gap was found, 2 the records could not be read.
"""
from __future__ import annotations

import json
import platform
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable

BOT_LOGINS = {"jiaze-claude-review-bot", "jiaze-claude-review-bot[bot]"}
BOT_MARKER = "<!-- agent-delivery:v1 -->"
MAP_RE = re.compile(r"<!--\s*agent-delivery:acceptance-map\s+head=([0-9a-f]{7,40})\s*-->")
# One test that ran, where GitHub keeps no record of it. The commands that run the tests print this line.
TEST_RECORD_RE = re.compile(r"<!--\s*agent-delivery:test-evidence\s+test=(?P<test>[\w-]+)\s+commit=(?P<commit>[0-9a-f]{40})"
                            r"\s+env=(?P<env>[\w-]+)\s+result=(?P<result>passed|failed|not-run)\s*-->")
UNFINISHED = {"queued", "in_progress", "waiting", "pending", "requested"}
LINUX_CHECK = "python-suite"  # the job name in .github/workflows/python-suite.yml
JSON_BLOCK_RE = re.compile(r"```json\s*(\{.*?\})\s*```", re.S)

GAP_TEXT = {
    "ready": "没有 Draft → Ready 事件",
    "bot": "合并的 HEAD 没有 pr-bot READY",
    "map": "合并的 HEAD 没有验收映射",
}


class RecordsError(RuntimeError):
    """A PR's records could not be read completely; nothing is claimed for it."""


class ReviewPending(RecordsError):
    """The review can still pass or has asked for changes: no reason replaces it."""


def _login(item: dict) -> str:
    user = item.get("user") or item.get("author") or {}
    return user.get("login") or ""


def bot_results(comments: list[dict]) -> list[dict]:
    """pr-bot result payloads, in comment order (only comments by the bot with its marker)."""
    results = []
    for comment in comments:
        body = comment.get("body") or ""
        if _login(comment) not in BOT_LOGINS or BOT_MARKER not in body:
            continue
        match = JSON_BLOCK_RE.search(body)
        if not match:
            continue
        try:
            results.append(json.loads(match.group(1)))
        except ValueError:
            continue
    return results


def gaps(head: str, comments: list[dict], timeline: list[dict]) -> list[str]:
    """Gap codes (see GAP_TEXT) for a PR merged at ``head``; empty means all records exist."""
    found = []
    if not any(event.get("event") == "ready_for_review" for event in timeline):
        found.append("ready")
    for_head = [r for r in bot_results(comments) if r.get("head_sha") == head]
    latest = for_head[-1] if for_head else None
    if not latest or latest.get("status") != "READY":
        found.append("bot")
    maps = [m.group(1) for c in comments if _login(c) not in BOT_LOGINS
            for m in MAP_RE.finditer(c.get("body") or "")]
    if not any(head.startswith(m) for m in maps):
        found.append("map")
    return found


def test_record(test: str, commit: str, passed: bool, env: str | None = None) -> str:
    """The line for the acceptance map that says which commit passed a test and where. No path and no data in it."""
    env = env or {"Darwin": "local-macos", "Linux": "local-linux"}.get(platform.system(), "local-other")
    line = (f"<!-- agent-delivery:test-evidence test={test} commit={commit} env={env} "
            f"result={'passed' if passed else 'failed'} -->")
    if not TEST_RECORD_RE.fullmatch(line):  # it is published, so it can hold these four plain words only
        raise ValueError("not a test record")
    return line


def describe(record: dict) -> str:
    """One line for a PR's gaps, naming the HEAD the map or bot result was for when it differs."""
    codes = record["gaps"]
    if not codes:
        return "齐全"
    parts = [GAP_TEXT[c] for c in codes]
    if "map" in codes and record.get("map_heads"):
        parts[codes.index("map")] += f"（只有旧 HEAD {', '.join(h[:7] for h in record['map_heads'])} 的）"
    return "；".join(parts)


def record_for(number: int, pull: dict, comments: list[dict], timeline: list[dict]) -> dict:
    head = (pull.get("head") or {}).get("sha") or pull.get("head_sha") or ""
    if not head:
        raise RecordsError(f"#{number}: merged HEAD unknown")
    map_heads = sorted({m.group(1) for c in comments if _login(c) not in BOT_LOGINS
                        for m in MAP_RE.finditer(c.get("body") or "")})
    old_heads = [h for h in map_heads if not head.startswith(h)]
    latest = next((r for r in reversed(bot_results(comments)) if r.get("head_sha") == head), {})
    run = str(latest.get("run_id", ""))
    full = old_heads and (latest.get("review") or {}).get("kind") == "full" and run.isdecimal()
    return {"number": number, "head": head, "gaps": gaps(head, comments, timeline),
            "map_heads": old_heads, "timeline": timeline, "pull": pull, "comments": comments, "full_review_run": run if full else None}


def _gh_json(*args: str):
    return json.loads(subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout)


def _paginated(endpoint: str, gh_json: Callable) -> list[dict]:
    pages = gh_json("api", "--paginate", "--slurp", endpoint)
    return [item for page in pages for item in page]


def comments_of(number: int, gh_json: Callable = _gh_json) -> list[dict]:
    return _paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/comments?per_page=100", gh_json)


def fetch_records(numbers: list[int], gh_json: Callable = _gh_json) -> list[dict]:
    """Records of the given PRs from GitHub; raises RecordsError when any read fails."""
    records = []
    for number in numbers:
        try:
            pull = gh_json("api", f"repos/{{owner}}/{{repo}}/pulls/{number}")
            comments = comments_of(number, gh_json)
            timeline = _paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/timeline?per_page=100", gh_json)
        except (subprocess.CalledProcessError, ValueError, TypeError) as error:
            raise RecordsError(f"#{number}: {error}") from error
        records.append(record_for(number, pull, comments, timeline))
    return records


def require_ready_review(head: str, gh_json: Callable = _gh_json) -> int:
    """The number of the open, Ready PR whose HEAD is ``head`` and whose review passed for it.

    Raises RecordsError with what to do next: ReviewPending when a review is possible and has not
    passed, plain RecordsError when there is no result to read. Full suites ask this before they start
    (scripts/run_full_tests.sh, scripts/run_python_tests.py, scripts/cloud_full_run.py), so a review
    finding cannot make a full run worthless.
    """
    try:
        pulls = gh_json("api", f"repos/{{owner}}/{{repo}}/commits/{head}/pulls")
        pull = next((p for p in pulls if p["state"] == "open" and p["head"]["sha"] == head), None)
        if pull is None:
            raise RecordsError(f"no open PR has {head[:8]} as its HEAD. Push it and get it reviewed first")
        number = pull["number"]
        if pull["draft"]:
            raise ReviewPending(f"#{number} is still a Draft. Run the quick checks, mark it Ready and wait for the review")
        comments = comments_of(number, gh_json)
    except (OSError, subprocess.CalledProcessError, ValueError, TypeError, KeyError) as error:
        detail = (getattr(error, "stderr", None) or str(error)).strip()[:200]
        raise RecordsError(f"the review result could not be read ({detail})") from error
    results = [r for r in bot_results(comments) if r.get("head_sha") == head]
    if not results:
        raise RecordsError(f"the review of #{number} has no result yet for {head[:8]}")
    if results[-1].get("status") != "READY":
        raise ReviewPending(f"the review of #{number} at {head[:8]} is not READY ({results[-1].get('status')})")
    return number


def linux_python_states(head: str, gh_json: Callable = _gh_json) -> set[str]:
    """How GitHub's runs of the Python suite for ``head`` ended, or their status. Empty: none ran."""
    answer = gh_json("api", f"repos/{{owner}}/{{repo}}/commits/{head}/check-runs"
                     f"?filter=latest&per_page=100&check_name={LINUX_CHECK}")
    states = {r["conclusion"] or r["status"] for r in answer["check_runs"] if r["app"]["slug"] == "github-actions"}
    return states - {"skipped", "cancelled"}


def require_linux_python(head: str, gh_json: Callable = _gh_json) -> None:
    """GitHub's part of the Python suite passed for ``head`` (.github/workflows/python-suite.yml).

    Raises RecordsError with what to do next. A skipped run says that the change did not need the
    suite, not that it passed, so it never counts. Check runs belong to one commit, which also holds the
    split and the tests, so a pass cannot come from another version of them. When the commit has several
    runs (started by a push and by hand), every one that ended by itself must have passed: a pass never
    hides a failure, whichever came first. A rerun replaces the result of the run it repeats.
    GitHub lists a pull request's run under the head commit, also though the job tests the merge with main.
    """
    start = "Start it with `gh workflow run python-suite.yml --ref <branch>`"
    try:
        states = linux_python_states(head, gh_json)
    except (OSError, subprocess.CalledProcessError, ValueError, TypeError, KeyError) as error:
        detail = (getattr(error, "stderr", None) or str(error)).strip()[:200]
        raise RecordsError(f"GitHub's part of the Python suite could not be read ({detail})") from error
    if not states:
        raise RecordsError(f"GitHub has not run its part of the Python suite for {head[:8]}. {start}")
    if unfinished := states & UNFINISHED:
        raise RecordsError(f"GitHub's part of the Python suite is not finished for {head[:8]} "
                           f"({', '.join(sorted(unfinished))}). Try again when it is")
    if states != {"success"}:
        raise RecordsError(f"GitHub's part of the Python suite did not pass for {head[:8]} "
                           f"({', '.join(sorted(states - {'success'}))}). Find the cause, then rerun that run or push the fix")


def records_from_file(path: Path) -> list[dict]:
    """Offline replay: ``{"prs": [{"number", "head_sha", "comments", "timeline"}]}``."""
    data = json.loads(path.read_text(encoding="utf-8"))
    return [record_for(pr["number"], pr, pr.get("comments", []), pr.get("timeline", []))
            for pr in data["prs"]]


def section(records: list[dict] | None, error: str | None = None) -> str:
    """Checkup-issue section listing the batch's delivery-evidence gaps."""
    if records is None:
        body = f"未验证：交付记录读取不完整（{error}），本批不报告缺口，也不报告齐全。"
        count = "?"
    else:
        missing = [r for r in records if r["gaps"]]
        count = str(len(missing))
        body = ("\n".join(f"- [ ] #{r['number']}（HEAD `{r['head'][:7]}`）：{describe(r)}" for r in missing)
                or "没有。")
        for record in records:
            if run := record["full_review_run"]:
                url = f"https://github.com/Jiaze-Li/pr-bot/actions/runs/{run}"
                body += f"\n- [#{record['number']} 全量评审]({url}) 另有旧 HEAD 验收记录，是否意外重审及原因未知。"
    return f"""
## 交付证据缺口（{count} 个 PR）

本批 PR 缺少的合并记录（`scripts/delivery_evidence.py`，只读 GitHub 记录）。逐个归类：豁免 / 缺证 / 确实未做 / 未知（附记录链接），确实未做的开 issue 接手；归类结果写进报告：

{body}
"""


def candidate() -> str:
    """Check the local snapshot. Fetching and changing branches belong to the caller."""
    def git(*args: str) -> str:
        return subprocess.check_output(["git", *args], text=True).strip()

    head = git("rev-parse", "--verify", "HEAD")
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise ValueError("Uncommitted changes. Finish the candidate before --final.")
    base = git("rev-parse", "--verify", "origin/main")
    if git("merge-base", base, head) != base:
        # A newer main alone is harmless. Only stop for an actual conflict.
        probe = subprocess.run(["git", "merge-tree", "--write-tree", base, head], capture_output=True)
        if probe.returncode == 1:
            raise ValueError("Resolve conflicts with origin/main before --final.")
        if probe.returncode:
            raise ValueError("Cannot check the merge with origin/main: " + probe.stderr.decode(errors="replace"))
    return head


def clean_head() -> str | None:
    """HEAD when the checkout holds exactly that commit, else None."""
    try:
        return candidate()
    except (ValueError, OSError, subprocess.CalledProcessError):
        return None


def require_review(head: str, reason: str | None = None) -> None:
    """A full run is the last step: it starts only after the review of this commit passed.

    ``reason`` replaces a result that does not exist, never one that asks for changes.
    """
    try:
        number = require_ready_review(head)
    except ReviewPending as error:
        raise ValueError(f"{error}. The full suite runs once, after the review passed.") from error
    except RecordsError as error:
        if reason:
            print(f"[tests] WITHOUT REVIEW ({error}), record this in the PR: {reason}", flush=True)
            return
        raise ValueError(f"{error}. The full suite runs once, after the review passed. If there can be "
                         "no review result, use --final --without-review '<why>'.") from error
    print(f"[tests] review of #{number} is READY", flush=True)


def require_github_python(head: str) -> None:
    """The Mac runs only its own Python tests, so GitHub must have passed the others for this commit."""
    try:
        require_linux_python(head)
    except RecordsError as error:
        raise ValueError(f"{error}. If GitHub cannot run it, use --final --without-review '<why>', "
                         "which runs the whole suite here.") from error
    print("[tests] GitHub's part of the Python suite passed", flush=True)


def print_record(test: str, head: str, status: int, env: str | None = None) -> None:
    """The line for the acceptance map (scripts/required_tests.py). GitHub knows nothing of a run on this machine."""
    print("[tests] put this line into the acceptance map, also in that of every other pull request this commit contains:\n"
          + test_record(test, head, status == 0, env), flush=True)


def main(argv: list[str]) -> int:
    try:
        if argv[:1] == ["--records"]:
            records = records_from_file(Path(argv[1]))
        else:
            records = fetch_records([int(a.lstrip("#")) for a in argv])
    except (RecordsError, OSError, ValueError, KeyError, IndexError) as error:
        print(f"未验证：交付记录读取不完整（{error}）")
        return 2
    incomplete = False
    for record in records:
        print(f"#{record['number']}  {record['head'][:8]}  {describe(record)}")
        incomplete |= bool(record["gaps"])
        if argv[:1] != ["--records"]:  # the offline replay holds no commits
            import required_tests

            results = required_tests.of_pull(record["pull"], record["comments"])
            print("\n".join(f"    {result}" for result in results))
            incomplete |= bool(required_tests.gaps(results))
    return int(incomplete)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
