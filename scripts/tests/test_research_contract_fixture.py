"""The Web Library's research-topic fixture must not use a field SpinLab does not write (Research Contract v1, #681).

`Tests/SpinLabAppTests/TestData/ResearchContract/research-contract-v1.json` is what SpinLab really writes for a fixed
example (checked in the local full run and daily by `ResearchContractGoldenTests`); `research_topics_fixture.py` is what the
topic pages are tested against. A field the fixture has and SpinLab never writes would make the pages pass against data
that never comes. Fields SpinLab writes only when they have a value, and that the golden example leaves empty, are
listed in OPTIONAL. Run: python3 -m pytest -q scripts/tests/test_research_contract_fixture.py
"""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GOLDEN = ROOT / "Tests" / "SpinLabAppTests" / "TestData" / "ResearchContract" / "research-contract-v1.json"
FIXTURE = Path(__file__).resolve().parent / "research_topics_fixture.py"

# Written only when set (Swift leaves nil optionals out); the golden example has no value for them.
OPTIONAL = {
    "update": {"previousUpdateID", "toolResults"},
    "evidence": {"sample", "frequencyHz", "temperatureK", "currentRmsA", "harmonic", "device", "quantity", "method", "value", "unit"},
    "figure": {"temperatureK", "device", "referenceDevice", "harmonic", "sampleUID", "conditions", "repeats", "unit", "caption",
               "width", "height"},
    "coverage": {"temperatureK", "harmonic", "device", "referenceDevice", "reason"},
    "claim": {"scope"},
    "sample": {"name", "batch", "substrate", "webSampleID"},
}
LISTS = {"figure": "figures", "coverage": "coverage", "evidence": "evidence", "claim": "claims", "sample": "samples"}


def keys(records: list) -> set[str]:
    return {key for record in records if isinstance(record, dict) for key in record}


def test_the_fixture_uses_only_fields_spinlab_writes(tmp_path: Path) -> None:
    golden = json.loads(GOLDEN.read_text(encoding="utf-8"))
    spec = importlib.util.spec_from_file_location("research_topics_fixture", FIXTURE)
    fixture = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fixture)
    fixture.build(tmp_path, images=False)

    written = {"update": set(golden["update"]), "topic": set(golden["topic"])}
    for name, field in LISTS.items():
        written[name] = keys(golden["update"][field])
    used: dict[str, set[str]] = {name: set() for name in written}
    for path in (tmp_path / "research").glob("*/updates/*/update.json"):
        update = json.loads(path.read_text(encoding="utf-8"))
        used["update"] |= set(update)
        for name, field in LISTS.items():
            used[name] |= keys(update.get(field, []))
    for path in (tmp_path / "research").glob("*/topic.json"):
        used["topic"] |= set(json.loads(path.read_text(encoding="utf-8")))

    assert used["update"] and used["figure"], "the fixture wrote no update with figures"
    unknown = {name: sorted(used[name] - written[name] - OPTIONAL.get(name, set())) for name in written}
    assert not any(unknown.values()), f"fixture fields SpinLab does not write: {unknown}"
