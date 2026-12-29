#!/usr/bin/env python3
"""Whether each required test of a pull request has a pass that can be checked: commit, environment, result.

`scripts/delivery_checks` alone decides what is required. This file only looks for the evidence, and starts nothing
except `targeted`. Evidence is one of:

- GitHub's own record for the commit: a Cloud Test run (scripts/cloud_full_run.py) or the check run `python-suite`;
- a record line in the pull request (delivery_evidence.test_record), printed by the command that ran the test. For a run on
  Jack's Mac it is the only trace. For one run of several pull requests it names the commit that was tested, which must
  contain this pull request's HEAD. `env=github` is a pointer: the result is still read from GitHub.

States: PASSED, FAILED, NOT_RUN (known not to have run or finished), MISSING (nobody can tell: no usable record),
UNNEEDED (not required) and UNREAD (the records could not be read, so nothing is claimed).

Usage: python3 scripts/required_tests.py targeted   (runs the short tests that delivery_checks lists and prints their record)
The check before a merge is `python3 scripts/delivery_evidence.py PR`, which shows these states too.
"""
from __future__ import annotations

import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_mac  # noqa: E402
import cloud_full_run as cloud  # noqa: E402
import delivery_evidence  # noqa: E402
import run_python_tests  # noqa: E402

PASSED, FAILED, NOT_RUN, MISSING, UNNEEDED, UNREAD = "有效通过", "运行失败", "未运行", "证据缺失", "无需运行", "未验证"
GOOD = (PASSED, UNNEEDED)
FULL, TARGETED_SWIFT, TARGETED, PYTHON, PYTHON_MAC, RESEARCH = TESTS = (
    "full-swift", "targeted-swift", "targeted-checks", "python-suite", "python-mac", "research-e2e")
# Another record that covers the test as well.
COVERED_BY = {TARGETED_SWIFT: (FULL,), PYTHON_MAC: (PYTHON,)}
LOCAL = {FULL: ("local-macos",), TARGETED_SWIFT: ("local-macos",), PYTHON_MAC: ("local-macos",), RESEARCH: ("local-macos",),
         TARGETED: ("local-macos", "local-linux"), PYTHON: ("local-macos", "local-linux")}
CLOUD = {FULL: cloud.SWIFT, RESEARCH: cloud.RESEARCH}
TRUSTED = {"OWNER", "MEMBER", "COLLABORATOR"}  # the repository is public: anyone can comment


@dataclass(frozen=True)
class Result:
    test: str
    state: str
    detail: str = ""

    def __str__(self) -> str:
        return f"{self.test}：{self.state}" + (f"（{self.detail}）" if self.detail else "")


def targeted_commands(checks: list) -> dict[str, list[list[str]]]:
    """The short tests of the list. Its check_* scripts are left out: required GitHub checks run them."""
    commands = [c for c in checks if isinstance(c, list)]
    return {TARGETED_SWIFT: [c for c in commands if "--filter" in c],
            TARGETED: [c for c in commands if "pytest" in c or re.match(r"scripts/test_\w+\.sh$", c[1] if len(c) > 1 else "")]}


def required(base: str, head: str) -> set[str]:
    checks = cloud.minimum_checks(head, base)
    needed = {test for test, commands in targeted_commands(checks).items() if commands}
    suites = cloud.needed_suites(checks)
    needed |= {test for test, suite in CLOUD.items() if suite in suites}
    if any(isinstance(c, dict) and c["id"] == PYTHON and c["required"] for c in checks):
        needed.add(PYTHON)
        if run_python_tests.needed_on_mac(cloud.changed_files(head, base)):
            needed.add(PYTHON_MAC)
    return needed


def records(pull: dict, comments: list[dict]) -> list[dict]:
    """The record lines in the description and the comments, written by someone who may write to the repository."""
    return [m.groupdict() for item in (pull, *comments) if item.get("author_association") in TRUSTED
            for m in delivery_evidence.TEST_RECORD_RE.finditer(item.get("body") or "")]


def contains(commit: str, head: str) -> bool:
    """Whether ``commit`` is ``head`` or was made on top of it, as a merge of several pull requests is."""
    if commit == head:
        return True
    try:
        return ci_mac.api(f"compare/{head}...{commit}?per_page=1")["status"] in ("ahead", "identical")
    except subprocess.CalledProcessError as error:
        if "HTTP 404" in (error.stderr or ""):  # a commit that was never pushed proves nothing
            return False
        raise


def at_github(test: str, commit: str) -> list[Result]:
    """GitHub's own results of a test for one commit."""
    if test == PYTHON:
        states = delivery_evidence.linux_python_states(commit)
        if states & delivery_evidence.UNFINISHED:
            return [Result(test, NOT_RUN, "GitHub 上还没跑完")]
        if not states:
            return []
        return [Result(test, PASSED if states == {"success"} else FAILED, f"GitHub Linux，{commit[:8]}")]
    if test not in CLOUD:
        return []
    found = []
    for run in cloud.suite_runs(commit, CLOUD[test]):
        job = cloud.job_of(run)
        step = cloud.next_step(job)
        where = f"GitHub Mac，{commit[:8]}，{run['html_url']}"
        if step == "passed" and test == RESEARCH and not cloud.every_check_passed(cloud.test_lines(job)):
            found.append(Result(test, MISSING, f"任务是绿的，但没显示每项检查都通过；{where}"))
        elif step in ("passed", "failed") and job["conclusion"] != "cancelled":
            found.append(Result(test, PASSED if step == "passed" else FAILED, where))
        elif step == "wait":
            found.append(Result(test, NOT_RUN, f"还没跑完；{where}"))
        # A run that was cancelled or got no Mac says nothing: Jack's Mac may have done it instead.
    return found


def look(test: str, base: str, head: str, notes: list[dict]) -> Result:
    """The state of one required test."""
    only_his_mac = test == FULL and cloud.needs_jacks_mac(head, base)
    found = []
    for kind in (test, *COVERED_BY.get(test, ())):
        # GitHub's pass does not count for AFM code, nor its Linux part of the Python suite for the Mac's part.
        github_counts = not only_his_mac and not (kind == PYTHON and test == PYTHON_MAC)
        if github_counts:
            found += at_github(kind, head)
        for note in (n for n in notes if n["test"] == kind):
            commit, env = note["commit"], note["env"]
            where = f"{env}，{commit[:8]}"
            if not contains(commit, head):
                found.append(Result(test, MISSING, f"记录的提交 {commit[:8]} 不含本 PR 的 HEAD，或没有推送"))
            elif note["result"] == "not-run":
                found.append(Result(test, NOT_RUN, "PR 里写明没跑"))
            elif env == "github" and commit != head and github_counts:
                found += at_github(kind, commit) or [Result(test, MISSING, f"GitHub 上没有 {commit[:8]} 的结果")]
            elif env in LOCAL[test]:
                found.append(Result(test, PASSED if note["result"] == "passed" else FAILED, where))
            elif env != "github":
                found.append(Result(test, MISSING, f"{where} 不能算这项测试的结果"))
    for state in (PASSED, FAILED, NOT_RUN, MISSING):
        if hit := next((r for r in found if r.state == state), None):
            failed = next((r for r in found if r.state == FAILED), None)
            also = f"；另有一次失败，要先归类：{failed.detail}" if state == PASSED and failed else ""
            return Result(test, state, hit.detail + also)
    if only_his_mac:
        return Result(test, MISSING, "改了 AFM 代码，只认 Jack 的 Mac 上的全量，没有它的记录")
    if test == PYTHON:
        return Result(test, NOT_RUN, "GitHub 没有这个提交的结果")
    return Result(test, MISSING, "没有 GitHub 结果，也没有本机或联合验收的记录")


def evidence(base: str, head: str, pull: dict, comments: list[dict]) -> list[Result]:
    needed, notes = required(base, head), records(pull, comments)
    return [look(test, base, head, notes) if test in needed else Result(test, UNNEEDED) for test in TESTS]


def commits_of(pull: dict) -> tuple[str, str]:
    """Where the change starts and ends, fetched when this checkout lacks it."""
    # GitHub always names merged_at. A record without it is made up for a replay: KeyError before any fetch.
    merged = pull["merge_commit_sha"] if pull["merged_at"] else None
    head = pull["head"]["sha"]
    for commit, ref in ((head, f"refs/pull/{pull['number']}/head"), (merged, merged)):
        if commit and subprocess.run(["git", "cat-file", "-e", f"{commit}^{{commit}}"], capture_output=True).returncode:
            cloud.git("fetch", "-q", "--no-tags", "origin", ref)
    # The first parent of the merge is main before it, however the pull request was merged.
    return cloud.git("merge-base", f"{merged}^1" if merged else "origin/main", head), head


def of_pull(pull: dict, comments: list[dict]) -> list[Result]:
    """All tests of a pull request. What cannot be read is UNREAD, never a gap and never a pass."""
    try:
        base, head = commits_of(pull)
        with ci_mac.one_try():
            return evidence(base, head, pull, comments)
    except (delivery_evidence.RecordsError, subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError, IndexError) as error:
        return [Result("全部必要测试", UNREAD, f"读取失败：{type(error).__name__}")]


def of_head(head: str) -> list[Result]:
    """All tests of the open pull request that ends at ``head``."""
    try:
        pull = next(p for p in ci_mac.api(f"commits/{head}/pulls") if p["state"] == "open" and p["head"]["sha"] == head)
        comments = delivery_evidence.comments_of(pull["number"])
    except (StopIteration, subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError) as error:
        return [Result("全部必要测试", UNREAD, f"读取失败：{type(error).__name__}")]
    return of_pull(pull, comments)


def gaps(results: list[Result]) -> list[Result]:
    return [r for r in results if r.state not in GOOD]


def section(rows: list[tuple[int, list[Result]]]) -> str:
    """Checkup-issue section: the required tests of the batch that lack a pass."""
    short = [(number, gaps(results)) for number, results in rows if gaps(results)]
    body = "\n".join(f"- [ ] #{number}：" + "；".join(map(str, results)) for number, results in short) or "没有。"
    count = {state: sum(r.state == state for _, results in rows for r in results)
             for state in (PASSED, UNNEEDED, NOT_RUN, FAILED, MISSING, UNREAD)}
    total = "、".join(f"{state} {n}" for state, n in count.items() if n)
    return f"""
## 必要测试证据（{len(short)} 个 PR 有缺口）

每项必要测试（按现行 `scripts/delivery_checks` 判定）在合并的 HEAD 上有没有可核对的通过记录。合计：{total or '没有 PR'}。
「未运行」是确知没跑，「证据缺失」是没有可用的记录、看不出跑没跑，「{UNREAD}」是没读到记录，用 `python3 scripts/delivery_evidence.py PR号` 重查。
逐个归类写进报告：结果只写成文字、没有记录行的，先读验收映射正文，注明是文字记录。不为补记录重跑历史版本：先看后来哪次全量已经包含这个改动。确有后果的开 issue 接手：

{body}
"""


def run_targeted() -> int:
    """Run the short tests that this commit requires and print the record lines."""
    import test_machine_guard

    head = test_machine_guard.candidate()
    commands = targeted_commands(cloud.minimum_checks(head))
    status = 0
    for test, group in commands.items():
        if not group:
            continue
        codes = [subprocess.call(command) for command in group]
        if test_machine_guard.candidate() != head:
            raise ValueError("HEAD changed during verification. Discard this result.")
        status |= any(codes)
        print(delivery_evidence.test_record(test, head, not any(codes)), flush=True)
    if not any(commands.values()):
        print("[tests] this change requires no targeted test")
    return int(status)


if __name__ == "__main__":
    if sys.argv[1:] != ["targeted"]:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    try:
        sys.exit(run_targeted())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"[tests] NOT VERIFIED: {error}", file=sys.stderr)
        sys.exit(1)
