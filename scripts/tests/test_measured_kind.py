"""Which test a recorded plot is: objective sweep axis and explicit labels only, no curve-shape judgements (#936)."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from web_library_export import measured_kind as mk  # noqa: E402


def kind(swept, method=None, file="a.dat", **plot):
    return mk.measured_kind({"method": method, "fileName": file}, {"xQuantity": swept, "signal": "Bridge 1", **plot})


@pytest.mark.parametrize("swept, method, expected", [
    ("temperature", "RT", "RT"), ("angle", "XY", "rotation"), ("current", "IV", "IV"), ("position", "afm", "AFM"), ("reciprocal", "rsm", "RSM"),
])
def test_what_was_swept_names_the_test(swept, method, expected) -> None:
    assert kind(swept, method) == expected


def test_a_missing_or_mismatched_label_still_returns_the_swept_test() -> None:
    assert kind("temperature", "unknown") == "RT"
    assert kind("temperature", "MR") == "RT"
    assert kind("angle") == "rotation"
    assert kind("position", "unknown") == "AFM"
    assert kind("reciprocal") == "RSM"


@pytest.mark.parametrize("method, harmonic", [("ahe", None), ("3w", 1), ("3w", 2), ("3w", 3), ("3w", None), ("2w", 2)])
def test_all_harmonics_of_a_transverse_field_sweep_are_one_test(method, harmonic) -> None:
    assert kind("field", method, harmonic=harmonic) == "AHE"


def test_a_longitudinal_field_sweep_is_mr() -> None:
    assert kind("field", "MR") == "MR"


def test_a_channel_named_in_the_file_name_counts_for_that_channel_only() -> None:
    file = "S1_ch2_Rxx_ch3_Rxy_5K.dat"
    assert kind("field", "unknown", file, signal="Bridge 2") == "MR"
    assert kind("field", "unknown", file, signal="Bridge 3") == "AHE"
    assert kind("field", "unknown", file, signal="Bridge 1") is None
    assert kind("field", "unknown", "ch1_S1_Rxy_ch2_S2_Rxy_5K.dat", signal="Bridge 2") == "AHE"
    assert kind("field", "unknown", "ch1_S1_ch2_S2_Rxy.dat", signal="Bridge 1") == "AHE", "one word at the end is for all"


def test_ambiguous_or_unknown_field_sweeps_stay_none() -> None:
    assert kind("field", "unknown") is None
    assert kind("field", None) is None
    assert kind("field", "MR", "S1_ch1_Rxy.dat") is None
    assert kind("field", "XY") is None
    assert kind("frequency", "unknown") is None
    assert kind(None, "unknown") is None


def test_no_curve_shape_or_stray_judgement_helpers_exist() -> None:
    assert not hasattr(mk, "field_parity")
    assert not hasattr(mk, "stray_readings")
