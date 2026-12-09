#!/usr/bin/env python3
"""Architecture checkup trigger: open a checkup issue after every 15 merged PRs.

AGENTS.md ("Architecture rules") says the whole project gets a periodic
architecture checkup. This script makes the trigger a machine step instead of
something to remember: when no checkup issue exists yet, or at least
``EVERY`` pull requests were merged into main since the newest one was opened,
it opens a new issue labelled ``architecture-checkup`` carrying the current
baseline numbers, so each checkup can compare against the previous one. While
the newest checkup issue is still open, no new one is opened.

``--check-overdue`` (run by the Docs Guard workflow on every PR) fails when a
checkup issue has been open for more than ``DEADLINE_DAYS`` days, so a checkup
cannot be forgotten: the checkup needs no PR, and closing its issue unblocks.

Run by .github/workflows/architecture-checkup.yml after every merge into main.
Usage: python3 scripts/architecture_checkup.py [--dry-run | --check-overdue]   (needs `gh`)
"""
from __future__ import annotations

import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABEL = "architecture-checkup"
EVERY = 15
DEADLINE_DAYS = 7
TITLE = "架构体检"


def should_open(last_checkup: dict | None, merged_since: int) -> bool:
    if last_checkup is None:
        return True
    # The open checkup covers everything merged since; do not pile up a second one.
    return last_checkup["state"] != "OPEN" and merged_since >= EVERY


def overdue(open_checkups: list[dict], now: datetime) -> list[str]:
    """Problems for checkup issues open longer than DEADLINE_DAYS."""
    problems = []
    for issue in open_checkups:
        created = datetime.fromisoformat(issue["createdAt"].replace("Z", "+00:00"))
        days = (now - created).total_seconds() / 86400
        if days > DEADLINE_DAYS:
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


def check_overdue() -> int:
    found = json.loads(gh("issue", "list", "--label", LABEL, "--state", "open",
                          "--limit", "100", "--json", "number,createdAt"))
    problems = overdue(found, datetime.now(timezone.utc))
    for problem in problems:
        print(problem)
    if not problems:
        print(f"Architecture checkup: none overdue ({len(found)} open).")
    return 1 if problems else 0


def main() -> int:
    if "--check-overdue" in sys.argv:
        return check_overdue()
    dry = "--dry-run" in sys.argv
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
