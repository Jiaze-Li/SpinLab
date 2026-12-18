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
it is a report for the checkup, never a merge gate.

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

GAP_TEXT = {
    "ready": "没有 Draft → Ready 事件",
    "bot": "合并的 HEAD 没有 pr-bot READY",
    "map": "合并的 HEAD 没有验收映射",
    "evidence": "pr-bot 没看到本 HEAD 的验证证据",
}


class RecordsError(RuntimeError):
    """A PR's records could not be read completely; nothing is claimed for it."""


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


def record_for(number: int, pull: dict, comments: list[dict], timeline: list[dict]) -> dict:
    head = (pull.get("head") or {}).get("sha") or pull.get("head_sha") or ""
    if not head:
        raise RecordsError(f"#{number}: merged HEAD unknown")
    map_heads = sorted({m.group(1) for c in comments if _login(c) not in BOT_LOGINS
                        for m in MAP_RE.finditer(c.get("body") or "")})
    return {"number": number, "head": head, "gaps": gaps(head, comments, timeline),
            "map_heads": [h for h in map_heads if not head.startswith(h)]}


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
"""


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
