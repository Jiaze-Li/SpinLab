#!/usr/bin/env python3
"""Read-only estimate of blocked time for one task, from local Claude Code session logs.

Temporary aid for the 3-5 task measurement in CI_PERFORMANCE_FOLLOWUP.md; delete it
when that measurement ends. Prints aggregates only, never command text or paths.

    python3 -I blocked_time.py --branch <task branch> --since <ISO> --until <ISO>
    python3 -I blocked_time.py --selftest

--since is the task start and --until is acceptance-ready, both with a UTC offset.
"""
import argparse
import glob
import json
import os
import re
import tempfile
from datetime import datetime

COUNTED = ("build", "test", "ci")  # the blocked-time metric; "review" is reported apart
QUIET = 120  # a longer silence between records means the agent was not doing other work
WRAPPER = r"(?:time[ \t]+|timeout[ \t]+\S+[ \t]+|perl[ \t]+-e[ \t]+'[^'\n]*'[ \t]+)"
START = r"(?:^|[;&|(]|\bthen\b|\bdo\b|\buntil\b)[ \t]*" + WRAPPER + "*"
DELIVERY = r"(?:node[ \t]+)?[\"']?(?:\S*delivery\.js|\$\{?D\}?)[\"']?[ \t]+"
PATTERNS = (
    ("test", START + r"swift[ \t]+test\b"),
    ("test", START + DELIVERY + r"check\b"),
    ("build", START + r"swift[ \t]+build\b"),
    ("build", START + r"(?:\./)?(?:scripts/)?build_desktop_app\.sh"),
    ("ci", START + r"gh[ \t]+run[ \t]+watch\b"),
    ("ci", START + r"gh[ \t]+pr[ \t]+checks\b[^\n;|&]*--watch"),
    ("review", START + DELIVERY + r"wait\b(?![^\n;|&]*--timeout-sec[ \t]+0\b)"),
)


def classify(command):
    """Categories found in a shell command. Heredoc bodies are ignored."""
    command = re.sub(r"<<-?[ \t]*(['\"]?)(\w+)\1.*?\n[ \t]*\2[ \t]*(?=\n|$)", "", command, flags=re.S)
    return {kind for kind, pattern in PATTERNS if re.search(pattern, command, flags=re.M)}


def when(text):
    value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    if value.tzinfo is None:
        raise SystemExit("times need a UTC offset, e.g. 2026-12-05T09:00:00+08:00")
    return value.timestamp()


def union(intervals):
    total, end = 0.0, float("-inf")
    for a, b in sorted(intervals):
        if b > end:
            total += b - max(a, end)
            end = b
    return total


def subtract(intervals, holes):
    """Parts of intervals not covered by any hole."""
    left = []
    for a, b in intervals:
        for c, d in sorted(holes):
            if d <= a or c >= b:
                continue
            if c > a:
                left.append((a, c))
            a = max(a, d)
        if a < b:
            left.append((a, b))
    return left


def collect(root, branch, since, until):
    calls, results, finished, stamps, tools = {}, {}, {}, [], {}
    for path in glob.glob(os.path.join(root, "**", "*.jsonl"), recursive=True):
        with open(path, errors="ignore") as handle:
            for line in handle:
                try:
                    record = json.loads(line)
                    stamp = when(record["timestamp"])
                except (ValueError, KeyError, TypeError):
                    continue
                mine = record.get("gitBranch") == branch and since <= stamp <= until
                if mine:
                    stamps.append(stamp)
                if "<task-notification>" in line:
                    for use_id in re.findall(r"<tool-use-id>([\w-]+)</tool-use-id>", line):
                        finished[use_id] = min(stamp, finished.get(use_id, stamp))
                message = record.get("message")
                content = message.get("content") if isinstance(message, dict) else None
                if not isinstance(content, list):
                    continue
                for block in content:
                    if not isinstance(block, dict):
                        continue
                    if block.get("type") == "tool_use" and mine:
                        tools[block.get("id")] = stamp
                    if block.get("type") == "tool_use" and block.get("name") == "Bash":
                        inputs = block.get("input") or {}
                        kinds = classify(inputs.get("command", ""))
                        if kinds and mine:
                            calls[block["id"]] = (kinds, stamp, bool(inputs.get("run_in_background")))
                    elif block.get("type") == "tool_result":
                        text = json.dumps(block.get("content"))
                        moved = "running in background" in text[:300] or "moved to the background" in text[:300]
                        results[block.get("tool_use_id")] = (stamp, moved)
    # Other work: short gaps between records, and other tool calls while they ran.
    stamps.sort()
    active = [(a, b) for a, b in zip(stamps, stamps[1:]) if b - a <= QUIET]
    active += [(start, results[i][0]) for i, start in tools.items() if i in results and i not in calls]
    return calls, results, finished, active


def report(root, branch, since, until):
    calls, results, finished, active = collect(root, branch, since, until)
    foreground = {k: [] for k in COUNTED + ("review",)}
    background = {k: [] for k in COUNTED + ("review",)}
    unfinished = mixed = 0
    for use_id, (kinds, start, in_background) in calls.items():
        # One command gets one category; a chain such as check && wait cannot be split.
        mixed += len(kinds) > 1
        kind = next(k for k in ("test", "build", "ci", "review") if k in kinds)
        result = results.get(use_id)
        detached = in_background or bool(result and result[1])
        end = finished.get(use_id) if detached else (result[0] if result else None)
        if end is None:
            unfinished += 1
            continue
        (background if detached else foreground)[kind].append((start, min(end, until)))
    wall = until - since
    low = [i for k in COUNTED for i in foreground[k]]
    detached_runs = [i for k in COUNTED for i in background[k]]
    high = low + detached_runs
    middle = low + subtract(detached_runs, active)
    lines = [f"task wall time: {wall / 60:.1f} min; matched commands: {len(calls)}"]
    for kind in COUNTED + ("review",):
        note = "  (not part of the blocked-time metric)" if kind == "review" else ""
        lines.append(f"{kind:7} foreground {union(foreground[kind]) / 60:6.1f} min   "
                     f"background {union(background[kind]) / 60:6.1f} min{note}")
    lines.append(f"build+test+CI blocked, union: {union(low) / 60:.1f} min foreground only "
                 f"({union(low) / wall:.0%}); {union(middle) / 60:.1f} min estimated "
                 f"({union(middle) / wall:.0%}); {union(high) / 60:.1f} min if every background "
                 f"run also blocked ({union(high) / wall:.0%})")
    lines.append(f"without an end time: {unfinished}; commands mixing categories: {mixed}")
    return "\n".join(lines), union(low), union(middle), union(high), union(foreground["review"])


def selftest():
    assert classify("cd x && swift test --filter A") == {"test"}
    assert classify('grep "swift test" docs') == set()
    assert classify("cd x; perl -e 'alarm 580; exec @ARGV' gh pr checks 1 --watch") == {"ci"}
    assert classify("cat > a.md <<'EOF'\nswift build\nEOF\nls") == set()
    assert classify("node $D wait --pr U --timeout-sec 0") == set()
    assert classify("node /a/delivery.js wait --pr U") == {"review"}
    assert union([(0, 10), (5, 15), (20, 21)]) == 16
    assert subtract([(0, 10)], [(2, 3), (5, 20)]) == [(0, 2), (3, 5)]

    def use(i, minute, command, **extra):
        return {"timestamp": f"2026-01-01T00:{minute:02}:00Z", "gitBranch": "b", "message": {"content": [
            {"type": "tool_use", "name": "Bash", "id": i, "input": {"command": command, **extra}}]}}

    def done(i, minute, text="ok"):
        return {"timestamp": f"2026-01-01T00:{minute:02}:00Z", "message": {"content": [
            {"type": "tool_result", "tool_use_id": i, "content": text}]}}

    records = [
        use("a", 0, "swift build"), done("a", 2),
        use("b", 1, "swift test", run_in_background=True), done("b", 1, "Command running in background"),
        {"timestamp": "2026-01-01T00:09:00Z", "content": "<task-notification><tool-use-id>b</tool-use-id>"},
        use("e", 3, "ls"), done("e", 6),  # other work while "b" runs in the background
        use("c", 10, "node /a/delivery.js wait --pr U"), done("c", 15),
    ]
    with tempfile.TemporaryDirectory() as root:
        with open(os.path.join(root, "s.jsonl"), "w") as handle:
            handle.write("\n".join(json.dumps(r) for r in records))
        _, low, middle, high, review = report(root, "b", when("2026-01-01T00:00:00Z"), when("2026-01-01T00:20:00Z"))
    assert (low, middle, high, review) == (120, 300, 540, 300), (low, middle, high, review)
    print("selftest passed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--branch")
    parser.add_argument("--since")
    parser.add_argument("--until")
    parser.add_argument("--root", default=os.path.expanduser("~/.claude/projects"))
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        return selftest()
    if not (args.branch and args.since and args.until):
        parser.error("--branch, --since and --until are required")
    print(report(args.root, args.branch, when(args.since), when(args.until))[0])


if __name__ == "__main__":
    main()
