"""Which test a recorded plot is: what was swept decides, the labels and the shape of the loop only check it (#910)."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from web_library_export.measured_kind import field_parity, measured_kind, stray_readings  # noqa: E402

FIELD = [b / 10 for b in range(-30, 31)]
SWEEP = FIELD + FIELD[::-1]


def branches(up, down) -> dict:
    return {"x": SWEEP, "y": [up(b) for b in FIELD] + [down(b) for b in FIELD[::-1]]}


# A magnetic loop: the branches switch at opposite fields. A butterfly: each branch has its peak at its own side.
HALL = branches(lambda b: 5 + (1 if b > 1 else -1), lambda b: 5 + (1 if b > -1 else -1))
BUTTERFLY = branches(lambda b: 100 - b * b + (2 if 0 < b < 1 else 0), lambda b: 100 - b * b + (2 if -1 < b < 0 else 0))
MIXED = branches(lambda b: b + b * b / 2, lambda b: b + b * b / 2)


def kind(swept, method=None, file="a.dat", curve=None, **plot):
    return measured_kind({"method": method, "fileName": file}, {"xQuantity": swept, "signal": "Bridge 1", **plot}, curve)


@pytest.mark.parametrize("swept, method, expected", [
    ("temperature", "RT", "RT"), ("angle", "XY", "rotation"), ("current", "IV", "IV"), ("position", "afm", "AFM"), ("reciprocal", "rsm", "RSM"),
])
def test_what_was_swept_names_the_test(swept, method, expected) -> None:
    assert kind(swept, method) == (expected, [])


def test_a_missing_label_does_not_matter_where_the_sweep_is_enough() -> None:
    assert kind("temperature", "unknown") == ("RT", [])
    assert kind("angle") == ("rotation", [])
    assert kind("position", "unknown") == ("AFM", []) and kind("reciprocal") == ("RSM", [])


def test_a_label_that_contradicts_the_sweep_is_reported_and_the_sweep_stands() -> None:
    name, reasons = kind("temperature", "MR")
    assert name == "RT" and len(reasons) == 1 and "MR" in reasons[0]


@pytest.mark.parametrize("method, harmonic", [("ahe", None), ("3w", 1), ("3w", 2), ("3w", 3), ("3w", None), ("2w", 2)])
def test_all_harmonics_of_a_transverse_field_sweep_are_one_test(method, harmonic) -> None:
    assert kind("field", method, curve=HALL, harmonic=harmonic) == ("AHE", [])


def test_a_longitudinal_field_sweep_is_mr() -> None:
    assert kind("field", "MR", curve=BUTTERFLY) == ("MR", [])


def test_a_channel_named_in_the_file_name_counts_for_that_channel_only() -> None:
    file = "S1_ch2_Rxx_ch3_Rxy_5K.dat"
    assert kind("field", "unknown", file, BUTTERFLY, signal="Bridge 2") == ("MR", [])
    assert kind("field", "unknown", file, HALL, signal="Bridge 3") == ("AHE", [])
    assert kind("field", "unknown", file, HALL, signal="Bridge 1")[0] is None
    assert kind("field", "unknown", "ch1_S1_Rxy_ch2_S2_Rxy_5K.dat", HALL, signal="Bridge 2") == ("AHE", [])
    assert kind("field", "unknown", "ch1_S1_ch2_S2_Rxy.dat", HALL, signal="Bridge 1") == ("AHE", []), "one word at the end is for all"


def test_a_field_sweep_nobody_named_is_left_open_even_when_its_shape_is_clear() -> None:
    for method in ("unknown", None):
        name, reasons = kind("field", method, curve=HALL)
        assert name is None and len(reasons) == 1


def test_labels_that_contradict_each_other_are_left_open() -> None:
    name, reasons = kind("field", "MR", "S1_ch1_Rxy.dat", BUTTERFLY)
    assert name is None and reasons


def test_the_label_of_a_rotation_does_not_name_a_field_sweep() -> None:
    assert kind("field", "XY", curve=BUTTERFLY)[0] is None


def test_the_shape_only_checks_the_label() -> None:
    name, reasons = kind("field", "MR", curve=HALL)
    assert name == "MR" and len(reasons) == 1
    name, reasons = kind("field", "3w", curve=BUTTERFLY, harmonic=1)
    assert name == "AHE" and len(reasons) == 1
    # Contacts that are not aligned mix both; that is no contradiction.
    assert kind("field", "ahe", curve=MIXED) == ("AHE", [])


def test_the_shape_of_a_higher_harmonic_or_of_the_other_lock_in_channel_says_nothing() -> None:
    assert kind("field", "3w", curve=BUTTERFLY, harmonic=3, component="x") == ("AHE", [])
    assert kind("field", "3w", curve=BUTTERFLY, harmonic=1, component="y") == ("AHE", [])
    assert kind("field", "3w", curve=BUTTERFLY, harmonic=None, component="x") == ("AHE", [])


def test_an_unknown_sweep_is_left_open() -> None:
    for swept in ("frequency", None):
        name, reasons = kind(swept, "unknown")
        assert name is None and reasons


def test_parity_ignores_offset_order_and_what_cannot_be_compared() -> None:
    assert field_parity(HALL["x"], HALL["y"]) == "odd"
    assert field_parity(HALL["x"][::-1], HALL["y"][::-1]) == "odd"
    assert field_parity(BUTTERFLY["x"], BUTTERFLY["y"]) == "even"
    assert field_parity(MIXED["x"], MIXED["y"]) is None
    assert field_parity([0, 1, 2, 3], [0, 1, 2, 3]) is None, "one sign of the field only"
    assert field_parity(SWEEP, [1.0] * len(SWEEP)) is None
    assert field_parity([], []) is None


def noisy(curve: dict, *strays: tuple[int, float]) -> tuple[list[float], list[float]]:
    y = [v + 0.01 * ((i * 7919) % 13 - 6) / 6 for i, v in enumerate(curve["y"])]
    for at, value in strays:
        y[at] += value
    return curve["x"], y


def test_a_reading_that_jumps_away_is_found() -> None:
    assert stray_readings(*noisy(HALL)) == []
    assert stray_readings(*noisy(HALL, (75, 4.0))) == [75]
    assert stray_readings(*noisy(HALL, (75, -4.0), (90, 3.0))) == [75, 90]


def test_what_the_field_does_to_a_loop_is_no_stray_reading() -> None:
    peak = lambda at: lambda b: 3.0 if abs(b - at) < 0.05 else 0.0  # noqa: E731
    # A sharp peak of each branch at opposite fields, and one step at the coercive field.
    assert stray_readings(*noisy(branches(peak(1.0), peak(-1.0)))) == []
    assert stray_readings(*noisy(branches(lambda b: abs(b), lambda b: abs(b)))) == [], "neither the turn at the largest field nor a kink at zero"
    # A small jump in a large loop changes nothing that is read from it.
    assert stray_readings(*noisy(HALL, (75, 0.3))) == []
    assert stray_readings([], []) == [] and stray_readings([0.0] * 20, [1.0] * 20) == []
