#!/usr/bin/env python3
"""Architecture checkup trigger: one checkup issue per batch of 15 merged PRs,
and reminders on open issues carrying ``<!-- review-after-merges: N -->``.

AGENTS.md ("Architecture rules") says the whole project gets a periodic
architecture checkup. This script makes the trigger a machine step instead of
something to remember.

Merge ledger: every PR merged into main after ``LEDGER_ORIGIN`` (when checkup
#524 was opened), ordered by ``(merged_at, number)``, is cut into batches of
``EVERY``: batch k is items 15(k-1)+1 … 15k; the rest is the remainder. Each new
checkup issue carries ``<!-- checkup-batch: k first=#A last=#B -->`` naming the
batch it covers; a checkup opened after the origin but before markers existed
(``LEGACY_BEFORE``: only #571) claims the lowest unclaimed batch in opening order.
Any other checkup without a marker (opened by hand) claims nothing and ``--status``
lists it as not counted. A run opens an issue only
for the lowest unclaimed full batch, and only while no checkup issue is open,
so at most one is open and the backlog waits for it. It re-reads the checkup
issues just before creating one, so a repeated, concurrent or retried run does
not open a second issue for the same batch. A failed or incomplete read (a page
that errors, or a ledger that disagrees with a batch marker) stops the run with
an error and opens nothing. The workflow also runs when a checkup issue is
closed, so the next batch opens without waiting for another merge.

``--status`` (read-only) lists every batch: due, opened, taken (the issue has a
comment by a person), completed (closed with a report comment: one carrying
``<!-- checkup-report -->``, whoever posted it, or for the legacy #571 a heading
naming 架构体检), failed (closed without one) or unverified (the records could not
be read completely).

It also scans open issues for ``<!-- review-after-merges: N -->``: once at least
``N`` PRs have merged into main since the issue was opened, it posts one
reminder comment mentioning ``@Jiaze-Li`` and adds the ``review-due`` label.

Each new checkup issue also lists open issues that may be stale: a PR merged
since the previous batch's last merge mentions them (a PR that finished the work
but said ``Refs #N``, or fixed it in passing) or nobody touched them for
``STALE_DAYS`` days. The roadmap, the checkup issues and the issues that Docs
Guard keeps open (baseline owners and Planned rules) are left out. Whoever takes
the checkup verifies each against ``HEAD`` and closes the stale ones with a reason.

``--check-overdue`` (run by the Docs Guard workflow on every PR) fails when a
checkup issue has been open—or a ``review-due`` issue has been marked due—for
more than ``DEADLINE_DAYS`` days, so neither can be forgotten: closing the
issue unblocks.

The issue also lists the batch's delivery-evidence gaps (``scripts/delivery_evidence.py``:
merged PRs without a Draft → Ready event, a pr-bot READY or an acceptance map for the
merged HEAD); an incomplete read is listed as unverified.

``--replay FILE`` runs the trigger (or ``--status``) against recorded or
synthetic data in a JSON file instead of GitHub; writes are printed, never sent.

Run by .github/workflows/architecture-checkup.yml after every merge into main and
when a checkup issue is closed.
Usage: python3 scripts/architecture_checkup.py [--dry-run | --status | --check-overdue] [--replay FILE]
       (needs `gh` unless --replay)
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_duplicate_implementations as copies  # noqa: E402
import delivery_evidence  # noqa: E402  (scripts/ is not a package)

ROOT = Path(__file__).resolve().parent.parent
LABEL = "architecture-checkup"
REVIEW_DUE_LABEL = "review-due"
REVIEW_DUE_MARKER = "<!-- review-due -->"
REVIEW_DUE_TS_RE = re.compile(r"<!--\s*review-due:\s*([^\s>]+)\s*-->")
REVIEW_MENTION = "@Jiaze-Li"
REVIEW_MARKER_RE = re.compile(r"<!--\s*review-after-merges:\s*(\d+)\s*-->")
EVERY = 15
# Checkup #524 was opened here; the merge ledger counts PRs merged into main after it.
LEDGER_ORIGIN = "2026-12-15T01:06:43Z"
BATCH_MARKER_RE = re.compile(r"<!--\s*checkup-batch:\s*(\d+)\s+first=#(\d+)\s+last=#(\d+)\s*-->")
# Batch markers were introduced here; an unmarked checkup opened between the origin and
# this time (only #571) is the legacy one that claims a batch. Later unmarked ones claim none.
LEGACY_BEFORE = "2026-12-18T00:00:00Z"
REPORT_MARKER = "<!-- checkup-report -->"
DEADLINE_DAYS = 7
TITLE = "架构体检"
# A legacy checkup (no batch marker) predates REPORT_MARKER: its report is a comment
# with a heading that names the checkup, e.g. #571's "## 12 月 17 日架构体检".
LEGACY_REPORT_RE = re.compile(rf"^#{{1,6}}[ \t]+[^\n]*{TITLE}", re.M)
STALE_DAYS = 14
ROADMAP_ISSUE = 323
PLANNED_RE = re.compile(r"Planned #(\d+)")


class LedgerError(RuntimeError):
    """The merge or checkup records are incomplete or disagree; nothing may be opened."""


def _merged_at(pr: dict) -> str | None:
    return pr.get("mergedAt") or pr.get("merged_at")


def merge_ledger(merged_prs: list[dict], origin: str = LEDGER_ORIGIN) -> list[dict]:
    """PRs merged after ``origin``, once each, in merge order (merged_at, then number)."""
    start = _parse_iso(origin)
    rows = {}
    for pr in merged_prs:
        at = _merged_at(pr)
        if at and _parse_iso(at) > start:
            rows[pr["number"]] = {"number": pr["number"], "merged_at": at}
    return sorted(rows.values(), key=lambda r: (_parse_iso(r["merged_at"]), r["number"]))


def split_batches(ledger: list[dict]) -> tuple[list[list[dict]], list[dict]]:
    full = len(ledger) // EVERY
    return [ledger[i * EVERY:(i + 1) * EVERY] for i in range(full)], ledger[full * EVERY:]


def _created_at(issue: dict) -> str:
    return issue.get("createdAt") or issue["created_at"]


def _is_open(issue: dict) -> bool:
    return issue.get("state", "open").lower() == "open"


def assign_batches(checkups: list[dict], batches: list[list[dict]],
                   origin: str = LEDGER_ORIGIN) -> dict[int, dict]:
    """Batch number -> the checkup issue that covers it.

    A marked issue claims its batch; an unmarked legacy one (#571, see ``legacy_checkups``)
    claims the lowest unclaimed batch in opening order; any other unmarked one claims none.
    Raises LedgerError when a claim does not match the ledger (a page went missing)."""
    start = _parse_iso(origin)
    claims: dict[int, dict] = {}
    for issue in sorted(checkups, key=lambda i: (_parse_iso(_created_at(i)), i["number"])):
        if _parse_iso(_created_at(issue)) <= start:
            continue
        match = BATCH_MARKER_RE.search(issue.get("body") or "")
        if not match:
            continue
        k, first, last = (int(g) for g in match.groups())
        if k > len(batches) or (batches[k - 1][0]["number"], batches[k - 1][-1]["number"]) != (first, last):
            raise LedgerError(f"checkup #{issue['number']} covers batch {k} (#{first}…#{last}), "
                              f"but the merge ledger read now does not match it")
        claims.setdefault(k, issue)
    k = 1
    for issue in legacy_checkups(checkups, origin):
        while k in claims:
            k += 1
        if k > len(batches):
            raise LedgerError(f"checkup #{issue['number']} has no full batch in the merge ledger read now")
        claims[k] = issue
    return claims


def _unmarked_after_origin(checkups: list[dict], origin: str) -> list[dict]:
    start = _parse_iso(origin)
    return sorted((i for i in checkups if _parse_iso(_created_at(i)) > start
                   and not BATCH_MARKER_RE.search(i.get("body") or "")),
                  key=lambda i: (_parse_iso(_created_at(i)), i["number"]))


def legacy_checkups(checkups: list[dict], origin: str = LEDGER_ORIGIN) -> list[dict]:
    """Unmarked checkups opened after ``origin`` and before markers existed (#571)."""
    end = _parse_iso(LEGACY_BEFORE)
    return [i for i in _unmarked_after_origin(checkups, origin) if _parse_iso(_created_at(i)) < end]


def uncounted_checkups(checkups: list[dict], origin: str = LEDGER_ORIGIN) -> list[dict]:
    """Unmarked checkups opened after markers existed (by hand): they cover no batch."""
    legacy = {i["number"] for i in legacy_checkups(checkups, origin)}
    return [i for i in _unmarked_after_origin(checkups, origin) if i["number"] not in legacy]


def is_report(issue: dict, comment: dict) -> bool:
    """A checkup report: it carries REPORT_MARKER (whoever posted it); on a legacy
    checkup without a batch marker, a heading naming the checkup also counts."""
    body = comment.get("body") or ""
    if REPORT_MARKER in body:
        return True
    return not BATCH_MARKER_RE.search(issue.get("body") or "") and bool(LEGACY_REPORT_RE.search(body))


def next_batch(batches: list[list[dict]], claims: dict[int, dict], checkups: list[dict]) -> int | None:
    """The batch to open now: the lowest unclaimed full batch, and only while no checkup is open."""
    if any(_is_open(issue) for issue in checkups):
        return None
    return next((k for k in range(1, len(batches) + 1) if k not in claims), None)


def batch_state(issue: dict | None, comments: list[dict] | None) -> str:
    if issue is None:
        return "应查"
    if comments is None:
        return "未验证"
    report = any(is_report(issue, c) for c in comments)
    if _is_open(issue):
        by_person = any(((c.get("user") or {}).get("type") or "User") != "Bot" for c in comments)
        return "已接手" if by_person or report else "已开单"
    return "已完成" if report else "失败"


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


def kept_open_issues(root: Path) -> set[int]:
    """Issues that must stay open while their reason lasts: Docs Guard fails when a
    non-empty baseline's owner or a Planned rule's issue is closed."""
    sys.path.insert(0, str(root / "scripts"))
    import check_docs  # noqa: E402  (sibling script)

    keep = {ROADMAP_ISSUE} | {n for n in check_docs.BASELINE_OWNERS.values() if n}
    for index in [root / check_docs.RULES_INDEX, *sorted((root / "docs/architecture").glob("*/INDEX.md"))]:
        if index.is_file():
            keep |= {int(n) for n in PLANNED_RE.findall(index.read_text(encoding="utf-8"))}
    return keep


def stale_issue_candidates(issues: list[dict], merged_refs: dict[int, list[int]],
                           now: datetime, keep: set[int]) -> list[dict]:
    """Open issues to verify at the checkup: a merged PR mentions them, or idle STALE_DAYS."""
    candidates = []
    for issue in sorted(issues, key=lambda i: i["number"]):
        number = issue["number"]
        if ("pull_request" in issue or issue.get("state", "open").lower() != "open"
                or number in keep or LABEL in _issue_labels(issue)):
            continue
        reasons = []
        prs = sorted(merged_refs.get(number) or [])
        if prs:
            reasons.append("上次体检后合并的 PR 提到它：" + "、".join(f"#{n}" for n in prs))
        idle = int((now - _parse_iso(issue.get("updated_at") or issue["updatedAt"])).total_seconds() // 86400)
        if idle >= STALE_DAYS:
            reasons.append(f"{idle} 天没有动静")
        if reasons:
            candidates.append({"number": number, "title": issue.get("title", ""), "reasons": reasons})
    return candidates


def merged_prs_mentioning(timeline: list[dict], repo: str | None,
                          since: datetime | None = None) -> list[int]:
    """Merged PRs of this repository that cross-reference the issue (issue timeline events),
    mentioned at or after ``since`` (the previous checkup; older mentions were checked then).

    GitHub records a ``cross-referenced`` event on the issue for a mention anywhere in the
    PR: its description, a comment or a commit message. Example: PR #465 names #322 only
    in its description, and #322's timeline has the event from #465 one second after the
    PR was opened (2026-12-12T16:18:29Z). So a ``Refs #N`` line in a description is seen."""
    prs = set()
    for event in timeline:
        if event.get("event") != "cross-referenced":
            continue
        if since and event.get("created_at") and _parse_iso(event["created_at"]) < since:
            continue
        source = (event.get("source") or {}).get("issue") or {}
        pull = source.get("pull_request") or {}
        if not pull.get("merged_at"):
            continue
        if repo and (source.get("repository") or {}).get("full_name", repo).lower() != repo.lower():
            continue
        prs.add(source["number"])
    return sorted(prs)


def logic_review(root: Path) -> str:
    """Report candidates, never assume equal bodies have the same scientific meaning."""
    try:
        members = copies.scan(root, logic=True)
        if not members:
            return "未验证，未读到工作流 Logic 成员。"
        groups = copies.duplicates([m for m in members if m.key.startswith("func ")])
    except (OSError, UnicodeError) as error:
        return f"未验证，读取工作流 Logic 失败（{type(error).__name__}）。"
    rows = []
    for key, matches in sorted(groups.items()):
        for group in matches:
            locations = "、".join(f"`{Path(m.path).name}:{m.line}`" for m in group)
            rows.append(f"- `{key.split('(')[0]}` {locations}")
    if not rows:
        return "未发现跨工作流同签名、同实现的函数。"
    return f"共 {len(rows)} 组候选（最多列 10 组）。\n\n" + "\n".join(rows[:10])


def stale_section(candidates: list[dict] | None) -> str:
    if candidates is None:
        return ""
    if not candidates:
        lines = "没有。"
    else:
        lines = "\n".join(f"- [ ] #{c['number']} {c['title']}（{'；'.join(c['reasons'])}）"
                          for c in candidates)
    return f"""
## 可能过期的 open issue（{len(candidates)} 个）

上次体检后合并的 PR 提到、或 {STALE_DAYS} 天没有动静的 open issue（路线图、体检 issue、基线负责 issue 和 Planned 规矩的 issue 不列）。逐个对照当前 `HEAD` 核对：

{lines}
"""


def batch_marker(k: int, batch: list[dict]) -> str:
    return f"<!-- checkup-batch: {k} first=#{batch[0]['number']} last=#{batch[-1]['number']} -->"


def issue_body(numbers: dict[str, int], k: int, batches: list[list[dict]], remainder: list[dict],
               previous: dict | None, stale: list[dict] | None = None,
               delivery: str = "", logic: str = "未验证。") -> str:
    """Body of the checkup issue for batch ``k`` (1-based) of the merge ledger."""
    table = "\n".join(f"| {name} | {value} |" for name, value in numbers.items())
    batch = batches[k - 1]
    prs = "、".join(f"#{pr['number']}" for pr in batch)
    backlog = len(batches) - k
    since = (f"上次体检：#{previous['number']}（第 {k - 1} 批）。请与它的数字对比。"
             if previous else "这是第一次体检，以下数字就是基线。")
    queue = (f"之后还积压 {backlog} 个完整批次、余 {len(remainder)} 个 PR；本单关闭后自动开下一批。"
             if backlog else f"之后余 {len(remainder)} 个 PR，不足一批。")
    trial = ""
    if 8 <= k <= 10:
        trial = (
            "\n  - 真实流程复盘（第 8–10 批试行）：只读追踪一条用户流程，优先选本批变化大、影响科研结果或跨模块的路径。"
            "先用一页以内的日常语言说明从输入到输出，谁做了哪些判断、计算和保存，再从一个可见结果反查来源，指出默认值、静默过滤或失败、重复计算和职责重叠。"
            "按源码还原，可用合成或获准的数据离线验证。另附代码位置，不贴私有数据，区分实测、源码、推测和未验证处。"
            "\n  - 再问：需求不变，今天重做还会这样设计吗？对可疑设计比较维护复杂度、保留与移除的风险、"
            "实际收益和更简单的替代，建议保留、简化、移除或待验证。记录这次复盘独有的发现和额外耗时，未知就注明。"
        )
        if k == 10:
            trial += " 本单关闭后停止试行，系统会另开评估单汇总三批的发现与成本。"
    return f"""{batch_marker(k, batch)}
由 `scripts/architecture_checkup.py` 自动开出：从体检 #524 开单起，按合并进 main 的顺序每 {EVERY} 个 PR 一批，本单负责第 {k} 批（#{batch[0]['number']} … #{batch[-1]['number']}，共 {len(batch)} 个）。{since}{queue}

本批 PR：{prs}

## 故障隔离与复用

从本批改动或已知失败里选相关路径。独立产出能否在另一项失败时保留？换样或取消后会不会混入旧结果？按 `specs/02_STRUCTURE.md` 第 3 节用反例复核，未实测要注明。无需每批遍查全部工作流。

<details>
<summary>Logic 复用线索（当前快照，不计入 State 基线）</summary>

{logic}

</details>

只跟进与本批或已知风险相关的线索。核实物理定义、单位和失败语义，复用已有工单。候选不自动算缺陷，改名或不同写法的重复仍需判断。

## 当前基线数字

| 指标 | 数值 |
|---|---|
{table}
{stale_section(stale)}{delivery}
## 怎么做

- 用全新上下文、全项目视角，对照 `docs/architecture/INDEX.md` 的 7 条规矩看整个项目，尤其是标为 Checkup 的规矩（没有自动检查的部分）。
- 对照 `docs/DOCS_MAP.md` 看文档：标为 Checkup 或没有对应代码的文档逐份核对是否还和代码、做法一致；不再起作用的文档提议删除或改角色；「Undescribed code」里每一行的理由是否还成立。
- 与上次体检的数字对比，说明变好还是变坏、原因是什么。
- 每个问题开一个 `tech-debt` issue（写明重新考虑的触发条件）；同类问题反复出现，就追问「什么检查本可以拦住它」，提议补一条规矩或检查。
- 在同一份报告中写一小段「Trust 审查」。从本批变更或历史失败中找仍靠 AI 自觉或人工留意的重要风险，即使尚未出错也可提出。用证据说明现有保障、能否从设计上消除或用自动检查发现、收益是否值得成本。用历史反例或同类任务复核上轮改进，记录效果，证据不足写「待验证」。允许无新发现，不要求每批改动。{trial}
- 在当前 `main` 上把全部界面流程在虚拟机里跑一遍，命令和失败处理见 `scripts/gui_validation/README.md` 的「Replay of every flow at each checkup」。报告逐个写结果；虚拟机不可用就写「界面流程未跑」，上一批也没跑就在报告里请 Jack 接上外接盘。
- 不再起作用的规矩提议删除。
- 上面列出的可能过期的 issue 逐个核对：已经做完、不再需要或重复的，评论一句理由（重复的指向原 issue）后关闭；仍然有效的留着。拿不准、或关不关涉及产品方向的，在报告里列出来问 Jack。报告写明关了哪些。
- 报告作为本 issue 的评论，第一行写 `{REPORT_MARKER}`（`--status` 只认带这一行的评论为报告；没有它，本单关闭后本批记为失败），写完关闭本 issue。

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
        if not isinstance(items, list):
            raise LedgerError(f"merged PR page {page} did not return a list")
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


def fetch_checkups() -> list[dict]:
    items = gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues?labels={LABEL}&state=all&per_page=100")
    return [i for i in items if "pull_request" not in i]


def read_ledger() -> tuple[list[list[dict]], list[dict], list[dict], dict[int, dict]]:
    """Batches, remainder, checkup issues and batch claims, read from GitHub in full."""
    batches, remainder = split_batches(merge_ledger(fetch_merged_prs_since(LEDGER_ORIGIN)))
    checkups = fetch_checkups()
    return batches, remainder, checkups, assign_batches(checkups, batches)


def fetch_stale_candidates(root: Path, since_iso: str | None) -> list[dict]:
    open_items = gh_api_paginated("repos/{owner}/{repo}/issues?state=open&per_page=100")
    keep = kept_open_issues(root)
    issues = [i for i in open_items if "pull_request" not in i and i["number"] not in keep
              and LABEL not in _issue_labels(i)]
    repo = os.environ.get("GH_REPO")
    since = _parse_iso(since_iso) if since_iso else None
    refs = {i["number"]: merged_prs_mentioning(
        gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues/{i['number']}/timeline?per_page=100"),
        repo, since) for i in issues}
    return stale_issue_candidates(issues, refs, datetime.now(timezone.utc), keep)


def rework_section(records: list[dict], previous: list[dict]) -> str:
    """Commits after first Ready are leads, not findings. Count each PR once per file."""
    current = {r["number"]: r["timeline"] for r in records}
    by_file: dict[str, dict[int, str]] = {}
    changes, unknown = [], []
    remaining = 60  # Bound extra commit lookups in the five-minute checkup job.
    for number in [*current, *(pr["number"] for pr in previous)]:
        timeline = (current[number] if number in current else
                    gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues/{number}/timeline?per_page=100"))
        ready = next((e.get("created_at") for e in timeline if e["event"] == "ready_for_review"), None)
        if not ready or any(e["event"] == "head_ref_force_pushed" for e in timeline):
            unknown.append(f"#{number}")
            continue
        # GitHub timeline dates are UTC. Use committer time, not author time or push count.
        commits = {e["sha"] for e in timeline if e["event"] == "committed"
                   and _parse_iso(e["committer"]["date"]) > _parse_iso(ready)}
        count = 0
        remaining -= len(commits)
        if remaining < 0:
            raise ValueError("commit lookup budget exceeded")
        for sha in sorted(commits):
            if not re.fullmatch("[0-9a-f]{40}", sha):
                raise ValueError("invalid commit")
            pages = json.loads(gh("api", "--paginate", "--slurp",
                                  f"repos/{{owner}}/{{repo}}/commits/{sha}?per_page=100"))
            # Read parents from the same commit response as files, even on sparse timelines.
            if not pages or not isinstance(pages[0]["parents"], list):
                raise ValueError("incomplete commit details")
            if len(pages[0]["parents"]) != 1:
                continue
            count += 1
            files = [f["filename"] for page in pages for f in page["files"]]
            if len(files) >= 3000:
                raise ValueError("incomplete commit file list")
            for path in files:
                by_file.setdefault(path, {})[number] = sha
        if number in current and count:
            changes.append(f"#{number} ×{count}")

    repeated = [(path, prs) for path, prs in by_file.items() if len(prs) >= 2 and current.keys() & prs.keys()]
    lines = ["", "## 返工线索", "",
             "本批首次转正式后的非合并提交（按提交时间，含再次转草稿后的修改）：" + ("、".join(changes) or "未观察到。"),
             f"最多回看前两批，共看 {len(current) + len(previous)} 个 PR。同一文件涉及至少两个 PR 且本批仍有修改，"
             f"共 {len(repeated)} 个文件，最多列 5 个，每个 PR 链接一例。"]
    if unknown:
        lines.append("无转正式记录或有强推，未计入：" + "、".join(unknown))
    for path, prs in sorted(repeated, key=lambda pair: (-len(pair[1]), pair[0]))[:5]:
        links = "、".join(f"[#{n}](https://github.com/Jiaze-Li/SpinLab/commit/{sha})"
                         for n, sha in sorted(prs.items()))
        safe_path = re.sub(r"[`\r\n]", "_", path)[:200]
        lines.append(f"- `{safe_path}`（{len(prs)} 个 PR）{links}")
    lines.append("抽查一组，核对失败或评审记录，区分追加需求、环境和逻辑问题。提交次数不能证明缺陷或耗时。下批复核。")
    return "\n".join(lines) + "\n"


def delivery_section(batch: list[dict], previous: list[dict] | None = None) -> str:
    """The batch's delivery-evidence gaps; a failed read is reported as unverified, not as none."""
    try:
        records = delivery_evidence.fetch_records([pr["number"] for pr in batch],
                                                  lambda *a: json.loads(gh(*a)))
    except Exception as error:  # noqa: BLE001  any failure must show in the issue, never vanish
        return delivery_evidence.section(None, f"{type(error).__name__}: {error}")
    body = delivery_evidence.section(records)
    try:
        return body + rework_section(records, previous or [])
    except (subprocess.CalledProcessError, OSError, ValueError, TypeError, KeyError):
        return body + "\n## 返工线索\n\n未验证：时间线、文件读取不完整或超过 60 次提交，保留上面的交付记录。\n"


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


def open_trial_evaluation(claims: dict[int, dict], dry: bool) -> None:
    """The serialized trigger creates this ordinary issue before opening batch 11."""
    last = claims.get(10)
    if not last or _is_open(last) or 11 in claims:
        return
    marker = f"<!-- workflow-trial-evaluation: #{last['number']} -->"
    # Include closed evaluations on retries, without relying on GitHub search indexing.
    items = gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues?state=all&since={_created_at(last)}&per_page=100")
    if any("pull_request" not in i and marker in (i.get("body") or "") for i in items):
        return
    reports = "、".join(f"第 {k} 批 #{claims[k]['number']}" if k in claims else f"第 {k} 批缺失"
                       for k in (8, 9, 10))
    body = f"""{marker}
真实流程复盘试行已停止。请核对体检报告（{reports}），在本单评论中给出评估。

- 逐批列出常规体检遗漏、复盘独有的发现及影响，附证据。区分无新增发现和缺少报告或证据。
- 比较实际收益、额外耗时、维护复杂度、继续与停止的风险及更简单的做法。未知成本注明未知。
- 建议保留、缩减或停止，说明理由。证据不足写待验证。记录结论后关闭，本单不会自动恢复试行。
"""
    if dry:
        print(body)
    else:
        print(gh("issue", "create", "--title", "评估第 8–10 批真实流程复盘的收益与成本", "--body", body).strip())


def open_due_checkup(dry: bool) -> int:
    """Open the checkup issue for the lowest unclaimed full batch, if one is due."""
    batches, remainder, checkups, claims = read_ledger()
    open_trial_evaluation(claims, dry)
    k = next_batch(batches, claims, checkups)
    open_now = [i["number"] for i in checkups if _is_open(i)]
    print(f"merge ledger: {len(batches)} full batches of {EVERY}, remainder {len(remainder)}; "
          f"claimed: {sorted(claims)}; open checkup: {open_now or 'none'}; to open: {k or 'none'}")
    if k is None:
        return 0
    since = batches[k - 2][-1]["merged_at"] if k > 1 else LEDGER_ORIGIN
    previous = [pr for batch in batches[max(0, k - 3):k - 1] for pr in batch]
    body = issue_body(baseline_numbers(ROOT), k, batches, remainder, claims.get(k - 1),
                      fetch_stale_candidates(ROOT, since), delivery_section(batches[k - 1], previous), logic=logic_review(ROOT))
    if dry:
        print(body)
        return 0
    # Re-read just before writing: a concurrent or earlier interrupted run may have opened it.
    fresh = fetch_checkups()
    if next_batch(batches, assign_batches(fresh, batches), fresh) != k:
        print(f"batch {k}: opened meanwhile or a checkup is open; nothing to do")
        return 0
    gh("label", "create", LABEL, "--force", "--color", "5319E7",
       "--description", f"Periodic architecture checkup (every {EVERY} merged PRs)")
    date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    print(gh("issue", "create", "--title", f"{TITLE} {date}（第 {k} 批）", "--label", LABEL,
             "--body", body).strip())
    return 0


def status() -> int:
    """Print one line per batch: due, opened, taken, completed, failed or unverified."""
    try:
        batches, remainder, checkups, claims = read_ledger()
    except (LedgerError, subprocess.CalledProcessError, ValueError) as error:
        print(f"未验证：合并或体检记录读取不完整（{error}），不报告任何批次完成。")
        return 1
    print(f"合并账本：从 #524 开单（{LEDGER_ORIGIN}）起 {len(batches) * EVERY + len(remainder)} 个 PR，"
          f"{len(batches)} 个完整批次，余 {len(remainder)} 个。")
    incomplete = False
    for k, batch in enumerate(batches, 1):
        issue = claims.get(k)
        comments = None
        if issue is not None:
            try:
                comments = gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues/{issue['number']}/comments?per_page=100")
            except (subprocess.CalledProcessError, ValueError):
                incomplete = True
        state = batch_state(issue, comments)
        ref = f"#{issue['number']}" if issue else "—"
        print(f"第 {k} 批  #{batch[0]['number']}…#{batch[-1]['number']}  体检单 {ref}  {state}")
    if remainder:
        print("余数：" + "、".join(f"#{pr['number']}" for pr in remainder))
    for issue in uncounted_checkups(checkups):
        print(f"不计入：体检单 #{issue['number']} 没有 checkup-batch 标记（手动开的），不认领任何批次")
    return 1 if incomplete else 0


class ReplayGitHub:
    """Stands in for `gh` on recorded or synthetic data. Writes change only this
    in-memory copy and are printed; nothing is sent to GitHub."""

    def __init__(self, data: dict):
        self.pulls = [dict(pr) for pr in data.get("pulls", [])]
        self.issues = [dict(i) for i in data.get("issues", [])]
        self.comments = {int(n): list(c) for n, c in data.get("comments", {}).items()}
        self.timelines = {int(n): list(t) for n, t in data.get("timelines", {}).items()}
        self.clock = data.get("now", LEDGER_ORIGIN)
        self.failures: list[str] = list(data.get("fail", []))
        self.writes: list[str] = []

    def _fail_once(self, what: str) -> None:
        if what in self.failures:
            self.failures.remove(what)
            raise subprocess.CalledProcessError(1, ["gh", what])

    def tick(self, at: str | None = None) -> str:
        current = _parse_iso(self.clock)
        later = _parse_iso(at) if at else current
        self.clock = max(current, later).strftime("%Y-%m-%dT%H:%M:%SZ")
        return self.clock

    def merge(self, number: int, at: str) -> None:
        self.pulls.append({"number": number, "merged_at": at, "updated_at": at})
        self.tick(at)

    def close(self, number: int) -> None:
        self._issue(number)["state"] = "closed"

    def comment(self, number: int, body: str, user_type: str = "User") -> None:
        self.comments.setdefault(number, []).append({"body": body, "user": {"type": user_type}})
        self._issue(number)["comments"] = len(self.comments[number])

    def _issue(self, number: int) -> dict:
        return next(i for i in self.issues if i["number"] == number)

    def gh(self, *args: str) -> str:
        pull = re.search(r"/pulls/(\d+)$", args[1]) if args[:1] == ("api",) else None
        if pull:
            self._fail_once(f"pull {pull.group(1)}")
            number = int(pull.group(1))
            found = next((pr for pr in self.pulls if pr["number"] == number), None)
            if found is None:
                raise subprocess.CalledProcessError(1, ["gh", "api", args[1]])
            return json.dumps({"number": number, "head": {"sha": found.get("head_sha", f"{number:040x}")}})
        if args[:1] == ("api",) and "pulls?" in args[1]:
            page = int(re.search(r"[?&]page=(\d+)", args[1]).group(1))
            self._fail_once(f"pulls page {page}")
            ordered = sorted(self.pulls, key=lambda pr: (pr["updated_at"], pr["number"]), reverse=True)
            return json.dumps(ordered[(page - 1) * 100:page * 100])
        if args[:3] == ("api", "--paginate", "--slurp"):
            endpoint = args[3]
            self._fail_once(endpoint.split("?")[0].replace("repos/{owner}/{repo}/", ""))
            if f"labels={LABEL}" in endpoint:
                return json.dumps([[dict(i) for i in self.issues if LABEL in _issue_labels(i)]])
            if "issues?state=all&since=" in endpoint:
                return json.dumps([self.issues])
            if "issues?state=open" in endpoint:
                return json.dumps([[dict(i) for i in self.issues if _is_open(i)]])
            match = re.search(r"issues/(\d+)/comments", endpoint)
            if match:
                return json.dumps([self.comments.get(int(match.group(1)), [])])
            match = re.search(r"issues/(\d+)/timeline", endpoint)
            if match:
                return json.dumps([self.timelines.get(int(match.group(1)), [])])
            return json.dumps([[]])
        if args[:2] == ("issue", "create"):
            self._fail_once("issue create")
            number = max([i["number"] for i in self.issues] + [p["number"] for p in self.pulls]) + 1
            body = args[args.index("--body") + 1]
            self.issues.append({"number": number, "title": args[args.index("--title") + 1], "state": "open",
                                "created_at": self.tick(), "body": body, "comments": 0,
                                "labels": [{"name": args[args.index("--label") + 1]}] if "--label" in args else []})
            self.writes.append(f"issue create #{number}")
            print(f"[replay, not sent] issue create #{number}: {body.splitlines()[0]}")
            return f"https://github.com/replay/issues/{number}"
        self.writes.append(" ".join(args[:3]))
        print(f"[replay, not sent] gh {' '.join(args[:3])}")
        return ""


def run_replay(data: dict, status_only: bool = False) -> int:
    """Run the trigger or --status on replay data; ``steps`` (optional) drive a whole journey."""
    global gh
    fake = ReplayGitHub(data)
    real, gh = gh, fake.gh
    rc = 0
    try:
        for step in data.get("steps") or [{"do": "status" if status_only else "run"}]:
            action = step["do"]
            if step.get("note"):
                print(f"\n== {step['note']}")
            if action == "merge":
                fake.merge(step["number"], step["at"])
            elif action == "close":
                fake.close(step["issue"])
            elif action == "comment":
                fake.comment(step["issue"], step.get("body", "报告"), step.get("user_type", "User"))
            elif action == "fail":
                fake.failures.append(step["what"])
            elif action == "status":
                rc = status()
            elif action == "tick":
                print(f"clock: {fake.tick(step['at'])}")
            elif action == "show":
                shown = fake._issue(step["issue"]) if "issue" in step else fake.issues[-1]
                print(f"--- body of #{shown['number']}\n{shown['body']}")
            elif action == "overdue":
                open_now = [{"number": i["number"], "createdAt": i["created_at"]} for i in fake.issues
                            if LABEL in _issue_labels(i) and _is_open(i)]
                late = overdue(open_now, _parse_iso(fake.clock))
                print("\n".join(late) or "none overdue")
                rc = 1 if late else 0
            elif action == "run":
                try:
                    rc = open_due_checkup(dry=False)
                except (LedgerError, subprocess.CalledProcessError) as error:
                    print(f"run failed, nothing opened: {error}")
                    rc = 1
            else:
                raise ValueError(f"unknown replay step: {action}")
    finally:
        gh = real
    return rc


def main() -> int:
    if "--replay" in sys.argv:
        path = Path(sys.argv[sys.argv.index("--replay") + 1])
        return run_replay(json.loads(path.read_text(encoding="utf-8")), "--status" in sys.argv)
    if "--check-overdue" in sys.argv:
        return check_overdue()
    if "--status" in sys.argv:
        return status()
    dry = "--dry-run" in sys.argv
    process_review_reminders(dry)
    return open_due_checkup(dry)


if __name__ == "__main__":
    sys.exit(main())
