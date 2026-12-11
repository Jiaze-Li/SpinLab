#!/usr/bin/env python3
"""Architecture checkup trigger: open a checkup issue after every 15 merged PRs,
and remind on open issues carrying ``<!-- review-after-merges: N -->``.

AGENTS.md ("Architecture rules") says the whole project gets a periodic
architecture checkup. This script makes the trigger a machine step instead of
something to remember: when no checkup issue exists yet, or at least
``EVERY`` pull requests were merged into main since the newest one was opened,
it opens a new issue labelled ``architecture-checkup`` carrying the current
baseline numbers, so each checkup can compare against the previous one. While
the newest checkup issue is still open, no new one is opened.

It also scans open issues for ``<!-- review-after-merges: N -->``: once at least
``N`` PRs have merged into main since the issue was opened, it posts one
reminder comment mentioning ``@Jiaze-Li`` and adds the ``review-due`` label.

``--check-overdue`` (run by the Docs Guard workflow on every PR) fails when a
checkup issue has been open—or a ``review-due`` issue has been marked due—for
more than ``DEADLINE_DAYS`` days, so neither can be forgotten: closing the
issue unblocks.

Run by .github/workflows/architecture-checkup.yml after every merge into main.
Usage: python3 scripts/architecture_checkup.py [--dry-run | --check-overdue]   (needs `gh`)
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABEL = "architecture-checkup"
REVIEW_DUE_LABEL = "review-due"
REVIEW_DUE_MARKER = "<!-- review-due -->"
REVIEW_DUE_TS_RE = re.compile(r"<!--\s*review-due:\s*([^\s>]+)\s*-->")
REVIEW_MENTION = "@Jiaze-Li"
REVIEW_MARKER_RE = re.compile(r"<!--\s*review-after-merges:\s*(\d+)\s*-->")
EVERY = 15
DEADLINE_DAYS = 7
TITLE = "架构体检"


def should_open(last_checkup: dict | None, merged_since: int) -> bool:
    if last_checkup is None:
        return True
    # The open checkup covers everything merged since; do not pile up a second one.
    return last_checkup["state"] != "OPEN" and merged_since >= EVERY


def _parse_iso(ts: str) -> datetime:
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def parse_review_after_merges(body: str | None) -> int | None:
    if not body:
        return None
    match = REVIEW_MARKER_RE.search(body)
    if not match:
        return None
    count = int(match.group(1))
    return count if count > 0 else None


def _issue_labels(issue: dict) -> set[str]:
    return {lbl["name"] if isinstance(lbl, dict) else lbl for lbl in (issue.get("labels") or [])}


def evaluate_review_issues(issues: list[dict], merged_prs: list[dict]) -> list[dict]:
    """Evaluate open unreminded issues carrying <!-- review-after-merges: N -->."""
    results = []
    for issue in issues:
        if issue.get("state", "OPEN").upper() != "OPEN":
            continue
        target = parse_review_after_merges(issue.get("body"))
        if target is None:
            continue
        if marked_due_at(issue) is not None:
            continue
        created_at = _parse_iso(issue.get("createdAt") or issue["created_at"])
        prs_after = sorted(
            pr["number"]
            for pr in merged_prs
            if (pr.get("mergedAt") or pr.get("merged_at"))
            and _parse_iso(pr.get("mergedAt") or pr["merged_at"]) > created_at
        )
        results.append({
            "number": issue["number"],
            "target": target,
            "merged_prs": prs_after,
            "due": len(prs_after) >= target,
            "has_label": REVIEW_DUE_LABEL in _issue_labels(issue),
        })
    return results


def review_due_comment(pr_numbers: list[int], marked_at: datetime | None = None) -> str:
    ts = (marked_at or datetime.now(timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ")
    pr_list = ", ".join(f"#{n}" for n in pr_numbers)
    return (
        f"<!-- review-due: {ts} -->\n"
        f"{REVIEW_MENTION} {len(pr_numbers)} PRs merged since this issue was opened: "
        f"{pr_list}; time to do this review"
    )


def marked_due_at(issue: dict) -> str | None:
    for comment in issue.get("comments") or []:
        body = comment.get("body") or ""
        match = REVIEW_DUE_TS_RE.search(body)
        if match:
            ts = match.group(1)
            try:
                _parse_iso(ts)
            except ValueError:
                continue
            return ts
        if REVIEW_DUE_MARKER in body:
            return comment.get("createdAt") or comment.get("created_at")
    return None


def overdue(open_issues: list[dict], now: datetime, *, kind: str = "checkup") -> list[str]:
    """Problems for checkup or review-due issues open longer than DEADLINE_DAYS."""
    problems = []
    for issue in open_issues:
        since = marked_due_at(issue) if kind == "review-due" else issue["createdAt"]
        if since is None:
            continue
        days = (now - _parse_iso(since)).total_seconds() / 86400
        if days > DEADLINE_DAYS:
            if kind == "review-due":
                problems.append(
                    f"Review-due issue #{issue['number']} has been due {int(days)} days "
                    f"(limit {DEADLINE_DAYS}). Do the review first: "
                    f"post the conclusion on the issue and close it; every PR fails until then.")
            else:
                problems.append(
                    f"Architecture checkup #{issue['number']} has been open {int(days)} days "
                    f"(limit {DEADLINE_DAYS}). Do the checkup first (AGENTS.md, 'Architecture rules'): "
                    f"post the report on the issue and close it; every PR fails until then.")
    return problems


def baseline_numbers(root: Path) -> dict[str, int]:
    """Numbers that every checkup reports, so the next one can compare."""
    sys.path.insert(0, str(root / "scripts"))
    import check_docs  # noqa: E402  (sibling script)

    arch = json.loads((root / "scripts/architecture_baseline.json").read_text(encoding="utf-8"))
    layers = json.loads((root / "scripts/architecture_layer_baseline.json").read_text(encoding="utf-8"))
    ui = json.loads((root / "scripts/ui_rules_baseline.json").read_text(encoding="utf-8"))
    sizes = json.loads((root / "scripts/file_size_baseline.json").read_text(encoding="utf-8"))
    unused = json.loads((root / "scripts/unused_code_baseline.json").read_text(encoding="utf-8"))
    swift = sorted((root / "Sources").rglob("*.swift"))
    index = (root / check_docs.RULES_INDEX).read_text(encoding="utf-8")
    rows = check_docs.table_rows(check_docs.section_lines(index, check_docs.RULES_HEADING) or [])
    status = [row[1] for row in rows if len(row) == 3]

    def owner(key: str) -> str:
        number = check_docs.BASELINE_OWNERS.get(key)
        return f"，负责 #{number}" if number else ""

    sizes_file = "scripts/file_size_baseline.json"
    numbers = {
        f"反向依赖基线条目（scripts/architecture_baseline.json{owner('scripts/architecture_baseline.json')}）":
            len(arch["reverse_dependencies"]),
        f"区内跳层/反向基线条目（scripts/architecture_layer_baseline.json"
        f"{owner('scripts/architecture_layer_baseline.json')}）": len(layers["in_area_dependencies"]),
        f"UI 规则基线违规数（scripts/ui_rules_baseline.json{owner('scripts/ui_rules_baseline.json')}）": sum(
            sum(counts.values()) for counts in ui.values()),
        f"豁免文档数（check_docs.py GRANDFATHERED{owner(check_docs.GRANDFATHERED_KEY)}）":
            len(check_docs.GRANDFATHERED),
        f"超过 800 行的 Swift 文件（{sizes_file}{owner(sizes_file)}）": len(sizes["files"]),
        f"超过 800 行的类型，含 extension（{sizes_file}{owner(sizes_file)}）": len(sizes["types"]),
        f"未用代码基线条目（scripts/unused_code_baseline.json{owner('scripts/unused_code_baseline.json')}）":
            sum(unused.values()),
    }
    # Every other registered baseline (check_docs.BASELINE_OWNERS) is reported generically.
    shown = {"scripts/architecture_baseline.json", "scripts/architecture_layer_baseline.json",
             "scripts/ui_rules_baseline.json", check_docs.GRANDFATHERED_KEY, sizes_file,
             "scripts/unused_code_baseline.json"}
    # A flat {key: count} baseline reports the summed counts (violations), others their entries.
    files = check_docs.tracked(root)
    sizes_by_key = check_docs.baseline_sizes(root, files, check_docs.GRANDFATHERED, check_docs.BASELINE_OWNERS)
    for key, size in sizes_by_key.items():
        if key in shown or size is None:
            continue
        data = json.loads((root / key).read_text(encoding="utf-8"))
        if isinstance(data, dict) and all(type(v) is int for v in data.values()):
            size = sum(data.values())
        numbers[f"基线条目（{key}{owner(key)}）"] = size
    return numbers | {
        "Swift 文件数": len(swift),
        "规矩行 Enforced": sum(s == "Enforced" for s in status),
        "规矩行 Planned": sum(s.startswith("Planned") for s in status),
        "规矩行 Checkup": sum(s == "Checkup" for s in status),
    }


def issue_body(numbers: dict[str, int], previous: dict | None, merged_since: int) -> str:
    table = "\n".join(f"| {name} | {value} |" for name, value in numbers.items())
    since = (f"上次体检：#{previous['number']}（其后合并了 {merged_since} 个 PR）。请与它的数字对比。"
             if previous else "这是第一次体检，以下数字就是基线。")
    return f"""由 `scripts/architecture_checkup.py` 自动开出：每合并 {EVERY} 个 PR 体检一次。{since}

## 当前基线数字

| 指标 | 数值 |
|---|---|
{table}

## 怎么做

- 用全新上下文、全项目视角，对照 `docs/architecture/INDEX.md` 的 7 条规矩看整个项目，尤其是标为 Checkup 的规矩（没有自动检查的部分）。
- 与上次体检的数字对比，说明变好还是变坏、原因是什么。
- 每个问题开一个 `tech-debt` issue（写明重新考虑的触发条件）；同类问题反复出现，就追问「什么检查本可以拦住它」，提议补一条规矩或检查。
- 不再起作用的规矩提议删除。
- 报告作为本 issue 的评论，写完关闭本 issue。

本 issue 排在所有其他任务之前；开出 {DEADLINE_DAYS} 天后仍未关闭，所有 PR 的 Docs Guard 都会失败，直到关闭。
"""


def gh(*args: str) -> str:
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def gh_api_paginated(endpoint: str) -> list[dict]:
    pages = json.loads(gh("api", "--paginate", "--slurp", endpoint))
    return [item for page in pages for item in page]


def fetch_merged_prs_since(since_iso: str) -> list[dict]:
    since_dt = _parse_iso(since_iso)
    merged: list[dict] = []
    page = 1
    while True:
        items = json.loads(gh(
            "api",
            f"repos/{{owner}}/{{repo}}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=100&page={page}",
        ))
        if not items:
            break
        for pr in items:
            merged_at = pr.get("merged_at")
            if merged_at:
                merged.append({"number": pr["number"], "mergedAt": merged_at})
        # Sorted by updated_at desc and updated_at >= merged_at, so updated_at < since_dt implies all later pages merged < since_dt.
        if len(items) < 100 or _parse_iso(items[-1]["updated_at"]) < since_dt:
            break
        page += 1
    return merged


def check_overdue() -> int:
    now = datetime.now(timezone.utc)
    checkups = json.loads(gh("issue", "list", "--label", LABEL, "--state", "open",
                             "--limit", "100", "--json", "number,createdAt"))
    reviews = json.loads(gh("issue", "list", "--label", REVIEW_DUE_LABEL, "--state", "open",
                            "--limit", "100", "--json", "number,createdAt"))
    for issue in reviews:
        issue["comments"] = gh_api_paginated(
            f"repos/{{owner}}/{{repo}}/issues/{issue['number']}/comments?per_page=100"
        )
    problems = overdue(checkups, now) + overdue(reviews, now, kind="review-due")
    for problem in problems:
        print(problem)
    if not problems:
        print(
            f"Architecture checkup: none overdue ({len(checkups)} checkup open, "
            f"{len(reviews)} review-due open)."
        )
    return 1 if problems else 0


def _ensure_review_due_label(created: bool) -> bool:
    if not created:
        gh("label", "create", REVIEW_DUE_LABEL, "--force", "--color", "D93F0B",
           "--description", "Scheduled post-merge review is due")
    return True


def process_review_reminders(dry: bool) -> None:
    open_items = gh_api_paginated("repos/{owner}/{repo}/issues?state=open&per_page=100")
    open_issues = [item for item in open_items if "pull_request" not in item]
    candidates = [
        issue for issue in open_issues
        if parse_review_after_merges(issue.get("body")) is not None
    ]
    if not candidates:
        return
    label_created = False
    unreminded = []
    for issue in candidates:
        if not isinstance(issue.get("comments"), list):
            if issue.get("comments") == 0:
                issue["comments"] = []
            else:
                issue["comments"] = gh_api_paginated(
                    f"repos/{{owner}}/{{repo}}/issues/{issue['number']}/comments?per_page=100"
                )
        if marked_due_at(issue) is not None:
            if REVIEW_DUE_LABEL not in _issue_labels(issue):
                num = issue["number"]
                if dry:
                    print(f"review-after-merges #{num}: reminder exists, missing {REVIEW_DUE_LABEL} label (dry-run)")
                else:
                    label_created = _ensure_review_due_label(label_created)
                    gh("issue", "edit", str(num), "--add-label", REVIEW_DUE_LABEL)
                    print(f"review-after-merges #{num}: added missing {REVIEW_DUE_LABEL} label")
            continue
        unreminded.append(issue)
    if not unreminded:
        return
    earliest = min(issue.get("createdAt") or issue["created_at"] for issue in unreminded)
    merged_prs = fetch_merged_prs_since(earliest)
    for item in evaluate_review_issues(unreminded, merged_prs):
        num = item["number"]
        prs = item["merged_prs"]
        target = item["target"]
        if not item["due"]:
            print(f"review-after-merges #{num}: not yet due ({len(prs)} of {target})")
            continue
        comment = review_due_comment(prs)
        if dry:
            print(f"review-after-merges #{num}: due ({len(prs)} of {target}; dry-run)")
            print(comment)
            continue
        gh("issue", "comment", str(num), "--body", comment)
        if not item["has_label"]:
            label_created = _ensure_review_due_label(label_created)
            gh("issue", "edit", str(num), "--add-label", REVIEW_DUE_LABEL)
        print(f"review-after-merges #{num}: marked {REVIEW_DUE_LABEL} ({len(prs)} of {target})")


def main() -> int:
    if "--check-overdue" in sys.argv:
        return check_overdue()
    dry = "--dry-run" in sys.argv
    process_review_reminders(dry)
    found = json.loads(gh("issue", "list", "--label", LABEL, "--state", "all",
                          "--limit", "1", "--json", "number,createdAt,state"))
    previous = found[0] if found else None
    merged_since = 0
    if previous:
        merged = json.loads(gh("pr", "list", "--state", "merged", "--base", "main", "--limit", "200",
                               "--search", f"merged:>{previous['createdAt']}", "--json", "number"))
        merged_since = len(merged)
    print(f"last checkup: {previous and previous['number']} ({previous and previous['state']}); "
          f"merged since: {merged_since}")
    if not should_open(previous, merged_since):
        return 0
    body = issue_body(baseline_numbers(ROOT), previous, merged_since)
    if dry:
        print(body)
        return 0
    gh("label", "create", LABEL, "--force", "--color", "5319E7",
       "--description", f"Periodic architecture checkup (every {EVERY} merged PRs)")
    date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    print(gh("issue", "create", "--title", f"{TITLE} {date}", "--label", LABEL, "--body", body).strip())
    return 0


if __name__ == "__main__":
    sys.exit(main())
