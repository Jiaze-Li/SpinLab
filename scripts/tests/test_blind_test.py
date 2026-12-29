"""The questions and the scoring of the blind test (#678); SpinLab's part runs with `blind_test.py make`."""
import json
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
    return cases.make(3, cases.FORMAL, PRIVATE, 81, 4)


def test_the_same_seed_gives_the_same_questions(formal):
    assert json.dumps(formal, default=str) == json.dumps(cases.make(3, cases.FORMAL, PRIVATE, 81, 4), default=str)


def test_class_counts_batches_and_repeats(formal):
    spec, answers = formal
    questions = answers["questions"]
    assert sorted(q["answer"] for q in questions) == ["A"] * 10 + ["B"] * 8 + ["C"] * 2 + ["D"] * 4
    batches = [tuple(sorted(q["answer"] + q["class"] for q in questions if q["batch"] == b)) for b in (1, 2, 3, 4)]
    assert [len(b) for b in batches] == [6] * 4 and len(set(batches)) == 4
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


def test_audit_finds_outside_reads_and_missing_answers(tmp_path):
    session = {"files": {"conditions.csv": "", "guide.md": ""}, "samples": ["PN1"]}
    log = {"reads": [str(tmp_path / "conditions.csv"), "/etc/hosts"], "whole": [str(tmp_path / "conditions.csv")], "compacted": True, "tools": ["Read"], "text": '```json\n{"answers": [{"sample": "PN2"}]}\n```', "ok": True}
    text = " ".join(blind.audit(session, tmp_path, log))
    assert "outside its folder: /etc/hosts" in text and "did not read 1 files" in text and "PN2" in text and "compacted" in text
    log = {"reads": ["conditions.csv", "guide.md"], "whole": ["conditions.csv", "guide.md"], "compacted": False, "tools": ["Read"], "text": '```json\n{"answers": [{"sample": "PN1"}]}\n```', "ok": True}
    assert blind.audit(session, tmp_path, log) == []


@pytest.mark.parametrize("text, value", [("30deg", 30), ("30°", 30), ("3ω", 3), (None, 0), (-1.5, -1.5)])
def test_numbers_in_answers(text, value):
    assert blind.number(text) == value


def test_a_failed_or_partial_read_is_not_a_read(tmp_path):
    use = lambda n, **i: {"type": "assistant", "message": {"model": "m", "content": [{"type": "tool_use", "id": n, "input": i}]}}
    events = [use("1", file_path="a.csv"), use("2", file_path="b.csv", limit=10), use("3", file_path="c.csv"),
              {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "3", "is_error": True}]}}]
    (tmp_path / "log").write_text("\n".join(map(json.dumps, events)))
    log = blind.read_log(tmp_path / "log")
    assert log["reads"] == ["a.csv", "b.csv", "c.csv"] and log["whole"] == ["a.csv"] and not log["compacted"]


def test_a_session_may_read_only_its_own_folder(tmp_path):
    """The last matching rule counts: everything private is hidden, then the own folder is opened for reading and closed for writing."""
    guard = tmp_path / "guard.py"
    guard.write_text("#!/bin/sh\necho '(version 1)(allow default)(deny file-write* (subpath \"/data\"))'\n")
    guard.chmod(0o755)
    own = tmp_path / "sessions" / "pilot" / "session01"
    args = type("A", (), {"guard": str(guard), "base": tmp_path / "answers", "sessions": tmp_path / "sessions"})
    profile = blind.sandbox(args, own)[2]
    hide, show, lock = profile.index("(deny file-read-data"), profile.index("(allow file-read-data"), profile.rindex("(deny file-write*")
    assert profile.index('(subpath "/data")') < hide < show < lock
    for place in (tmp_path / "answers", tmp_path / "sessions", Path.home() / "Downloads", Path.home() / "Documents"):
        assert json.dumps(str(place.resolve()), ensure_ascii=False) in profile[hide:show]
    assert str(own.resolve()) in profile[show:lock] and profile[show:lock].count("subpath") == 1
