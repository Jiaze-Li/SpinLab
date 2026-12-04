#!/usr/bin/env python3
"""Keep SwiftPM's cached build usable in CI.

A fresh checkout gives every file a new modification time, so SwiftPM recompiles
sources even when `.build` was restored from cache. This puts back the recorded
time of every tracked file whose content is unchanged, then records the current
state next to the build output so the next run can do the same. A file whose
content differs keeps its checkout time and is rebuilt.
"""
import hashlib
import json
import os
import subprocess

MANIFEST = os.path.join(".build", "ci-source-mtimes.json")


def main() -> None:
    listing = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True).stdout
    try:
        with open(MANIFEST, encoding="utf-8") as handle:
            recorded = json.load(handle)
    except (OSError, ValueError):
        recorded = {}

    current = {}
    restored = 0
    for path in filter(None, os.fsdecode(listing).split("\0")):
        if os.path.islink(path) or not os.path.isfile(path):
            continue
        with open(path, "rb") as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        previous = recorded.get(path)
        if previous and previous[0] == digest:
            os.utime(path, ns=(previous[1], previous[1]))
            restored += 1
        current[path] = [digest, os.stat(path).st_mtime_ns]

    os.makedirs(os.path.dirname(MANIFEST), exist_ok=True)
    with open(MANIFEST, "w", encoding="utf-8") as handle:
        json.dump(current, handle)
    print(f"[ci-source-mtimes] restored {restored} of {len(current)} tracked files")


if __name__ == "__main__":
    main()
