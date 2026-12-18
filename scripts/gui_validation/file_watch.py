#!/usr/bin/env python3
"""Append the content of one JSON settings file to a log every time it changes (first line = state at start).

Used by run_flow.sh while a flow runs, so the flow's steps can be checked against the file itself: flows are
sandboxed and cannot read files. Usage: file_watch.py <settings.json> <out.jsonl>. Stops when killed."""
import json
import os
import sys
import time


def sample(path):
    try:
        raw = open(path, "rb").read()
    except OSError:
        return None, None
    try:
        obj = json.loads(raw)
    except ValueError:
        return raw, "unparseable"
    return raw, obj


def main():
    path, out = sys.argv[1], sys.argv[2]
    last = object()
    with open(out, "a", encoding="utf-8") as f:
        while True:
            raw, obj = sample(path)
            if obj == "unparseable":  # a half-written file is read again on the next turn
                time.sleep(0.05)
                continue
            roots = obj.get("archiveRootsByPrefix") if isinstance(obj, dict) else None
            key = json.dumps(roots, sort_keys=True)
            if key != last:
                last = key
                f.write(json.dumps({"t_ms": int(time.time() * 1000), "exists": raw is not None,
                                    "archiveRootsByPrefix": roots}, sort_keys=True) + "\n")
                f.flush()
                os.fsync(f.fileno())
            time.sleep(0.05)


if __name__ == "__main__":
    main()
