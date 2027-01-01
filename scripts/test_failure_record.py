#!/usr/bin/env python3
"""What was going on when a Swift test failed, saved at that moment, so that a failure that does not come back on a
rerun can still be explained.

scripts/swift_test_watchdog.py runs the tests, gives every line of output its time, and calls save() after a run
that failed. A record is one text file per failed test in ~/.cache/spinlab/test-failures (SPINLAB_TEST_FAILURES
names another folder; the newest KEEP stay). The run also prints it, each line after "[test-record] ".

A record joins three sources: the output of the run (the whole message, and which tests ended just before), the
load of the Mac, and the notes that the test process wrote about itself: Tests/TestFilesBoundary/TestNotes.c (how
long work waited for a thread) and Tests/SpinLabAppTests/Support/LayoutNotes.swift (layouts). It names what was
unusual and what was looked at and was normal. That is evidence, not a verdict: a record without anything unusual
points to the change under test or to a cause that nobody measures yet.

Privacy: the log of a run on Jack's Mac at GitHub is public. There the message of a test that reads his real files
(those in a file referencing `SPINLAB_REAL_AFM_FILES`) is left out, and it stays in the file on his Mac. The home folder is always masked.
"""
from __future__ import annotations

import datetime as dt
import functools
import os
import re
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
KEEP = 200
PRINTED = 5
MARK = "[test-record] "
MESSAGE_LINES = 12
# Seconds that a block waited for a thread before it counts as unusual. In full runs that passed on Jack's Mac, no block
# waited half a second for the shared queue, but up to 16 s for the main thread, which hundreds of tests share.
UNUSUAL = {"queue": 1.0, "tasks": 1.0, "main": 30.0}
PLACES = {
    "queue": "the shared background queue (DispatchQueue.global)",
    "tasks": "the threads of Swift tasks (Task, async)",
    "main": "the main thread",
}

NAME = r'Test (?:"(?P<title>.+?)"|(?P<function>[\w`]+\(.*?\)))'
STARTED = re.compile(rf"(?:^|\s){NAME} started\.")
ENDED = re.compile(rf"(?:^|\s){NAME} (?:with \d+ test cases? )?(?:passed|failed) after ([\d.]+) seconds")
ISSUE = re.compile(rf"(?:^|\s){NAME} recorded an issue(?: with .*?)? at (?P<file>[^\s:]+):(?P<line>\d+):\d+: (?P<message>.*)")
X_STARTED = re.compile(r"Test Case '-\[\w+\.(?P<title>\w+ \w+)\]' started")
X_ENDED = re.compile(r"Test Case '-\[\w+\.(?P<title>\w+ \w+)\]' (?:passed|failed) \(([\d.]+) seconds\)")
X_ISSUE = re.compile(r"^(?P<file>[~/].*?):(?P<line>\d+): error: -\[\w+\.(?P<title>\w+ \w+)\] : (?P<message>.*)")
# The first line after a message that is not part of it.
NEXT = re.compile(r"^\s*(?:[◇✔✘➜⚠]|\[|Test Case |Test Suite |/.*: error: )")


@dataclass
class Failure:
    test: str
    file: str
    line: str
    at: float
    began: float | None = None
    took: float | None = None
    messages: list[list[str]] = field(default_factory=list)


def on_public_log() -> bool:
    return os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("SPINLAB_ON_GITHUB_MAC") != "1"


def folder() -> Path:
    return Path(os.environ.get("SPINLAB_TEST_FAILURES") or Path.home() / ".cache" / "spinlab" / "test-failures")


@functools.lru_cache(maxsize=None)
def real_file_tests() -> tuple[set[str], set[str]]:
    """The test files that read Jack's own measurement files, and the names of their tests."""
    files, tests = set(), set()
    for path in (REPO / "Tests").rglob("*.swift"):
        text = path.read_text(encoding="utf-8", errors="replace")
        if "SPINLAB_REAL_AFM_FILES" in text:
            files.add(path.name)
            tests.update(re.findall(r'@Test\(\s*"(.+?)"', text))
            tests.update(f"{function}(" for function in re.findall(r"\bfunc (\w+)", text))
    return files, tests


def reads_real_files(test: str, file: str) -> bool:
    """Whether a failure can hold something from Jack's own files. A check in a shared helper is reported at the helper's
    line, so the name of the test counts as well as the file."""
    files, tests = real_file_tests()
    return Path(file).name in files or test in tests or test.split("(")[0] + "(" in tests


def mask_home(text: str) -> str:
    return re.sub(r"/Users/[^/\s]+", "~", text.replace(str(Path.home()), "~"))


def public(line: str) -> str:
    """A line of test output as the log of this run may show it."""
    line = mask_home(line)
    if on_public_log():
        for pattern in (ISSUE, X_ISSUE):
            if (m := pattern.search(line)) and reads_real_files(name(m), m["file"]):
                return line[:m.start("message")] + "(message kept on this Mac)"
    return line


def failures(lines: list[tuple[float, str]]) -> list[Failure]:
    """The failed tests of a run, in the order of their first issue."""
    began: dict[str, float] = {}
    found: dict[tuple[str, str], Failure] = {}
    message: list[str] | None = None
    for at, line in lines:
        if m := STARTED.search(line) or X_STARTED.search(line):
            began[name(m)] = at
        elif m := ISSUE.search(line) or X_ISSUE.search(line):
            file = Path(m["file"]).name
            failure = found.setdefault((name(m), file), Failure(name(m), file, m["line"], at, began.get(name(m))))
            message = [m["message"]]
            failure.messages.append(message)
            continue
        elif m := ENDED.search(line) or X_ENDED.search(line):
            for failure in found.values():
                if failure.test == name(m) and failure.took is None:
                    failure.took = float(m.groups()[-1])
        elif message is not None and not NEXT.match(line):
            if len(message) < MESSAGE_LINES:
                message.append(line.strip())
            continue
        message = None
    return list(found.values())


def name(match: re.Match) -> str:
    groups = match.groupdict()
    return groups["title"] or groups["function"]


def read_notes(text: str) -> list[tuple[str, float, str, str, str]]:
    """(process, time, kind, test file, text) per note. A line cut off by a crash is left out."""
    rows = [line.split("\t", 4) for line in text.splitlines()]
    return [(r[0], float(r[1]), r[2], r[3], r[4]) for r in rows if len(r) == 5 and re.fullmatch(r"\d+\.\d+", r[1])]


def waits(notes, kind: str, end: float) -> list[tuple[float, float]]:
    """From when to when a block waited for a thread at one place. One that never started waited until the end."""
    found, waiting = [], {}
    for process, at, k, _, text in notes:
        if k == kind:
            word, seconds = text.split()
            if word == "waited":
                found.append((at - float(seconds), at))
                waiting.pop(process, None)
            else:
                waiting[process] = (at - float(seconds), end)
    return found + list(waiting.values())


def split_misread(misread: list[str], messages: list[list[str]]) -> tuple[list[str], list[str]]:
    """The misread text fields in a section that the message names (`controls.plot.`), and the others. A message without
    such a name could mean any of them."""
    sections = set(re.findall(r"\bcontrols\.\w+\.", " ".join(text for m in messages for text in m)))
    related = [text for text in misread if not sections or not re.search(r"\bcontrols\.\w+\.", text) or any(s in text for s in sections)]
    return related, [text for text in misread if text not in related]


def describe(f: Failure, lines, notes, loads, head: str, show_message: bool) -> list[str]:
    """The text of one record."""
    end = lines[-1][0]
    began = f.began if f.began is not None else f.at - (f.took or 0)
    clock = lambda t: dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%H:%M:%S")
    unusual, normal = [], []

    ours = [n for n in notes if n[3] == f.file]
    kinds = lambda kind: list(dict.fromkeys(n[4] for n in ours if n[2] == kind))
    listed = lambda texts: "; ".join(texts[:3]) + (f"; and {len(texts) - 3} more" if len(texts) > 3 else "")
    misread = [text for text in kinds("misread") if text.split(", ")[0] not in kinds("left-out")]
    related, elsewhere = split_misread(misread, f.messages)
    if related:
        unusual.append(f"macOS gave a text field another height than it asks for: {listed(related)}. Layouts then differ by "
                       "1 or 2 pt although the code is the same (#887)")
    if elsewhere:
        normal.append(f"not in what the message names: macOS gave {len(elsewhere)} other text fields a wrong height (#887)")
    if late := kinds("late"):
        unusual.append(f"A layout still changed after the test had measured it: {listed(late)}. The test measures too early")
    if moved := kinds("moved") + kinds("redrawn"):
        unusual.append(f"Given a moment more after the failure, the layout changed: {listed(moved)}. The test measured too early")
    if looked := kinds("looked"):
        if not moved:
            normal.append("layout after the failure: " + (f"given a moment more, none of the {looked[0]} measured views changed"
                                                          if looked[0] != "0" else "no measured view was left to look at again"))
        if not late:
            normal.append("layout while measuring: no surface changed after it had been measured")
        if not misread:
            normal.append("text fields: all as high as they ask for")
    if changed := [n for n in notes if n[2] == "screen-changed"]:
        unusual.append("The screen changed during the run: " + "; ".join(f"{clock(n[1])} {n[4]}" for n in changed[:4]))

    measured = " ".join(n[4] for n in notes if n[2] == "began").split()
    for kind, place in PLACES.items():
        during = [(a, b) for a, b in waits(notes, kind, end) if b > began and a < f.at]
        longest = max(during, key=lambda w: min(w[1], f.at) - w[0], default=None)
        length = min(longest[1], f.at) - longest[0] if longest else 0
        if length >= UNUSUAL[kind]:
            state = ("still had not started when the test failed" if longest[1] > f.at
                     else f"started {f.at - longest[1]:.1f} s before the failure")
            unusual.append(f"Work waited for a thread: a block handed to {place} waited {length:.1f} s and {state}. A test that "
                           "waits a fixed time for work there gives up before the work begins")
        elif kind in measured:
            usual = ", as is usual in a full run" if length >= 1 else ""
            normal.append(f"{place}: work started within {max(length, 0.5):.1f} s{usual}")
    for kind, text in (("paused", "The test process stood still"), ("slept", "The Mac slept")):
        if hits := [n for n in notes if n[2] == kind and began <= n[1] <= f.at + 1]:
            unusual.append(f"{text} for {max(float(n[4].split()[1]) for n in hits):.1f} s during the test")
        elif measured:
            normal.append(f"{text[0].lower()}{text[1:]}: no")
    if not measured:
        normal.append("nothing about threads: the test process wrote no notes")

    took = f"{f.took:.1f} s" if f.took is not None else "unknown time"
    issues = f"{len(f.messages)} issue{'s' if len(f.messages) != 1 else ''}"
    out = [f'"{f.test}" failed at {f.file}:{f.line}, {clock(f.at)} UTC, {issues}, test took {took}, commit {head[:8]}', "Message:"]
    if show_message:
        out += [f"  {text}" for text in f.messages[0]]
        out += [f"  also: {'' if m[0] == f.messages[0][0] and m[1:] else m[0] + ' '}{m[1] if m[1:] else ''}" for m in f.messages[1:4]]
        if len(f.messages) > 4:
            out.append(f"  and {len(f.messages) - 4} more")
    else:
        out.append("  kept on Jack's Mac, because this test reads his real files")
    out.append("Unusual during this test:" if unusual else "Unusual during this test: nothing. Suspect the change under test, or a cause that is not measured")
    out += [f"  {i}. {text}." for i, text in enumerate(unusual, 1)]
    out.append("Looked at and normal:")
    out += [f"  - {text}" for text in normal]
    load = [value for at, value in loads if began <= at <= f.at + 2] or [loads[-1][1] if loads else 0]
    screen = list(dict.fromkeys(n[4] for n in notes if n[2] in ("screen", "scroll-bars")))
    out.append(f"Mac: load {max(load):.0f} on {os.cpu_count()} cores" + "".join(f"; {text}" for text in screen))
    near = [name(m) for at, line in lines if f.at - 2 <= at <= f.at and (m := ENDED.search(line) or X_ENDED.search(line)) and name(m) != f.test]
    if near:
        out.append("Ended in the 2 s before, in the same process: " + "; ".join(near[-6:]))
    return [mask_home(line) for line in out]


def save(lines: list[tuple[float, str]], notes_file: Path, loads: list[tuple[float, float]], head: str) -> list[str]:
    """Writes the records of a failed run and returns what the run prints about them."""
    failed = failures(lines)
    if not failed:
        return []
    try:
        notes = read_notes(notes_file.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        notes = []
    records = folder()
    records.mkdir(parents=True, exist_ok=True, mode=0o700)
    out: list[str] = []
    for index, f in enumerate(failed):
        stamp = dt.datetime.fromtimestamp(f.at, dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        path = records / f"{stamp}-{Path(f.file).stem}-{f.line}-{os.getpid()}-{index}.txt"
        path.write_text("\n".join(describe(f, lines, notes, loads, head, True)) + "\n", encoding="utf-8")
        if index < PRINTED:
            hidden = on_public_log() and reads_real_files(f.test, f.file)
            out += describe(f, lines, notes, loads, head, not hidden) + [""]
    if len(failed) > PRINTED:
        out.append(f"{len(failed) - PRINTED} more failed tests have a record")
    out.append(f"Saved in {mask_home(str(records))}")
    for old in sorted(records.glob("*.txt"))[:-KEEP]:
        old.unlink(missing_ok=True)
    return out
