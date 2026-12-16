#!/usr/bin/env python3
"""Append and summarize structured GUI validation lifecycle events on one timeline.

Only records minimal lifecycle metadata and test-window bounds. Never records
desktop content, keystrokes, or other applications' content.
"""
import argparse
import datetime
import json
import os
import sys
import time


def iso_now():
    return datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="milliseconds")


def append_event(path, event, phase="", pid=None, display_id=None, bounds=None, detail=None, ok=None):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    rec = {
        "ts": iso_now(),
        "mono_ms": int(time.clock_gettime(time.CLOCK_MONOTONIC) * 1000),
        "phase": phase or "",
        "event": event,
    }
    if pid is not None:
        rec["pid"] = int(pid)
    if display_id is not None:
        rec["display_id"] = str(display_id)
    if bounds is not None:
        rec["bounds"] = bounds
    if ok is not None:
        rec["ok"] = bool(ok)
    if detail:
        rec["detail"] = detail
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def summarize(path):
    if not os.path.isfile(path):
        print(f"TIMELINE: missing ({path})")
        return 1
    events = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                events.append(json.loads(line))
            except Exception:
                continue
    if not events:
        print("TIMELINE: empty")
        return 0
    t0 = events[0].get("mono_ms", 0)
    t1 = events[-1].get("mono_ms", t0)
    vd_changes = sum(1 for e in events if e.get("event") in ("vd_created", "vd_removed"))
    preemptions = sum(1 for e in events if e.get("event") == "focus_preemption")
    failures = [e for e in events if e.get("ok") is False]
    print(
        f"TIMELINE: events={len(events)} span_ms={max(0, t1 - t0)} "
        f"vd_topology_events={vd_changes} preemptions={preemptions} failures={len(failures)}"
    )
    for e in events:
        dt = max(0, e.get("mono_ms", t0) - t0)
        parts = [f"+{dt:6d}ms", e.get("phase", "-") or "-", e.get("event", "-")]
        if "pid" in e:
            parts.append(f"pid={e['pid']}")
        if "display_id" in e:
            parts.append(f"vd={e['display_id']}")
        if "bounds" in e:
            parts.append(f"bounds={e['bounds']}")
        if "ok" in e:
            parts.append(f"ok={e['ok']}")
        if "detail" in e:
            d = e["detail"]
            if isinstance(d, str):
                parts.append(d)
            else:
                parts.append(json.dumps(d, ensure_ascii=False))
        print("  " + " ".join(parts))
    return 0


def main():
    parser = argparse.ArgumentParser(description="GUI validation timeline helper")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_log = sub.add_parser("log")
    p_log.add_argument("path")
    p_log.add_argument("--event", required=True)
    p_log.add_argument("--phase", default="")
    p_log.add_argument("--pid", type=int, default=None)
    p_log.add_argument("--display-id", default=None)
    p_log.add_argument("--bounds", default=None)
    p_log.add_argument("--ok", choices=("true", "false"), default=None)
    p_log.add_argument("--detail", default=None)

    p_sum = sub.add_parser("summary")
    p_sum.add_argument("path")

    args = parser.parse_args()
    if args.cmd == "log":
        ok_val = None if args.ok is None else (args.ok == "true")
        detail_val = args.detail
        if detail_val:
            try:
                detail_val = json.loads(detail_val)
            except Exception:
                pass
        append_event(
            args.path,
            args.event,
            phase=args.phase,
            pid=args.pid,
            display_id=args.display_id,
            bounds=args.bounds,
            detail=detail_val,
            ok=ok_val,
        )
    elif args.cmd == "summary":
        sys.exit(summarize(args.path))


if __name__ == "__main__":
    main()
