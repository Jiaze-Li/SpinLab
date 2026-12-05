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
from datetime import datetime, timezone

COUNTED = ("build", "full test", "filtered test", "delivery check", "ci")  # the metric
APART = ("review", "mixed with review")  # reported on their own, never in the metric
QUIET = 120  # a longer silence between records means the agent was not doing other work
WAIT_TOOLS = ("Monitor", "TaskOutput", "ScheduleWakeup")
ASSIGN = r"[A-Za-z_]\w*=(?:\"[^\"\n]*\"|'[^'\n]*'|[^\s;&|]*)[ \t]+"
WRAPPER = (r"(?:" + ASSIGN + r"|env[ \t]+|time[ \t]+|timeout[ \t]+\S+[ \t]+"
           r"|perl[ \t]+-e[ \t]+'[^'\n]*'[ \t]+)")
START = r"(?:^|[;&|(]|\bthen\b|\bdo\b|\buntil\b|\bwhile\b)[ \t]*" + WRAPPER + "*"
DELIVERY = r"(?:node[ \t]+)?[\"']?(?:\S*delivery\.js|\$\{?D\}?)[\"']?[ \t]+"
PATTERNS = (
    ("delivery check", START + DELIVERY + r"check\b"),
    ("build", START + r"swift[ \t]+build\b"),
    ("build", START + r"(?:\./)?(?:scripts/)?build_desktop_app\.sh"),
    ("ci", START + r"gh[ \t]+run[ \t]+watch\b"),
    ("ci", START + r"gh[ \t]+pr[ \t]+checks\b[^\n;|&]*--watch"),
    ("review", START + DELIVERY + r"wait\b(?![^\n;|&]*--timeout-sec[ \t]+0\b)"),
)


def code(command):
    """The command without heredoc bodies."""
    return re.sub(r"<<-?[ \t]*(['\"]?)(\w+)\1.*?\n[ \t]*\2[ \t]*(?=\n|$)", "", command, flags=re.S)


def waits(command):
    """True for a command that only passes time, whatever it waits for."""
    return bool(re.search(START + r"sleep[ \t]+\d", code(command), flags=re.M))


def classify(command):
    """Categories found in a shell command."""
    command = code(command)
    kinds = {kind for kind, pattern in PATTERNS if re.search(pattern, command, flags=re.M)}
    for match in re.finditer(START + r"swift[ \t]+test\b([^\n;|&]*)", command, flags=re.M):
        kinds.add("filtered test" if "--filter" in match.group(1) else "full test")
    looping = re.search(r"\b(?:for|while|until)\b", command) and waits(command)
    if looping and re.search(r"\bgh[ \t]+(?:run[ \t]+(?:view|list)|pr[ \t]+checks)\b", command):
        kinds.add("ci")
    return kinds


def category(kinds):
    """One category per command; a chain cannot be split by time."""
    if "review" in kinds:
        return "review" if len(kinds) == 1 else "mixed with review"
    return next(k for k in ("full test", "delivery check", "filtered test", "build", "ci") if k in kinds)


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
    calls, results, finished, stamps, tools, idle = {}, {}, {}, [], {}, set()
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
                        inputs = block.get("input") or {}
                        use_id, command = block.get("id"), ""
                        tools[use_id] = stamp
                        if block.get("name") == "Bash":
                            command = inputs.get("command", "")
                        if block.get("name") in WAIT_TOOLS or waits(command):
                            idle.add(use_id)
                        kinds = classify(command)
                        if kinds:
                            calls[use_id] = (kinds, stamp, bool(inputs.get("run_in_background")))
                    elif block.get("type") == "tool_result":
                        text = json.dumps(block.get("content"))
                        moved = "running in background" in text[:300] or "moved to the background" in text[:300]
                        results[block.get("tool_use_id")] = (stamp, moved)
    # Other work: short gaps between records and other tool calls while they ran,
    # minus any time spent in a call that only waits.
    stamps.sort()
    active = [(a, b) for a, b in zip(stamps, stamps[1:]) if b - a <= QUIET]
    active += [(start, results[i][0]) for i, start in tools.items()
               if i in results and i not in calls and i not in idle]
    active = subtract(active, [(tools[i], results[i][0]) for i in idle if i in results])
    return calls, results, finished, active, stamps


def report(root, branch, since, until):
    calls, results, finished, active, stamps = collect(root, branch, since, until)
    if not stamps or not calls:
        raise SystemExit(f"nothing to measure: {len(stamps)} records and {len(calls)} matched commands "
                         "for this branch and window. Check both, or fill the row by hand.")
    kinds_all = COUNTED + APART
    foreground = {k: [] for k in kinds_all}
    background = {k: [] for k in kinds_all}
    unfinished = 0
    for use_id, (kinds, start, in_background) in calls.items():
        kind = category(kinds)
        result = results.get(use_id)
        detached = in_background or bool(result and result[1])
        end = finished.get(use_id) if detached else (result[0] if result else None)
        if end is None:
            unfinished += 1
            continue
        (background if detached else foreground)[kind].append((start, min(end, until)))
    wall = until - since

    def figures(kinds):
        fg = [i for k in kinds for i in foreground[k]]
        bg = [i for k in kinds for i in background[k]]
        return union(fg), union(fg + subtract(bg, active)), union(fg + bg)

    def show(seconds):
        return f"{seconds / 60:.1f}"

    each = {k: figures((k,)) for k in kinds_all}
    total = figures(COUNTED)
    span = [datetime.fromtimestamp(t, timezone.utc).strftime("%m-%d %H:%MZ") for t in (stamps[0], stamps[-1])]
    lines = [f"task wall time {show(wall)} min; {len(stamps)} records from {span[0]} to {span[1]}; "
             f"{len(calls)} matched commands, {unfinished} without an end time"
             + ("  ** INCOMPLETE ROW **" if unfinished else ""),
             f"{'minutes':18}{'foreground':>11}{'estimated':>11}{'all bg':>9}"]
    for kind in COUNTED:
        lines.append(f"{kind:18}" + "".join(f"{show(v):>{w}}" for v, w in zip(each[kind], (11, 11, 9))))
    lines.append(f"{'METRIC (union)':18}" + "".join(f"{show(v):>{w}}" for v, w in zip(total, (11, 11, 9))))
    lines.append("share of wall     " + "".join(f"{v / wall:>{w}.0%}" for v, w in zip(total, (11, 11, 9))))
    for kind in APART:
        lines.append(f"{kind:18}" + "".join(f"{show(v):>{w}}" for v, w in zip(each[kind], (11, 11, 9)))
                     + "  outside the metric")
    row = [branch, show(wall)] + [show(each[k][1]) for k in COUNTED]
    row += [" / ".join(f"{v / wall:.0%}" for v in total), show(each["review"][1]),
            show(each["mixed with review"][1]), "incomplete" if unfinished else ""]
    lines.append("| " + " | ".join(row) + " |")
    return "\n".join(lines), {k: v[1] for k, v in each.items()}, total


def selftest():
    assert classify("cd x && swift test --filter A") == {"filtered test"}
    assert classify("SEED_FX=\"/a b\" swift test") == {"full test"}
    assert classify("X=1 swift build") == {"build"}
    assert classify("cd x; perl -e 'alarm 580; exec @ARGV' gh pr checks 1 --watch") == {"ci"}
    assert classify("for i in 1 2; do s=$(gh run view 1); sleep 30; done") == {"ci"}
    assert classify("until gh pr checks 1; do sleep 30; done") == {"ci"}
    assert classify("gh run view 1") == set()
    assert classify('grep "swift test" docs') == set()
    assert classify("cat > a.md <<'EOF'\nswift build\nEOF\nls") == set()
    assert classify("node $D wait --pr U --timeout-sec 0") == set()
    assert category(classify("node /a/delivery.js wait --pr U")) == "review"
    assert category(classify("node $D check && git push && node $D wait --pr U")) == "mixed with review"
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
        use("e", 3, "ls"), done("e", 6),  # other work while "b" runs in the background
        use("s", 6, "sleep 120"), done("s", 8),  # waiting is not other work
        {"timestamp": "2026-01-01T00:09:00Z", "content": "<task-notification><tool-use-id>b</tool-use-id>"},
        use("c", 10, "node /a/delivery.js wait --pr U"), done("c", 15),
        use("m", 15, "node $D check && node $D wait --pr U"), done("m", 19),
    ]
    with tempfile.TemporaryDirectory() as root:
        with open(os.path.join(root, "s.jsonl"), "w") as handle:
            handle.write("\n".join(json.dumps(r) for r in records))
        window = when("2026-01-01T00:00:00Z"), when("2026-01-01T00:20:00Z")
        _, each, total = report(root, "b", *window)
        assert total == (120, 300, 540), total
        assert (each["review"], each["mixed with review"]) == (300, 240), each
        try:
            report(root, "typo", *window)
        except SystemExit:
            pass
        else:
            raise AssertionError("an empty selection must fail")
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
