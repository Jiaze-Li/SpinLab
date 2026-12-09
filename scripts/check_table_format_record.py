#!/usr/bin/env python3
"""Recorded outputs of the standard table format are never rewritten (specs/07 §6).

Compares a base commit with the working tree (or a head commit) under
Tests/SpinLabAppTests/TestData/MeasurementTableFormat:

- a file under codec-<N>/ that exists in the base may not be changed or deleted
  (a new codec version adds a new directory instead);
- vocabulary.json may only grow: every value of the base must still be listed.

Usage: check_table_format_record.py --base <commit> [--head <commit>]
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys

RECORD_DIR = "Tests/SpinLabAppTests/TestData/MeasurementTableFormat"
VOCABULARY = f"{RECORD_DIR}/vocabulary.json"


def git(*args: str) -> bytes:
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def read(commit: str | None, path: str) -> bytes | None:
    if commit is None:
        try:
            with open(path, "rb") as handle:
                return handle.read()
        except FileNotFoundError:
            return None
    if path not in files_at(commit):
        return None
    return git("show", f"{commit}:{path}")


class UnreadableCommit(Exception):
    pass


def files_at(commit: str) -> list[str]:
    # A base that cannot be read (e.g. missing from a shallow clone) must fail, never pass as "no records".
    try:
        git("cat-file", "-e", f"{commit}^{{tree}}")
    except subprocess.CalledProcessError as error:
        raise UnreadableCommit(commit) from error
    out = git("ls-tree", "-r", "--name-only", commit, "--", RECORD_DIR)
    return [line for line in out.decode().splitlines() if line]


def problems(base: str, head: str | None) -> list[str]:
    found: list[str] = []
    for path in files_at(base):
        if path == VOCABULARY:
            continue
        before, after = read(base, path), read(head, path)
        if after is None:
            found.append(f"{path}: recorded output was deleted")
        elif after != before:
            found.append(f"{path}: recorded output was changed")
    before, after = read(base, VOCABULARY), read(head, VOCABULARY)
    if before is not None:
        if after is None:
            found.append(f"{VOCABULARY}: deleted")
        else:
            old, new = json.loads(before), json.loads(after)
            for group, values in old.items():
                for value in values:
                    if value not in new.get(group, []):
                        found.append(f"{VOCABULARY}: '{value}' ({group}) was removed or renamed")
    return found


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True)
    parser.add_argument("--head")
    args = parser.parse_args()
    try:
        found = problems(args.base, args.head)
    except UnreadableCommit as error:
        print(f"Cannot read commit {error}: fetch it before running this check.")
        return 2
    for problem in found:
        print(problem)
    if found:
        print("A recorded codec version of measurement_table_v1 is frozen: add a new codec version and "
              "record it instead of rewriting an existing record (specs/07_MEASUREMENT_TABLE_FORMAT.md §5–6).")
        return 1
    print("Table format record: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
