"""The coverage oracle of scripts/research_e2e.py: what the synthetic data must give, written independently of SpinLab."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import research_e2e as e2e  # noqa: E402


def fixture() -> dict:
    samples = [{"n": n, "uid": f"smp_{n}", "name": f"PN{n}"} for n in (1, 2, 3)]
    datasets = []
    for n in (1, 2, 3):
        for device in ("0deg", "30deg"):
            for t in (30.0, 70.0):
                if (n, device, t) == (2, "0deg", 70.0):
                    continue  # Sample 2 has no 0° reference at 70 K
                datasets.append({"n": n, "device": device, "temperatureK": t})
    datasets.append({"n": 3, "device": "60deg", "temperatureK": 30.0})  # a device that recorded 3ω only
    return {"samples": samples, "datasets": datasets}


def test_every_sample_temperature_and_harmonic_has_one_expected_state() -> None:
    expected = e2e.expected_coverage(fixture(), [1, 2, 3])
    assert expected[("smp_1", 30.0, 3)] == "drawn"
    # Sample 2 has one device only at 70 K: nothing to compare, and it is still accounted for.
    assert all(expected[("smp_2", 70.0, h)] == "notComparable" for h in (1, 2, 3))
    # The 60° device recorded 3ω only: the 0° and 30° devices are still drawn together at 1ω and 2ω.
    assert expected[("smp_3", 30.0, 1)] == "drawn" and expected[("smp_3", 30.0, 3)] == "drawn"
    # One figure per Sample, temperature and harmonic with all devices: 3 Samples x 2 temperatures x 3 harmonics.
    assert len(expected) == 18


def test_reconciliation_names_a_missing_row_a_wrong_state_and_a_figure_that_is_not_there() -> None:
    fx = fixture()
    expected = e2e.expected_coverage(fx, [1])
    rows = [{"sampleUID": k[0], "temperatureK": k[1], "harmonic": k[2], "devices": ["0deg", "30deg"], "state": state,
             "reason": "" if state == "drawn" else "why", "figures": ["fig_a"] if state == "drawn" else []} for k, state in expected.items()]
    update = {"coverage": rows, "figures": [{"id": "fig_a"}]}
    assert e2e.reconcile(fx, [update], [1])["problems"] == []
    assert e2e.reconcile(fx, [{"coverage": rows[1:], "figures": [{"id": "fig_a"}]}], [1])["problems"], "a missing row is a problem"
    wrong = [dict(rows[0], state="fitFailure", reason="x")] + rows[1:]
    assert e2e.reconcile(fx, [{"coverage": wrong, "figures": [{"id": "fig_a"}]}], [1])["problems"]
    assert e2e.reconcile(fx, [{"coverage": rows, "figures": []}], [1])["problems"], "a drawn row whose figure is not in the update is a problem"


def test_a_sample_with_only_the_zero_degree_device_is_accounted_for() -> None:
    fx = fixture()
    fx["samples"].append({"n": 4, "uid": "smp_4", "name": "PN4"})
    fx["datasets"] += [{"n": 4, "device": "0deg", "temperatureK": t} for t in (30.0, 70.0)]
    expected = e2e.expected_coverage(fx, [4])
    assert expected == {("smp_4", t, h): "notComparable" for t in (30.0, 70.0) for h in (1, 2, 3)}


def test_a_refused_isolation_stops_the_run_at_once(tmp_path: Path) -> None:
    world = e2e.World(tmp_path / "out", True, False)
    world.bin = tmp_path / "refuses"
    world.bin.write_text("#!/bin/sh\necho 'not an isolated folder' >&2\nexit 78\n")
    world.bin.chmod(0o755)
    with pytest.raises(SystemExit, match="isolation refused at first.*not an isolated folder"):
        world.spin("first", "topics", "list")
