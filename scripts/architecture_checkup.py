#!/usr/bin/env python3
"""Architecture checkup trigger: one checkup issue for all merged PRs not checked yet,
and reminders on open issues carrying ``<!-- review-after-merges: N -->``.

AGENTS.md ("Architecture rules") says the whole project gets a periodic
architecture checkup. This script makes the trigger a machine step instead of
something to remember.

Merge ledger: every PR merged into main after ``LEDGER_ORIGIN`` (when checkup
#524 was opened), ordered by ``(merged_at, number)``. Each checkup issue carries
``<!-- checkup-batch: k first=#A last=#B count=N -->`` naming the stretch of the
ledger it covers; the rest of the ledger is not checked yet. A new checkup opens
when at least ``EVERY`` PRs are not checked yet, no checkup issue is open and
``MIN_GAP`` has passed since the last one was closed. It covers all of them, so
no backlog of batches can build up. Batches 1–13 were opened under an older
cadence of 15 PRs each and keep their extent (their markers have no count). A
checkup opened after the origin but before markers existed (``LEGACY_BEFORE``:
only #571) claims the lowest unclaimed batch. Any other checkup without a marker
(opened by hand) claims nothing and ``--status`` lists it as not counted. A run
re-reads the checkup issues just before creating one, so a repeated, concurrent
or retried run does not open a second issue. A failed or incomplete read (a page
that errors, or a ledger that disagrees with a batch marker) stops the run with
an error and opens nothing.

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
merged HEAD) and the required tests without a pass that can be checked
(``scripts/required_tests.py``); an incomplete read is listed as unverified.

``--replay FILE`` runs the trigger (or ``--status``) against recorded or
synthetic data in a JSON file instead of GitHub; writes are printed, never sent.

Run by .github/workflows/architecture-checkup.yml after every merge into main.
Usage: python3 scripts/architecture_checkup.py [--dry-run | --status | --check-overdue] [--replay FILE]
       (needs `gh` unless --replay)
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_duplicate_implementations as copies  # noqa: E402
import delivery_evidence  # noqa: E402  (scripts/ is not a package)
import required_tests  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
LABEL = "architecture-checkup"
REVIEW_DUE_LABEL = "review-due"
REVIEW_DUE_MARKER = "<!-- review-due -->"
REVIEW_DUE_TS_RE = re.compile(r"<!--\s*review-due:\s*([^\s>]+)\s*-->")
REVIEW_MENTION = "@Jiaze-Li"
REVIEW_MARKER_RE = re.compile(r"<!--\s*review-after-merges:\s*(\d+)\s*-->")
EVERY = 20
MIN_GAP = timedelta(days=2)
TWO_PATHS_OVER = 30  # merged PRs; a larger checkup walks two real flows
LEGACY_SIZE = 15  # length of batches 1–13, whose markers have no count
# Checkup #524 was opened here; the merge ledger counts PRs merged into main after it.
LEDGER_ORIGIN = "2026-12-15T01:06:43Z"
BATCH_MARKER_RE = re.compile(r"<!--\s*checkup-batch:\s*(\d+)\s+first=#(\d+)\s+last=#(\d+)(?:\s+count=(\d+))?\s*-->")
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


def _created_at(issue: dict) -> str:
    return issue.get("createdAt") or issue["created_at"]


def _is_open(issue: dict) -> bool:
    return issue.get("state", "open").lower() == "open"


def assign_batches(checkups: list[dict], ledger: list[dict], origin: str = LEDGER_ORIGIN
                   ) -> tuple[list[list[dict]], list[dict], dict[int, dict]]:
    """The batches the checkup issues cover, the PRs not checked yet, and batch number -> issue.

    A marked issue claims the stretch its marker names; an unmarked legacy one (#571, see
    ``legacy_checkups``) the lowest unclaimed batch; any other unmarked one claims none.
    Raises LedgerError when a claim does not match the ledger (a page went missing)."""
    marked: dict[int, tuple[dict, tuple[int, int, int]]] = {}
    for issue in sorted(checkups, key=lambda i: (_parse_iso(_created_at(i)), i["number"])):
        match = BATCH_MARKER_RE.search(issue.get("body") or "")
        if not match or _parse_iso(_created_at(issue)) <= _parse_iso(origin):
            continue
        k, first, last, count = (int(g or LEGACY_SIZE) for g in match.groups())
        if marked.setdefault(k, (issue, (first, last, count)))[1] != (first, last, count):
            raise LedgerError(f"checkup #{issue['number']} and #{marked[k][0]['number']} disagree about batch {k}")
    legacy = legacy_checkups(checkups, origin)
    batches: list[list[dict]] = []
    claims: dict[int, dict] = {}
    done = 0
    while marked or legacy:
        k = len(batches) + 1
        if k in marked:
            issue, (first, last, count) = marked.pop(k)
        elif legacy:
            issue, first, last, count = legacy.pop(0), None, None, LEGACY_SIZE
        else:
            raise LedgerError(f"batch {k} has no checkup issue, but batch {min(marked)} has one")
        batch = ledger[done:done + count]
        if len(batch) < count or first and (batch[0]["number"], batch[-1]["number"]) != (first, last):
            raise LedgerError(f"checkup #{issue['number']} covers batch {k} ({count} PRs, #{first}…#{last}), "
                              f"but the merge ledger read now does not match it")
        batches.append(batch)
        claims[k] = issue
        done += count
    return batches, ledger[done:], claims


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


def hold_reason(pending: list[dict], checkups: list[dict], now: datetime) -> str | None:
    """Why no checkup opens now, or None when one is due for all of ``pending``."""
    for issue in checkups:
        if _is_open(issue):
            return f"体检单 #{issue['number']} 还没关闭"
    if len(pending) < EVERY:
        return f"{len(pending)} 个，不足 {EVERY} 个"
    ended = max((_parse_iso(i.get("closed_at") or _created_at(i)) for i in checkups), default=None)
    if ended and now - ended < MIN_GAP:
        return f"距上次体检关闭不足 {MIN_GAP.days} 天"
    return None


def batch_state(issue: dict, comments: list[dict] | None) -> str:
    if comments is None:
        return "未验证"
    report = any(is_report(issue, c) for c in comments)
    if _is_open(issue):
        by_person = any(((c.get("user") or {}).get("type") or "User") != "Bot" for c in comments)
        return "已接手" if by_person or report else "已开单"
    return "已完成" if report else "失败"


def _now() -> datetime:
    return datetime.now(timezone.utc)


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
    return f"<!-- checkup-batch: {k} first=#{batch[0]['number']} last=#{batch[-1]['number']} count={len(batch)} -->"


def issue_body(numbers: dict[str, int], k: int, batch: list[dict], previous: dict | None,
               stale: list[dict] | None = None, delivery: str = "", logic: str = "未验证。") -> str:
    """Body of the checkup issue for ``batch``, the ``k``-th (1-based) stretch of the merge ledger."""
    table = "\n".join(f"| {name} | {value} |" for name, value in numbers.items())
    prs = "、".join(f"#{pr['number']}" for pr in batch)
    paths = 2 if len(batch) > TWO_PATHS_OVER else 1
    since = (f"上次体检：#{previous['number']}（第 {k - 1} 批）。请与它的数字对比。"
             if previous else "这是第一次体检，以下数字就是基线。")
    return f"""{batch_marker(k, batch)}
由 `scripts/architecture_checkup.py` 自动开出：还没查的 PR 满 {EVERY} 个、且距上次体检关闭满 {MIN_GAP.days} 天才开一张，一张覆盖全部还没查的 PR。本单是第 {k} 批（按合并顺序 #{batch[0]['number']} … #{batch[-1]['number']}，共 {len(batch)} 个）。{since}

本批 PR：{prs}

## 故障隔离与复用

从本批改动或已知失败里选相关路径。独立产出能否在另一项失败时保留？换样或取消后会不会混入旧结果？按 `specs/02_STRUCTURE.md` 第 3 节用反例复核，未实测要注明。无需每批遍查全部工作流。

真实流程复盘走同一条路径，不另选：顺着走到可见结果，再从结果反查来源。本批走 {paths} 条，优先选影响科研结果的。整批都没碰 App 的数据、计算、保存或导出/网页展示才写「跳过」，并列出依据。报告写三项：

1. 路径：从输入到可见输出，3–5 步。
2. 反查发现：静默丢字段或吞错、重复规则、两套事实。附代码位置，区分实测、源码、推测。
3. 保留或简化的判断、本批独有的发现、复盘的起止时间。连续三批没有独有发现，就提议删除这项复盘。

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

- 用全新上下文，对照 `docs/architecture/INDEX.md` 的 7 条规矩，只看本批 PR 改到的代码和它们影响到的地方（可能在别的区域），尤其是标为 Checkup 的规矩（没有自动检查的部分）。上次体检之后没变的不重看。
- 对照 `docs/DOCS_MAP.md` 看文档，只核对本批改到的、或本批代码改动可能让它过期的：是否还和代码、做法一致；不再起作用的提议删除或改角色；「Undescribed code」里受影响的行，理由是否还成立。
- 与上次体检的数字对比，只解释变化的：变好还是变坏、原因是什么。没有变化写一句即可。
- 每个问题开一个 `tech-debt` issue（写明重新考虑的触发条件）；同类问题反复出现，就追问「什么检查本可以拦住它」，提议补一条规矩或检查。
- 在同一份报告中写一小段「Trust 审查」，汇总上面各项的发现，不另走路径。允许无新发现，不要求每批改动。
  - 找风险：从本批变更或历史失败中找仍靠 AI 自觉或人工留意的重要风险，即使尚未出错也可提出。用证据说明现有保障、能否从设计上消除或用自动检查发现、收益是否值得成本。
  - 交给已有排序：每个发现写明后果。影响科研结果或数据安全的，在报告的「需要 Jack」里建议是否排进路线图 #323，由 Jack 决定；其余写进 issue，等各自的触发条件。体检不自行改顺序。
  - 核对以往发现：以往体检开出、现在仍开着的 issue，逐个看触发条件到了没有。到了就按 AGENTS.md 接手，或写明卡在哪里、谁来解除，不能只写「继续观察」。用历史反例或同类任务复核上轮改进，记录效果，证据不足写「待验证」。
- 在当前 `main` 上把三类必须验收的界面流程在虚拟机里跑一遍，命令和失败处理见 `scripts/gui_validation/README.md` 的「Replay of the three required flows at each checkup」。报告逐个写结果；虚拟机不可用就写「界面流程未跑」，上一批也没跑就在报告里请 Jack 接上外接盘。
- 不再起作用的规矩提议删除。
- 上面列出的可能过期的 issue 逐个核对：已经做完、不再需要或重复的，评论一句理由（重复的指向原 issue）后关闭；仍然有效的留着；上次报告已核对、之后没有新情况的，写「无变化」即可。拿不准、或关不关涉及产品方向的，在报告里列出来问 Jack。报告写明关了哪些。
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


def read_ledger() -> tuple[list[dict], list[dict]]:
    """The merge ledger and the checkup issues, read from GitHub in full."""
    return merge_ledger(fetch_merged_prs_since(LEDGER_ORIGIN)), fetch_checkups()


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
    remaining = 200  # Bound extra commit lookups in the ten-minute checkup job.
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
             f"回看前一批，共看 {len(current) + len(previous)} 个 PR。同一文件涉及至少两个 PR 且本批仍有修改，"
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
    body = delivery_evidence.section(records) + required_tests.section(
        [(r["number"], required_tests.of_pull(r.get("pull", {}), r.get("comments", []))) for r in records])
    try:
        return body + rework_section(records, previous or [])
    except (subprocess.CalledProcessError, OSError, ValueError, TypeError, KeyError):
        return body + "\n## 返工线索\n\n未验证：时间线、文件读取不完整或超过 200 次提交，保留上面的交付记录。\n"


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


def open_due_checkup(dry: bool) -> int:
    """Open one checkup issue for every merged PR not checked yet, if it is due."""
    ledger, checkups = read_ledger()
    batches, pending, claims = assign_batches(checkups, ledger)
    k = len(batches) + 1
    hold = hold_reason(pending, checkups, _now())
    print(f"merge ledger: {len(ledger)} PRs, {len(batches)} batches claimed, {len(pending)} not checked yet; "
          f"to open: {f'none ({hold})' if hold else k}")
    if hold:
        return 0
    since = batches[-1][-1]["merged_at"] if batches else LEDGER_ORIGIN
    body = issue_body(baseline_numbers(ROOT), k, pending, claims.get(k - 1), fetch_stale_candidates(ROOT, since),
                      delivery_section(pending, batches[-1] if batches else []), logic=logic_review(ROOT))
    if dry:
        print(body)
        return 0
    # Re-read just before writing: a concurrent or earlier interrupted run may have opened it.
    fresh = fetch_checkups()
    if len(assign_batches(fresh, ledger)[0]) + 1 != k or hold_reason(pending, fresh, _now()):
        print(f"batch {k}: opened meanwhile or a checkup is open; nothing to do")
        return 0
    gh("label", "create", LABEL, "--force", "--color", "5319E7",
       "--description", f"Periodic architecture checkup (at least {EVERY} merged PRs)")
    date = _now().strftime("%Y-%m-%d")
    print(gh("issue", "create", "--title", f"{TITLE} {date}（第 {k} 批）", "--label", LABEL,
             "--body", body).strip())
    return 0


def status() -> int:
    """Print one line per batch: opened, taken, completed, failed or unverified; then what is due."""
    try:
        ledger, checkups = read_ledger()
        batches, pending, claims = assign_batches(checkups, ledger)
    except (LedgerError, subprocess.CalledProcessError, ValueError) as error:
        print(f"未验证：合并或体检记录读取不完整（{error}），不报告任何批次完成。")
        return 1
    print(f"合并账本：从 #524 开单（{LEDGER_ORIGIN}）起 {len(ledger)} 个 PR，"
          f"{len(batches)} 批已开单，还没查的 {len(pending)} 个。")
    incomplete = False
    for k, batch in enumerate(batches, 1):
        issue = claims[k]
        comments = None
        try:
            comments = gh_api_paginated(f"repos/{{owner}}/{{repo}}/issues/{issue['number']}/comments?per_page=100")
        except (subprocess.CalledProcessError, ValueError):
            incomplete = True
        print(f"第 {k} 批  #{batch[0]['number']}…#{batch[-1]['number']}  体检单 #{issue['number']}  "
              f"{batch_state(issue, comments)}")
    if pending:
        hold = hold_reason(pending, checkups, _now())
        print("还没查：" + "、".join(f"#{pr['number']}" for pr in pending))
        print(f"第 {len(batches) + 1} 批  {f'未到（{hold}）' if hold else '应查'}")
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

    def now(self) -> datetime:
        return _parse_iso(self.clock)

    def tick(self, at: str | None = None) -> str:
        current = _parse_iso(self.clock)
        later = _parse_iso(at) if at else current
        self.clock = max(current, later).strftime("%Y-%m-%dT%H:%M:%SZ")
        return self.clock

    def merge(self, number: int, at: str) -> None:
        self.pulls.append({"number": number, "merged_at": at, "updated_at": at})
        self.tick(at)

    def close(self, number: int) -> None:
        self._issue(number).update(state="closed", closed_at=self.tick())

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
    global gh, _now
    fake = ReplayGitHub(data)
    real, gh = (gh, _now), fake.gh
    _now = fake.now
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
        gh, _now = real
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
