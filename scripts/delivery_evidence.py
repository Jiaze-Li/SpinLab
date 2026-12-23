#!/usr/bin/env python3
"""Delivery-evidence gaps of merged PRs, read from GitHub records only (read-only).

AGENTS.md › Default delivery: a PR is merged only through the deliver controller's
merge gate. That gate leaves three records on the PR, all for the merged HEAD:

- ``ready``: a Draft → Ready event (deliver opens every PR as a Draft);
- ``bot``: a trusted pr-bot result ``READY`` for the merged HEAD;
- ``map``: an ``agent-delivery:acceptance-map head=<merged HEAD>`` comment.

It also notes when the pr-bot result saw no verification evidence for that HEAD
(``evidence``). A merge that skipped the gate (issue #636: a session that merged
on its own after a bot result) shows up here as missing records. This cannot
judge whether the acceptance was really met: a READY result and a map whose
claims are wrong look complete. The checkup reads the listed PRs against their
goal.

The checkup issue (scripts/architecture_checkup.py) lists the gaps of its batch;
it is a report for the checkup, never a merge gate. The same comments supply
Deliver's public task snapshots. Never count worker tokens a second time.

Usage: python3 scripts/delivery_evidence.py PR [PR ...]      (needs `gh`)
       python3 scripts/delivery_evidence.py --records FILE   (offline replay)
Exit: 0 every PR has all records, 1 a gap was found, 2 the records could not be read.
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable

BOT_LOGINS = {"jiaze-claude-review-bot", "jiaze-claude-review-bot[bot]"}
BOT_MARKER = "<!-- agent-delivery:v1 -->"
MAP_RE = re.compile(r"<!--\s*agent-delivery:acceptance-map\s+head=([0-9a-f]{7,40})\s*-->")
JSON_BLOCK_RE = re.compile(r"```json\s*(\{.*?\})\s*```", re.S)

USAGE_RE = re.compile(r"^<!-- agent-delivery:usage:v1 (.+) -->\s*$", re.M)
RECHECKS = {"failed": "失败后重跑", "unstable": "验证时输入变化", "same_snapshot": "相同快照",
            "new_head": "新 HEAD", "changed_inputs": "输入变化"}

GAP_TEXT = {
    "ready": "没有 Draft → Ready 事件",
    "bot": "合并的 HEAD 没有 pr-bot READY",
    "map": "合并的 HEAD 没有验收映射",
    "evidence": "pr-bot 没看到本 HEAD 的验证证据",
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
    if latest and (latest.get("evidence") or {}).get("status") != "used":
        found.append("evidence")
    return found


def describe(record: dict) -> str:
    """One line for a PR's gaps, naming the HEAD the map or bot result was for when it differs."""
    codes = record["gaps"]
    if not codes:
        return "齐全"
    parts = [GAP_TEXT[c] for c in codes]
    if "map" in codes and record.get("map_heads"):
        parts[codes.index("map")] += f"（只有旧 HEAD {', '.join(h[:7] for h in record['map_heads'])} 的）"
    return "；".join(parts)


def metric(value):
    """Allow only public non-negative counts and durations through to issue text."""
    return value if type(value) in (int, float) and 0 <= value < 2**53 else None


def usage_snapshot(comments: list[dict]) -> dict | None:
    """The last controller snapshot is cumulative, even after retries or interrupted rounds."""
    for comment in reversed(comments):
        if comment.get("author_association") not in ("OWNER", "MEMBER", "COLLABORATOR"):
            continue
        match = USAGE_RE.search(comment.get("body") or "")
        if not match:
            continue
        try:
            data = json.loads(match[1])
            task = data["task"]
            if (data["version"] != 1 or not isinstance(task, dict)
                    or type(task.get("rounds")) is not int or task["rounds"] < 1):
                return None
            reasons = task.get("rechecks", {}).get("reasons", {})
            retries = {key: metric(reasons.get(key)) for key in RECHECKS}
            return {"id": metric(comment.get("id")), "elapsed_ms": metric(task.get("elapsed_ms")),
                    "weighted_tokens": metric(task.get("weighted_tokens")) if task.get("missing_rounds") == 0 else None,
                    "stale": metric(task.get("stale")), "retries": retries}
        except (KeyError, TypeError, ValueError, AttributeError):
            return None
    return None


def usage_section(records: list[dict] | None) -> str:
    """Compare like-for-like task totals. Unknown measurements never participate in maxima."""
    lines = ["", "## Deliver 用量", ""]
    if records is None:
        lines.append("覆盖、缺失、耗时、token 和异常均未知（记录读取不完整）。")
    else:
        known = [r for r in records if r["usage"] is not None]
        lines.append(f"任务汇总覆盖 {len(known)}/{len(records)} 个 PR，缺失 {len(records) - len(known)} 个。"
                     "缺失或无法比较的值记为未知。")

        def link(r):
            number, cid = r["number"], r["usage"]["id"]
            anchor = f"#issuecomment-{cid}" if cid else ""
            return f"[#{number}](https://github.com/Jiaze-Li/SpinLab/pull/{number}{anchor})"

        for key, label in (("elapsed_ms", "耗时最长（ms）"), ("weighted_tokens", "加权 token 最多")):
            measured = [r for r in known if r["usage"][key] is not None]
            maximum = "未知"
            if measured:
                top = max(measured, key=lambda r: r["usage"][key])
                maximum = f"{link(top)} {top['usage'][key]:,}"
            lines.append(f"- {label}：{maximum}（已知 {len(measured)}/{len(records)}）")
        for r in known:
            usage = r["usage"]
            repeats = [f"{label} ×{usage['retries'][key]}" for key, label in RECHECKS.items()
                       if usage["retries"][key]]
            if usage["stale"]:
                repeats.append(f"旧评审失效 ×{usage['stale']}")
            if repeats:
                lines.append(f"- {link(r)} " + "，".join(repeats))
        for r in records:
            if r["full_review_run"]:
                url = f"https://github.com/Jiaze-Li/pr-bot/actions/runs/{r['full_review_run']}"
                lines.append(f"- [#{r['number']} 全量评审]({url}) 另有旧 HEAD 验收记录，"
                             "是否意外重审及原因未知。")
        lines.append("按记录链接核对重复失败和意外全量重审，报告根因与证据，无法确定时写未知。")
    lines.append("复核上批改进是否生效，附前后数据或标明未知。")
    return "\n".join(lines) + "\n"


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
            "map_heads": old_heads, "usage": usage_snapshot(comments), "full_review_run": run if full else None}


def _gh_json(*args: str):
    return json.loads(subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout)


def _paginated(endpoint: str, gh_json: Callable) -> list[dict]:
    pages = gh_json("api", "--paginate", "--slurp", endpoint)
    return [item for page in pages for item in page]


def fetch_records(numbers: list[int], gh_json: Callable = _gh_json) -> list[dict]:
    """Records of the given PRs from GitHub; raises RecordsError when any read fails."""
    records = []
    for number in numbers:
        try:
            pull = gh_json("api", f"repos/{{owner}}/{{repo}}/pulls/{number}")
            comments = _paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/comments?per_page=100", gh_json)
            timeline = _paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/timeline?per_page=100", gh_json)
        except (subprocess.CalledProcessError, ValueError, TypeError) as error:
            raise RecordsError(f"#{number}: {error}") from error
        records.append(record_for(number, pull, comments, timeline))
    return records


def require_ready_review(head: str, gh_json: Callable = _gh_json) -> int:
    """The number of the open, Ready PR whose HEAD is ``head`` and whose review passed for it.

    Raises RecordsError with what to do next: ReviewPending when a review is possible and has not
    passed, plain RecordsError when there is no result to read. Full suites ask this before they start
    (scripts/test_machine_guard.py), so a review finding cannot make a full run worthless.
    """
    try:
        pulls = gh_json("api", f"repos/{{owner}}/{{repo}}/commits/{head}/pulls")
        pull = next((p for p in pulls if p["state"] == "open" and p["head"]["sha"] == head), None)
        if pull is None:
            raise RecordsError(f"no open PR has {head[:8]} as its HEAD. Push it and get it reviewed first")
        number = pull["number"]
        if pull["draft"]:
            raise ReviewPending(f"#{number} is still a Draft. Run the quick checks, mark it Ready and wait for the review")
        comments = _paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/comments?per_page=100", gh_json)
    except (OSError, subprocess.CalledProcessError, ValueError, TypeError, KeyError) as error:
        detail = (getattr(error, "stderr", None) or str(error)).strip()[:200]
        raise RecordsError(f"the review result could not be read ({detail})") from error
    results = [r for r in bot_results(comments) if r.get("head_sha") == head]
    if not results:
        raise RecordsError(f"the review of #{number} has no result yet for {head[:8]}")
    if results[-1].get("status") != "READY":
        raise ReviewPending(f"the review of #{number} at {head[:8]} is not READY ({results[-1].get('status')})")
    return number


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
    return f"""
## 交付证据缺口（{count} 个 PR）

本批合并的 PR 中，合并时的 HEAD 缺少 deliver 合并门槛留下的记录（`scripts/delivery_evidence.py`，只读 GitHub 记录）。逐个归类：豁免 / 缺证 / 确实未做 / 未知（附记录链接），确实未做的开 issue 接手；归类结果写进报告：

{body}
{usage_section(records)}"""


def main(argv: list[str]) -> int:
    try:
        if argv[:1] == ["--records"]:
            records = records_from_file(Path(argv[1]))
        else:
            records = fetch_records([int(a.lstrip("#")) for a in argv])
    except (RecordsError, OSError, ValueError, KeyError, IndexError) as error:
        print(f"未验证：交付记录读取不完整（{error}）")
        return 2
    for record in records:
        print(f"#{record['number']}  {record['head'][:8]}  {describe(record)}")
    return 1 if any(r["gaps"] for r in records) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
