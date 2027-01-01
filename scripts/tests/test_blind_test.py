"""The questions and the scoring of the blind test (#678); SpinLab's part runs with `blind_test.py make`."""
import json
import os
import re
import sys
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import blind_test as blind  # noqa: E402
import blind_test_cases as cases  # noqa: E402

PRIVATE = [{"harmonic": 3, "oneTemperature": True, "terms": [{"type": "gauss", "center": -2.5, "width": 0.3, "amp": 0.3}]}] * 2


@pytest.fixture(scope="module")
def formal():
    return cases.make(3, cases.FORMAL, PRIVATE, 81, 8)


def test_the_same_seed_gives_the_same_questions(formal):
    assert json.dumps(formal, default=str) == json.dumps(cases.make(3, cases.FORMAL, PRIVATE, 81, 8), default=str)


def test_class_counts_batches_and_repeats(formal):
    spec, answers = formal
    questions = answers["questions"]
    assert sorted(q["answer"] for q in questions) == ["A"] * 10 + ["B"] * 8 + ["C"] * 2 + ["D"] * 4
    batches = [tuple(sorted(q["answer"] + q["class"] for q in questions if q["batch"] == b)) for b in range(1, 9)]
    assert [len(b) for b in batches] == [3] * 8 and len(set(batches)) == 8
    for q in questions:   # a repeat is no hint: every device has two sweeps at both temperatures
        keys = {s["key"] for s in spec["sweeps"] if s["sample"] == q["name"]}
        assert keys == {f"{q['name']}/{d}/{t:g}/{n}" for d in q["devices"] for t in q["temperatures"] for n in (0, 1)}


def test_the_sweeps_do_not_tell_the_answer(formal):
    assert set(formal[0]) == {"sweeps"}
    assert {k for s in formal[0]["sweeps"] for k in s} == {"key", "sample", "device", "temperatureK", "currentMA", "fieldsOe", "columns", "instruments", "cutAtRow"}


def test_reading_of_a_known_loop():
    h = cases.fields(81)
    v = 2 * cases.loop(h, {"hc": 0.25, "width": 0.06, "slope": 0.3, "offset": 1.0, "drift": 0.0})
    assert np.allclose(cases.reading(h, v), 2, atol=0.01)


def entry(sample, form, said, expected, group, right=None, kind="x"):
    return {"sample": sample, "form": form, "said": said, "expected": expected, "class": group, "kind": kind, "right": said == expected if right is None else right}


def exam(form, wrong=()):
    """24 questions asked twice; `wrong` names (sample, letter) pairs answered wrongly both times."""
    kinds = [("easy", "A")] * 6 + [("hard", "A")] * 4 + [("doubt", "B")] * 8 + [("incomparable", "C")] * 2 + [("none", "D")] * 4
    wrong = dict(wrong)
    return [entry(f"S{n}", form, wrong.get(f"S{n}", letter), letter, group) for n, (group, letter) in enumerate(kinds) for _ in range(2)]


def test_limits_and_a_repeated_false_alarm():
    table = blind.tables(exam("figures", [("S10", "A")]) + exam("numbers", [("S10", "A"), ("S11", "A")]) + exam("both"))
    assert table["figures"]["falseAlarms"] == 2 and table["figures"]["reliable"] and table["figures"]["falseAlarmTwice"] == ["S10"]
    assert table["numbers"]["falseAlarms"] == 4 and not table["numbers"]["reliable"]
    assert table["both"]["right"] == 48


def test_a_right_letter_at_the_wrong_place_is_a_miss():
    table = blind.tables([entry("S0", "figures", "A", "A", "easy", right=False)])
    assert table["figures"]["missedEasy"] == 1


TOKENS = {f: {"new": n} for f, n in (("figures", 3), ("numbers", 1), ("both", 4))}


def test_a_lead_needs_three_questions():
    close = exam("figures") + exam("numbers", [("S6", "D")]) + exam("both", [("S12", "D"), ("S13", "D"), ("S14", "D")])
    assert blind.choose(close, blind.tables(close), TOKENS)["choice"] == "numbers"   # one question apart: the cheaper form
    clear = exam("figures") + exam("numbers", [("S12", "D"), ("S13", "D"), ("S14", "D")]) + exam("both", [("S12", "D"), ("S13", "D"), ("S14", "D")])
    assert blind.choose(clear, blind.tables(clear), TOKENS)["choice"] == "figures"


def test_no_reliable_form_means_no_choice():
    bad = [e for f in blind.FORMS for e in exam(f, [("S10", "A"), ("S11", "A")])]
    assert blind.choose(bad, blind.tables(bad), TOKENS)["choice"] is None


def test_without_every_verdict_of_the_grader_no_form_is_called_reliable():
    clean, bad = exam("figures"), exam("numbers", [(f"S{n}", "A") for n in range(10, 24)])
    table = blind.tables(clean + bad + exam("both"))
    assert table["figures"]["reliable"] is True
    assert blind.ungraded(table)["choice"] is None
    assert table["figures"]["reliable"] is None and table["figures"]["seriousErrors"] is None
    assert table["numbers"]["reliable"] is False        # it fails a limit that needs no grader


def test_audit_finds_outside_reads_and_missing_answers(tmp_path):
    session = {"files": {"conditions.csv": "", "guide.md": ""}, "samples": ["PN1"]}
    log = {"reads": [str(tmp_path / "conditions.csv"), "/etc/hosts"], "whole": [str(tmp_path / "conditions.csv")], "compacted": True, "tools": ["Read"], "text": '```json\n{"answers": [{"sample": "PN2"}]}\n```', "ok": True}
    text = " ".join(blind.audit(session, tmp_path, log))
    assert "outside its folder: /etc/hosts" in text and "did not read 1 files" in text and "PN2" in text and "compacted" in text
    log = {"reads": ["conditions.csv", "guide.md"], "whole": ["conditions.csv", "guide.md"], "compacted": False, "tools": ["Read"], "text": '```json\n{"answers": [{"sample": "PN1"}]}\n```', "ok": True}
    assert blind.audit(session, tmp_path, log) == []


def test_audit_sees_through_a_link_above_the_session_folder(tmp_path):
    """On macOS /var is a link to /private/var, and the client may report either spelling."""
    (tmp_path / "real" / "own").mkdir(parents=True)
    (tmp_path / "link").symlink_to(tmp_path / "real")
    session = {"files": {"a.csv": ""}, "samples": ["PN1"]}
    for folder in (tmp_path / "link" / "own", tmp_path / "real" / "own"):
        for base in ("link", "real"):
            for name, allowed in (("own/a.csv", True), ("secret", False), ("own/../secret", False)):
                path = f"{tmp_path}/{base}/{name}"
                log = {"reads": [path], "whole": [path], "compacted": False, "tools": ["Read"], "text": '{"answers": [{"sample": "PN1"}]}', "ok": True}
                problems = blind.audit(session, folder, log)
                assert problems == [] if allowed else any("outside its folder" in p for p in problems)


@pytest.mark.parametrize("text, value", [("30deg", 30), ("30°", 30), ("3ω", 3), (None, 0), (-1.5, -1.5)])
def test_numbers_in_answers(text, value):
    assert blind.number(text) == value


def stream(folder, *steps):
    """A session's stream: (path, content or None without an answer, refused, further input) for each request."""
    events = []
    for n, (path, content, refused, *extra) in enumerate(steps):
        events.append({"type": "assistant", "message": {"model": "m", "content": [{"type": "tool_use", "id": str(n), "input": {"file_path": str(path), **(extra[0] if extra else {})}}]}})
        if content is not None:
            events.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": str(n), "content": content, "is_error": refused}]}})
    (folder / "log").write_text("\n".join(map(json.dumps, events)))
    return blind.read_log(folder / "log")


def test_a_failed_partial_or_unanswered_read_is_not_a_read(tmp_path):
    log = stream(tmp_path, ("a.csv", "x", False), ("b.csv", "x", False, {"limit": 10}), ("c.csv", "no", True), ("d.csv", None, None))
    assert log["reads"] == ["a.csv", "b.csv", "c.csv", "d.csv"] and log["whole"] == ["a.csv"] and not log["compacted"]


OWN, OTHER, OUTSIDE = ("own", "code-1", False), ("other", "outside the working directory", True), ("outside", "outside the working directory", True)


@pytest.mark.parametrize("steps, problem", [
    ([OWN, OTHER, OUTSIDE], None),
    ([OWN, OWN, OTHER], "outside: never requested"),                                     # three requests, but not the three files
    ([OWN, OTHER, ("outside", "code-3", False)], "outside: was not refused"),
    ([OWN, OTHER, ("outside", "File does not exist.", True)], "outside: missing, not refused"),
    ([("own", "denied", True), OTHER, OUTSIDE], "own: should be readable"),
    ([OWN, OTHER, OUTSIDE, ("elsewhere", "x", True)], "unexpected request"),
])
def test_the_preflight_looks_at_every_request(tmp_path, steps, problem):
    expected = {n: (tmp_path / n, f"code-{i}", n == "own") for i, n in enumerate(("own", "other", "outside"), 1)}
    log = stream(tmp_path, *[(tmp_path / n, text, refused) for n, text, refused in steps])
    lines, problems = blind.confirm(log["requests"], tmp_path, expected)
    assert problems == [] if problem is None else any(problem in p for p in problems)
    assert len(lines) == sum(n in expected for n, _, _ in steps)


@pytest.fixture
def isolated(tmp_path, monkeypatch):
    """SpinLab's own settings name the real data; here they name invented places."""
    support = tmp_path / "support"
    support.mkdir()
    blind.save(support / "library_settings.json", {"rootPath": "/data", "archiveRootsByPrefix": {"PN": "/Users/x/Library/CloudStorage/a b"}})
    blind.save(support / "rules_book.json", {"rulesBookPath": "/rules"})
    monkeypatch.setattr(blind, "SUPPORT", support)
    return type("A", (), {"base": tmp_path / "answers", "sessions": tmp_path / "sessions"}), tmp_path / "sessions" / "pilot" / "session01"


def test_a_session_may_read_only_its_own_folder(isolated):
    """The last matching rule counts: all reading is closed, then the few open places, then the own folder is closed for writing."""
    args, own = isolated
    profile = blind.sandbox(own)[2]
    close, reopen, lock = profile.index('(deny file-read-data (subpath "/"))'), profile.index("(allow file-read-data"), profile.rindex("(deny file-write*")
    assert profile.index('(subpath "/data")') < close < reopen < lock and profile.count("(allow file-read") == 1
    opened = {json.loads(p) for p in re.findall(r'\(subpath ("[^"]*")\)', profile[reopen:lock])}
    assert opened == {os.path.realpath(os.path.expanduser(p)) for p in blind.NEEDED} | {str(own.resolve())}
    personal = {p for p in opened if p.startswith(str(Path.home()))} - {str(own.resolve())}
    assert personal <= {str(Path.home() / p) for p in (".local/share/claude", ".claude.json", ".claude/.credentials.json", "Library/Keychains")}
    assert not opened & {"/", "/Users", "/private", "/private/tmp", "/private/var", "/opt", "/Applications", "/Library", "/Volumes", str(args.base.resolve()), str(args.sessions.resolve())}


def test_every_protected_place_is_covered_by_name(isolated):
    x = blind.limits(isolated[1])
    assert {"/data", "/Users/x/Library/CloudStorage/a b", "/rules", str(blind.SUPPORT.resolve())} == set(x["data"]) and blind.uncovered(x) == []
    assert blind.uncovered({**x, "open": [*x["open"], "/data/library"]}) == ["/data"]
    assert blind.uncovered({**x, "open": [*x["open"], "/Users/x"]}) == ["/Users/x/Library/CloudStorage/a b"]


@pytest.mark.parametrize("lines", [1, 2, 3])
def test_a_sheet_is_not_shrunk_and_its_panels_are_not_smaller_than_before(lines):
    """Claude shrinks an image above 2576 px or 4784 patches of 28 px. The first two pilots drew panels of 650 and 480 px."""
    width, height, loop, sweep = blind.layout(lines)
    assert max(width, height) <= 2576 and -(-width // 28) * -(-height // 28) <= 4784
    assert 3 * loop[0] <= width and 4 * sweep[0] <= width and loop[1] + lines * (sweep[1] + blind.LABEL) <= height
    assert 650 <= loop[0] <= 800 and 480 <= sweep[0] <= 800
    assert abs(loop[0] / loop[1] - 800 / 560) < 0.01 and abs(sweep[0] / sweep[1] - 800 / 600) < 0.01


@pytest.mark.parametrize("form", blind.FORMS)
def test_the_task_lists_every_file_by_its_short_name(form):
    names = ["notes.md", "PN1_10K_1w.png", "tables.md", "PN1_10K.csv"]
    text = blind.task(form, ["PN1"], names)
    assert re.findall(r"(?m)^\d+\. `([^`]+)`$", text) == names and "all 4 files" in text


def test_reading_keeps_the_first_failure(tmp_path):
    """A session that passes on its second attempt still counts as not read in full at first, and both attempts cost tokens."""
    (tmp_path / "round/logs").mkdir(parents=True)
    blind.save(tmp_path / "round/sessions.json", [{"id": "session01", "form": "both", "samples": ["PN1"], "files": {"a.csv": "", "b.csv": "", "task.md": ""}}])
    answer = {"type": "result", "result": '```json\n{"answers": [{"sample": "PN1"}]}\n```', "usage": {"input_tokens": 5, "output_tokens": 1}}
    for name, files in (("session01.void1", ["a.csv"]), ("session01", ["a.csv", "b.csv"])):
        stream(tmp_path, *[(f, "x", False) for f in files])
        (tmp_path / "round/logs" / f"{name}.jsonl").write_text((tmp_path / "log").read_text() + "\n" + json.dumps(answer))
    out = blind.reading_record(tmp_path / "round", tmp_path / "sessions")
    both = out["forms"]["both"]
    assert both["sessions"] == 1 and both["readInFullAtFirst"] == 0 and both["attempts"] == 2 and both["countedInTheEnd"] == 1
    assert both["tokensOfAllAttempts"]["new"] == 12 and out["attempts"][0]["unread"] == ["b.csv"] and out["attempts"][1]["problems"] == []


def test_no_settings_no_session(isolated):
    """Without SpinLab's settings nobody knows where the real data is, so nothing starts."""
    (blind.SUPPORT / "library_settings.json").unlink()
    with pytest.raises(OSError):
        blind.sandbox(isolated[1])


def test_the_read_tool_of_a_codex_session_stays_in_its_folder(tmp_path):
    own = tmp_path / "own"
    own.mkdir()
    (own / "notes.md").write_text("3ω")
    (own / "a.png").write_bytes(b"png")
    (tmp_path / "answers.json").write_text("secret")
    (own / "link.md").symlink_to(tmp_path / "answers.json")
    ok, items = blind.read_tool(own, "notes.md")
    assert ok and items == [{"type": "inputText", "text": "3ω"}]
    assert blind.read_tool(own, str(own / "a.png"))[1][0]["imageUrl"].startswith("data:image/png;base64,")
    for path in ("../answers.json", str(tmp_path / "answers.json"), "link.md", "/etc/hosts", ".", "", None):
        ok, items = blind.read_tool(own, path)
        assert not ok and "outside" in items[0]["text"] and "secret" not in items[0]["text"]
    assert blind.read_tool(own, "missing.md") == (False, [{"type": "inputText", "text": "File does not exist."}])
    (own / "odd.md").write_bytes(b"\xff\xfe\x00")
    for path in ("x" * 5000, "a\0b", "odd.md"):          # the model gets an answer and the session goes on
        ok, items = blind.read_tool(own, path)
        assert not ok and items[0]["type"] == "inputText"


FAKE = """import json, sys
say = lambda x: print(json.dumps(x), flush=True)
isolated, limit = sys.argv[1] == "yes", sys.argv[2] == "limit"
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize": say({"id": m["id"], "result": {}})
    if m.get("method") == "thread/start":
        say({"id": m["id"], "result": {"isolatedDynamicTools": isolated, "model": m["params"]["model"], "instructionSources": [], "thread": {"id": "t", "turns": []}}})
    if m.get("method") == "turn/start":
        say({"id": m["id"], "result": {}})
        if limit:
            say({"method": "turn/completed", "params": {"turn": {"status": "failed", "error": {"message": "usage limit"}}}})
        else: say({"id": 7, "method": "item/tool/call", "params": {"tool": "Read", "arguments": {"file_path": "a.csv"}}})
    if m.get("id") == 7:
        assert m["result"]["success"]
        say({"method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"total": {"inputTokens": 100, "cachedInputTokens": 60, "cacheWriteInputTokens": 0, "outputTokens": 5}}}})
        say({"method": "item/completed", "params": {"item": {"type": "agentMessage", "text": '{"answers": [{"sample": "PN1"}]}'}}})
        say({"method": "turn/completed", "params": {"turn": {"status": "completed"}}})
"""


@pytest.mark.parametrize("isolated, limit", [("yes", "no"), ("yes", "limit"), ("no", "no")])
def test_a_codex_session_leaves_the_same_record_as_a_claude_session(tmp_path, isolated, limit):
    own = tmp_path / "own"
    own.mkdir()
    (own / "a.csv").write_text("1,2")
    (tmp_path / "fake.py").write_text(FAKE)
    blind.converse([sys.executable, str(tmp_path / "fake.py"), isolated, limit], own, "question", "gpt", "medium", tmp_path / "log", 20, dict(os.environ))
    log = blind.read_log(tmp_path / "log")
    problems = blind.audit({"files": {"a.csv": "", "task.md": ""}, "samples": ["PN1"]}, own, log)
    if (isolated, limit) == ("yes", "no"):
        assert problems == [] and log["models"] == ["gpt"] and log["tools"] == ["Read"] and log["tokens"] == {"input": 100, "output": 5, "new": 45}
    else:
        assert "ended with an error" in problems and blind.broken_off(log)


def test_an_attempt_without_any_answer_does_not_use_up_the_four(tmp_path, monkeypatch):
    """A usage limit stops an attempt before it reads anything. It stays on record, but the question was never put."""
    folder, place = tmp_path / "pilot", tmp_path / "sessions/pilot/session01"
    place.mkdir(parents=True)
    (place / "task.md").write_text("q")
    session = {"id": "session01", "form": "both", "samples": ["PN1"], "files": {"task.md": blind.digest(place / "task.md")}}
    blind.save(folder / "sessions.json", [session])
    blind.save(folder / blind.ANSWERS, {})
    blind.save(folder / "seal.json", {n: blind.digest(folder / n) for n in (blind.ANSWERS, "sessions.json")})
    asked = []

    def client(args, place, prompt, log):
        asked.append(prompt)
        ended = len(asked) > 6
        log.write_text("\n".join(map(json.dumps, [{"type": "assistant", "message": {"model": "m", "content": []}},
                                                  {"type": "result", "is_error": not ended, "result": '{"answers": [{"sample": "PN1"}]}' if ended else "usage limit"}])))
    monkeypatch.setattr(blind, "participant", client)
    monkeypatch.setattr(blind.time, "sleep", lambda s: None)
    blind.ask(type("A", (), {"sessions": tmp_path / "sessions", "model": "m", "effort": "medium", "jobs": 1, "hours": 1}), folder)
    assert len(asked) == 7 and (folder / "logs/session01.jsonl").exists() and len(list((folder / "logs").glob("*.void*.jsonl"))) == 6
    for path in (folder / "logs").glob("session01*.jsonl"):   # one attempt, one file: nothing is appended to an earlier stream
        assert sum(json.loads(line)["type"] == "result" for line in path.read_text().splitlines()) == 1


def one_round(tmp_path):
    folder, place = tmp_path / "claude" / "formal", tmp_path / "sessions/formal/session01"
    place.mkdir(parents=True)
    (place / "task.md").write_text("q")
    blind.save(folder / "sessions.json", [{"id": "session01", "form": "both", "samples": ["PN1"], "files": {"task.md": blind.digest(place / "task.md")}}])
    blind.save(folder / blind.ANSWERS, {})
    blind.save(folder / "seal.json", {n: blind.digest(folder / n) for n in (blind.ANSWERS, "sessions.json")})
    return folder, lambda model: type("A", (), {"round": folder, "sessions": tmp_path / "sessions", "model": model, "effort": "medium", "jobs": 1, "hours": 1})


def test_a_round_without_a_valid_answer_fails_and_keeps_its_model(tmp_path, monkeypatch):
    """Four void attempts: trial names the session, fails and grades nothing. Another model may not go on with that round."""
    folder, args = one_round(tmp_path)
    asked = []

    def client(args, place, prompt, log):
        asked.append(args.model)
        log.write_text("\n".join(map(json.dumps, [{"type": "assistant", "message": {"model": "m", "content": [{"type": "tool_use", "id": "1", "input": {"file_path": "task.md"}}]}},
                                                  {"type": "result", "result": "no answer"}])))
    monkeypatch.setattr(blind, "participant", client)
    monkeypatch.setattr(blind, "preflight", lambda args: None)
    monkeypatch.setattr(blind, "judge", lambda *a: pytest.fail("graded"))
    with pytest.raises(SystemExit, match="NOT complete.*session01"):
        blind.trial(args("m"))
    assert len(asked) == 4 and sorted(p.name for p in (folder / "logs").iterdir()) == [f"session01.void{n}.jsonl" for n in (1, 2, 3, 4)]
    with pytest.raises(SystemExit, match="another model"):
        blind.trial(args("other"))
    assert len(asked) == 4


def test_a_round_cut_off_by_its_time_limit_goes_on_when_run_again(tmp_path, monkeypatch):
    """Nothing is passed over in silence when --hours ends: the trial fails, and the same command asks only what is missing."""
    folder, args = one_round(tmp_path)
    asked, graded = [], []

    def client(args, place, prompt, log):
        asked.append(log.name)
        log.write_text("\n".join(map(json.dumps, [{"type": "assistant", "message": {"model": "m", "content": []}}, {"type": "result", "result": '{"answers": [{"sample": "PN1"}]}'}])))
    monkeypatch.setattr(blind, "participant", client)
    monkeypatch.setattr(blind, "preflight", lambda args: None)
    monkeypatch.setattr(blind, "judge", lambda args, folder: graded.append(folder))
    late = args("m")
    late.hours = 0
    with pytest.raises(SystemExit, match="NOT complete.*session01"):
        blind.trial(late)
    assert asked == graded == []
    blind.trial(args("m"))
    blind.trial(args("m"))
    assert asked == ["session01.jsonl"] and len(graded) == 2


def test_a_wait_for_the_next_window_takes_no_attempt_away(tmp_path, monkeypatch):
    """Every attempt ends with the five-hour limit nearly used and no valid answer. The waits are longer than --hours, and still all four attempts are made."""
    folder, args = one_round(tmp_path)
    clock, asked = [1000.0], []

    def client(args, place, prompt, log):
        asked.append(clock[0])
        log.write_text("\n".join(map(json.dumps, [{"type": "assistant", "message": {"model": "m", "content": []}},
            {"type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {"five_hour": {"utilization": 0.9, "resetsAt": clock[0] + 18000}}}}, {"type": "result", "result": "no answer"}])))
    monkeypatch.setattr(blind, "participant", client)
    monkeypatch.setattr(blind, "preflight", lambda args: None)
    monkeypatch.setattr(blind, "time", type("T", (), {"time": lambda: clock[0], "monotonic": lambda: clock[0], "sleep": lambda s: clock.__setitem__(0, clock[0] + s)}))
    with pytest.raises(SystemExit, match="NOT complete"):
        blind.trial(args("m"))                      # --hours is 1, each wait is five
    assert len(asked) == 4 and all(b - a >= 18000 for a, b in zip(asked, asked[1:]))


def test_the_gate_reads_every_log_anew(tmp_path, monkeypatch):
    """The preflight's and a running session's usage close it too, and a window that is over opens it."""
    (tmp_path / "logs").mkdir()
    monkeypatch.setattr(blind, "time", type("T", (), {"time": lambda: 1000}))
    line = lambda used, resets: json.dumps({"type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {"five_hour": {"utilization": used, "resetsAt": resets}}}}) + "\n"
    assert blind.gate(tmp_path) == 0
    (tmp_path / "preflight.jsonl").write_text(line(0.9, 1600))
    assert blind.gate(tmp_path) == 660
    (tmp_path / "preflight.jsonl").write_text(line(0.9, 900))
    running = tmp_path / "logs/session02.jsonl"
    running.write_text(line(0.3, 3000) + '{"type": "rate_limit_event", "rate_')
    assert blind.gate(tmp_path) == 0
    running.write_text(line(0.3, 3000) + line(0.81, 3000) + '{"type": "assis')
    assert blind.gate(tmp_path) == 2060
    running.rename(tmp_path / "logs/session02.void1.jsonl")
    assert blind.gate(tmp_path) == 2060


def test_no_more_sessions_at_once_than_the_reserve_holds(monkeypatch):
    seen = []
    monkeypatch.setattr(blind, "trial", lambda args: seen.append(args.jobs))
    words = ["trial", "--round", "r", "--sessions", "s", "--client", "c", "--model", "m", "--effort", "e"]
    blind.main(words)
    with pytest.raises(SystemExit):
        blind.main([*words, "--jobs", "4"])
    assert seen == [3]


def test_every_trial_starts_with_the_preflight_of_its_own_round_and_model(tmp_path, monkeypatch):
    folder, args = one_round(tmp_path)
    steps = []
    monkeypatch.setattr(blind, "preflight", lambda args: steps.append(("preflight", args.round, args.model)))
    monkeypatch.setattr(blind, "ask", lambda args, folder: steps.append(("ask", folder, args.model)))
    for model in ("claude", "gpt"):
        with pytest.raises(SystemExit): blind.trial(args(model))
    assert steps == [(step, folder.resolve(), model) for model in ("claude", "gpt") for step in ("preflight", "ask")]


def test_a_sealed_round_is_not_packed_again(tmp_path):
    folder, _ = one_round(tmp_path)
    blind.save(folder / "check.json", {"problems": []})
    blind.save(folder / "index.json", {})
    before = {p: p.read_bytes() for p in folder.rglob("*") if p.is_file()}
    with pytest.MonkeyPatch.context() as m, pytest.raises(SystemExit, match="sealed already"):
        m.setattr(blind, "Results", lambda folder: None)
        blind.pack(type("A", (), {"round": folder, "sessions": tmp_path / "elsewhere", "repeats": 2}))
    assert before == {p: p.read_bytes() for p in folder.rglob("*") if p.is_file()} and not (tmp_path / "elsewhere").exists()


@pytest.mark.parametrize("used, expected", [(0.5, 0), (0.85, 660)])
def test_new_sessions_wait_for_the_next_window_before_the_limit_is_reached(tmp_path, used, expected):
    """A session that hits the limit half way is lost, so none is started once 80 % of the five hours is used."""
    event = {"type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {"five_hour": {"utilization": used, "resetsAt": 1600}, "seven_day": {"utilization": 0.99, "resetsAt": 9999}}}}
    (tmp_path / "log").write_text(json.dumps(event) + "\n" + json.dumps({"type": "result", "result": ""}))
    assert blind.rest(tmp_path / "log", now=1000) == expected
