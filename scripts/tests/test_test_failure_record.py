"""scripts/test_failure_record.py: the record of a failed test names what was unusual at that moment, and only that."""
from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import test_failure_record as record  # noqa: E402

LAYOUT = "Cartesian XY workflows share one Plot layout"
QUEUE = "Through the open app's write queue the same refusal holds"


def layout_run() -> list[tuple[float, str]]:
    return [
        (1000.0, f'◇ Test "{LAYOUT}" started.'),
        (1017.5, '✔ Test "Wide pages fit" passed after 2.100 seconds.'),
        (1018.0, f'✘ Test "{LAYOUT}" recorded an issue at ControlsSurfaceWorkflowTests.swift:107:17: Expectation failed: problem == nil'),
        (1018.0, "↳ .iv Plot differs @300: controls.plot.ranges frame (0.0, 124.0, 290.0, 54.0) vs (0.0, 124.0, 290.0, 52.0)"),
        (1018.0, "↳ problem == nil → false"),
        (1018.1, f'✘ Test "{LAYOUT}" recorded an issue at ControlsSurfaceWorkflowTests.swift:107:17: Expectation failed: problem == nil'),
        (1018.1, "↳ .iv Plot differs @364: controls.plot.ranges"),
        (1018.4, f'✘ Test "{LAYOUT}" failed after 18.400 seconds with 2 issues.'),
        (1020.0, "✘ Test run with 2 tests in 1 suite failed after 20 seconds with 2 issues."),
    ]


def queue_run() -> list[tuple[float, str]]:
    return [
        (2000.0, f'◇ Test "{QUEUE}" started.'),
        (2026.0, f'✘ Test "{QUEUE}" recorded an issue at ResearchFigureOriginTests.swift:117:9: Expectation failed: handled'),
        (2026.0, "↳ handled → false"),
        (2026.8, f'✘ Test "{QUEUE}" failed after 26.800 seconds with 1 issue.'),
        (2040.0, "end"),
    ]


def note(at: float, kind: str, text: str, file: str = "-") -> str:
    return f"77\t{at:.3f}\t{kind}\t{file}\t{text}\n"


def write(tmp_path, monkeypatch, lines, *notes: str) -> str:
    monkeypatch.setenv("SPINLAB_TEST_FAILURES", str(tmp_path / "records"))
    notes_file = tmp_path / "notes.tsv"
    notes_file.write_text("".join([note(lines[0][0], "began", "queue main tasks"), *notes]), encoding="utf-8")
    return "\n".join(record.save(lines, notes_file, [(at, 74.0) for at, _ in lines], "c935d649aaaa"))


def unusual(text: str) -> list[str]:
    return [line.strip() for line in text.splitlines() if line.startswith("  ") and line.strip()[:2] in {f"{i}." for i in range(9)}]


def test_a_misread_text_field_is_named_with_the_whole_message(tmp_path, monkeypatch):
    file = "ControlsSurfaceWorkflowTests.swift"
    text = write(tmp_path, monkeypatch, layout_run(),
                 note(1002, "screen", "screens: 2.0x"), note(1002, "scroll-bars", "scroll bars over the content"),
                 note(1003, "scroll-bars", "scroll bars always shown"),
                 note(1003, "misread", "iv, 300 pt wide: a text field in controls.plot.ranges is 24.0 pt high but asks for 23.0 pt", file),
                 note(1003, "misread", "other, 300 pt wide: a text field is 24.0 pt high but asks for 23.0 pt", "OtherTests.swift"),
                 note(1003, "misread", "afm, 300 pt wide: a text field in controls.specific.bar is 23.0 pt high but asks for 24.0 pt", file),
                 note(1003, "misread", "rt, 300 pt wide: a text field in controls.plot.ranges is 24.0 pt high but asks for 23.0 pt", file),
                 note(1003, "left-out", "rt", file),
                 note(1018, "looked", "0", file))
    assert f'"{LAYOUT}" failed at {file}:107' in text and "2 issues, test took 18.4 s, commit c935d649" in text
    assert "(0.0, 124.0, 290.0, 54.0) vs (0.0, 124.0, 290.0, 52.0)" in text and "also: ↳ .iv Plot differs @364" in text
    [only] = unusual(text)
    assert "another height than it asks for: iv, 300 pt wide" in only
    assert not any(name in only for name in ("other, 300", "afm, 300", "rt, 300")) and "1 other text fields a wrong height" in text
    assert "no surface changed after it had been measured" in text and "text fields: all" not in text
    assert "load 74" in text and "screens: 2.0x; scroll bars over the content; scroll bars always shown" in text and "Wide pages fit" in text


def test_work_that_never_got_a_thread_is_named(tmp_path, monkeypatch):
    waited = note(2003.0, "queue", "waiting 0.50")
    text = write(tmp_path, monkeypatch, queue_run(), waited)
    [only] = unusual(text)
    assert "DispatchQueue.global) waited 23.5 s and still had not started when the test failed" in only
    text = write(tmp_path, monkeypatch, queue_run(), waited, note(2020.0, "queue", "waited 17.50"))
    assert "waited 17.5 s and started 6.0 s before the failure" in text


def test_a_plain_mistake_is_not_blamed_on_the_mac(tmp_path, monkeypatch):
    # Waits before and after the test, short ones, a busy main thread and other tests' layouts say nothing about it.
    text = write(tmp_path, monkeypatch, queue_run(), note(1990.0, "queue", "waited 9.00"), note(2039.0, "queue", "waited 9.00"),
                 note(2010.0, "tasks", "waited 0.70"), note(2015.0, "main", "waited 8.00"),
                 note(2010.0, "late", "sheet: 1 of 3 parts moved", "SheetTests.swift"))
    assert unusual(text) == [] and "Unusual during this test: nothing" in text
    assert "the main thread: work started within 8.0 s, as is usual in a full run" in text


def test_without_notes_it_says_that_threads_were_not_measured(tmp_path, monkeypatch):
    monkeypatch.setenv("SPINLAB_TEST_FAILURES", str(tmp_path / "records"))
    text = "\n".join(record.save(queue_run(), tmp_path / "missing.tsv", [], "abc"))
    assert "handled → false" in text and "the test process wrote no notes" in text and "work started within" not in text


def test_xctest_failures_have_a_record_too(tmp_path, monkeypatch):
    lines = [(5.0, "Test Case '-[SpinLabAppTests.LeaseTests testWaits]' started."),
             (6.0, "/x/Tests/SpinLabAppTests/LeaseTests.swift:31: error: -[SpinLabAppTests.LeaseTests testWaits] : XCTAssertEqual failed"),
             (6.5, "Test Case '-[SpinLabAppTests.LeaseTests testWaits]' failed (1.500 seconds).")]
    text = write(tmp_path, monkeypatch, lines)
    assert '"LeaseTests testWaits" failed at LeaseTests.swift:31' in text and "test took 1.5 s" in text


def test_the_public_log_never_shows_what_a_test_read_from_his_files(tmp_path, monkeypatch):
    issue = '✘ Test "Real scan" recorded an issue at AFMRealDataAcceptanceTests.swift:50:9: Expectation failed: (height → 1.234) == 2'
    lines = [(10.0, '◇ Test "Real scan" started.'), (11.0, issue), (11.0, "↳ sample LNO-secret"), (12.0, "end")]
    monkeypatch.setenv("GITHUB_ACTIONS", "true")
    monkeypatch.delenv("SPINLAB_ON_GITHUB_MAC", raising=False)
    text = write(tmp_path, monkeypatch, lines)
    assert "1.234" not in text and "secret" not in text and "kept on Jack's Mac" in text
    [saved] = (tmp_path / "records").glob("*.txt")
    assert "1.234" in saved.read_text(encoding="utf-8") and "secret" in saved.read_text(encoding="utf-8")
    assert "1.234" not in record.public(issue) and "AFMRealDataAcceptanceTests.swift:50" in record.public(issue)
    xctest = f"{Path.home()}/r/AFMRealFileSmokeTests.swift:31: error: -[SpinLabAppTests.A testB] : 1.234 is wrong"
    assert record.public(xctest).startswith("~/r/AFMRealFileSmokeTests.swift:31") and "1.234" not in record.public(xctest)
    assert record.public(f"✘ {Path.home()}/x") == "✘ ~/x" and record.public("read /Users/someone/scan.ibw") == "read ~/scan.ibw"
    # A check in a shared helper is reported at the helper's line; the name of the test then gives it away.
    title = sorted(t for t in record.real_file_tests()[1] if " " in t)[0]
    helper = f'✘ Test "{title}" recorded an issue at TestSupport.swift:9:5: Expectation failed: (height → 1.234) == 2'
    assert "1.234" not in record.public(helper) and "1.234" in record.public(helper.replace(title, "Another test"))
    monkeypatch.setenv("SPINLAB_ON_GITHUB_MAC", "1")
    assert "1.234" in record.public(issue)


def test_old_records_go(tmp_path, monkeypatch):
    monkeypatch.setattr(record, "KEEP", 2)
    for age in range(4):
        write(tmp_path, monkeypatch, layout_run())
        [new] = (tmp_path / "records").glob("1970*.txt")
        new.rename(new.with_name(f"0{age}-{new.name}"))
    write(tmp_path, monkeypatch, layout_run())
    assert [p.name[:4] for p in sorted((tmp_path / "records").glob("*.txt"))] == ["03-1", "1970"]


@pytest.mark.parametrize("fails", [True, False])
def test_the_watchdog_saves_and_prints_it_only_after_a_failure(tmp_path, fails):
    program = "import os, sys, time\n" + "".join(f"print({line!r}, file=sys.stderr, flush=True)\n" for _, line in queue_run()) + (
        "open(os.environ['SPINLAB_TEST_NOTES'], 'a').write(f'7\\t{time.time():.3f}\\tbegan\\t-\\tqueue\\n')\n"
        f"sys.exit({int(fails)})")
    env = dict(os.environ, SPINLAB_TEST_FAILURES=str(tmp_path / "records"))
    done = subprocess.run([sys.executable, str(SCRIPTS / "swift_test_watchdog.py"), "--artifact-dir", str(tmp_path / "logs"),
                           "--", sys.executable, "-c", program], capture_output=True, text=True, env=env, timeout=60)
    assert done.returncode == int(fails)
    printed = [line for line in done.stderr.splitlines() if line.startswith(record.MARK)]
    assert bool(printed) == fails and any("handled → false" in line for line in printed) == fails
    assert len(list((tmp_path / "records").glob("*.txt"))) == int(fails)
