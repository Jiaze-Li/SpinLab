#!/usr/bin/env python3
"""Decides whether the exported snapshot may be published: nothing to publish, publish, or hold.

Exit codes: 0 no meaningful change, 10 publish, 4 held because published content would disappear (one line
`HELD {json}` says what), anything else is a failure. "Publish" is never 1, so a crash of this check cannot pass
for a go-ahead.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
import traceback
from pathlib import Path
from typing import Any


REPORT_PATH = "public/data/export_report.json"
LIBRARY_PATH = "public/data/library.json"
NO_CHANGES, PUBLISH, HELD, FAILED = 0, 10, 4, 2
# Research topics are published on their own (publish_research_topics.py); the whole-Library export neither writes nor commits them.
EXCLUDE_RESEARCH = ":(exclude)public/research"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Check whether the web library export has meaningful changes.")
    parser.add_argument("--repo-dir", required=True, help="Path to the SpinLab-Web-Library git repository")
    parser.add_argument("--allow-removals", default="", help="Fingerprint of the removals a person agreed to publish")
    return parser.parse_args()


def run_git(repo_dir: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo_dir), *args],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout


def strip_exported_at(value: Any) -> Any:
    if isinstance(value, dict):
        return {key: strip_exported_at(item) for key, item in value.items() if key != "exportedAt"}
    if isinstance(value, list):
        return [strip_exported_at(item) for item in value]
    return value


def load_json_text(text: str) -> Any:
    return json.loads(text)


def has_meaningful_report_change(repo_dir: Path) -> bool:
    public_report = repo_dir / REPORT_PATH
    try:
        working_report = load_json_text(public_report.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return True
    except json.JSONDecodeError:
        return True

    try:
        head_text = run_git(repo_dir, "show", f"HEAD:{REPORT_PATH}")
    except subprocess.CalledProcessError:
        return True

    try:
        head_report = load_json_text(head_text)
    except json.JSONDecodeError:
        return True

    return strip_exported_at(working_report) != strip_exported_at(head_report)


def is_unpushed(repo_dir: Path) -> bool:
    """A snapshot committed by an earlier publish whose push failed still has to go out."""
    try:
        return int(run_git(repo_dir, "rev-list", "--count", "@{upstream}..HEAD", "--", "public", EXCLUDE_RESEARCH)) > 0
    except subprocess.CalledProcessError:
        return False  # no upstream configured


def published_library(repo_dir: Path) -> Any:
    """The committed snapshot, None when nothing was published yet; raises when it cannot be read."""
    head = subprocess.run(["git", "-C", str(repo_dir), "rev-parse", "--verify", "--quiet", "HEAD"], capture_output=True)
    if head.returncode != 0:
        return None  # a repository without any commit
    if not run_git(repo_dir, "ls-tree", "--name-only", "HEAD", "--", LIBRARY_PATH).strip():
        return None
    return load_json_text(run_git(repo_dir, "show", f"HEAD:{LIBRARY_PATH}"))


def find_removals(published: dict[str, Any], exported: dict[str, Any]) -> dict[str, dict[str, str]]:
    """Published Samples, Batches, results and Growth records missing from the new export, as {kind: {id: name}}.

    A Sample is the same Sample while its UID stays, whatever its name; a snapshot without UIDs is matched by id.
    """
    by_uid = {sample["sampleUID"]: sample for sample in exported.get("samples") or [] if sample.get("sampleUID")}
    by_id = {sample.get("id"): sample for sample in exported.get("samples") or []}
    result_names = {
        definition.get("definitionID"): definition.get("name")
        for definition in (published.get("resultCatalog") or {}).get("definitions") or []
    }
    removed: dict[str, dict[str, str]] = {"samples": {}, "batches": {}, "results": {}, "growths": {}}
    for sample in published.get("samples") or []:
        uid, sample_id = sample.get("sampleUID"), sample.get("id")
        same_id = by_id.get(sample_id)
        if uid and same_id is not None and same_id.get("sampleUID"):
            same_id = None  # both sides know UIDs, so an equal id with another UID is another Sample
        current = by_uid.get(uid) if uid and uid in by_uid else same_id
        name = str(sample.get("displayName") or sample_id or uid)
        if current is None:
            removed["samples"][str(uid or sample_id)] = name
            continue
        for definition_id in sorted(set(sample.get("results") or {}) - set(current.get("results") or {})):
            label = result_names.get(definition_id) or definition_id
            removed["results"][f"{uid or sample_id}/{definition_id}"] = f"{name}: {label}"
    batch_ids = {batch.get("id") for batch in exported.get("batches") or []}
    for batch in published.get("batches") or []:
        if batch.get("id") not in batch_ids:
            removed["batches"][str(batch.get("id"))] = str(batch.get("displayName") or batch.get("id"))
    growth_ids = {growth.get("id") for growth in (exported.get("growth") or {}).get("growths") or []}
    for growth in (published.get("growth") or {}).get("growths") or []:
        if growth.get("id") not in growth_ids:
            parts = (growth.get("batchId"), growth.get("typeLabel") or growth.get("typeId"), growth.get("occurredOn"))
            removed["growths"][str(growth.get("id"))] = " ".join(str(part) for part in parts if part)
    return removed


def removals_fingerprint(removed: dict[str, dict[str, str]]) -> str:
    """Names exactly this set of removals over all four kinds, by id.

    The agreement a person gives is this value for the list they were shown. It is compared with the value of the
    export about to go out, so a Sample emptied of its results or a Batch emptied of its Growth records, which are
    entries of their own here, is held again unless it was on that list.
    """
    ids = {kind: sorted(items) for kind, items in removed.items()}
    return hashlib.sha256(json.dumps(ids, sort_keys=True).encode("utf-8")).hexdigest()[:16]


def held_removals(repo_dir: Path, allowed: str) -> dict[str, Any] | None:
    published = published_library(repo_dir)
    if published is None:
        return None
    exported = load_json_text((repo_dir / LIBRARY_PATH).read_text(encoding="utf-8"))
    removed = find_removals(published, exported)
    if not any(removed.values()):
        return None
    fingerprint = removals_fingerprint(removed)
    if fingerprint == allowed:
        return None
    return {**{kind: sorted(items.values()) for kind, items in removed.items()}, "fingerprint": fingerprint}


def has_changes(repo_dir: Path) -> bool:
    unstaged_changes = run_git(repo_dir, "diff", "--name-only", "--", "public", EXCLUDE_RESEARCH).splitlines()
    staged_changes = run_git(repo_dir, "diff", "--cached", "--name-only", "--", "public", EXCLUDE_RESEARCH).splitlines()
    untracked_changes = run_git(
        repo_dir,
        "ls-files",
        "--others",
        "--exclude-standard",
        "--",
        "public",
        EXCLUDE_RESEARCH,
    ).splitlines()
    changed_paths = sorted(
        {path for path in unstaged_changes + staged_changes + untracked_changes if path}
    )
    if not changed_paths:
        return False
    return changed_paths != [REPORT_PATH] or has_meaningful_report_change(repo_dir)


def main() -> int:
    args = parse_args()
    repo_dir = Path(args.repo_dir).expanduser().resolve()

    if has_changes(repo_dir):
        held = held_removals(repo_dir, args.allow_removals)
        if held is not None:
            print("HELD " + json.dumps(held, ensure_ascii=False))
            return HELD
        return PUBLISH
    if is_unpushed(repo_dir):
        return PUBLISH
    print("No web snapshot changes to publish.")
    return NO_CHANGES


if __name__ == "__main__":
    try:
        status = main()
    except Exception:  # never let a broken check look like an answer
        traceback.print_exc()
        status = FAILED
    raise SystemExit(status)
