"""Web Library search must answer numeric terms from ONE Growth layer (same rule as the desktop Library)."""
import json
import re
import shutil
import subprocess
import textwrap
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SEARCH_JS = ROOT / "Resources" / "WebLibraryTemplate" / "app-search.js"

pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is required")


def run(cases):
    harness = textwrap.dedent(
        """
        const fs = require("fs"), vm = require("vm");
        const [, jsPath, payload] = process.argv;
        const {library, queries} = JSON.parse(payload);
        const ctx = {state: {library, report: null, filters: {}}, Intl, console};
        vm.createContext(ctx);
        vm.runInContext(fs.readFileSync(jsPath, "utf8") + "\\nthis.match = sampleSearchQueryMatches;", ctx);
        const sample = library.samples[0];
        console.log(JSON.stringify(queries.map((q) => ctx.match(sample, q))));
        """
    )
    out = subprocess.run(["node", "-e", harness, str(SEARCH_JS), json.dumps(cases)], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def layer(order, temp, pressure):
    return {
        "batchId": "PN1", "order": order, "typeLabel": "PLD", "occurredOn": "2026-11-01",
        "participants": [{"uid": "u1"}],
        "parameters": [
            {"label": "Growth Temperature", "display": f"{temp} °C"},
            {"label": "Oxygen Pressure", "display": f"{pressure} mTorr"},
        ],
    }


def sample(**extra):
    base = {"id": "s1", "sampleUID": "u1", "displayName": "PN1 - STO", "batchId": "PN1", "metadata": {}}
    base.update(extra)
    return base


def test_numeric_terms_must_hold_in_one_layer():
    library = {"samples": [sample()], "growth": {"growths": [layer(1, 700, 100), layer(2, 650, 200)]}}
    got = run({"library": library, "queries": ["700c 200mt", "650c 200mt", "700c 100mt", "700c", "200mt"]})
    assert got == [False, True, True, True, True]


def test_adopted_batch_ignores_legacy_numbers():
    legacy = sample(numericDisplay={"温度": "800 °C"}, numericTags={"温度": 800}, metadata={"note": "800c"})
    library = {"samples": [legacy], "growth": {"growths": [layer(1, 700, 100)]}}
    assert run({"library": library, "queries": ["800c", "700c"]}) == [False, True]


def test_batch_without_growth_keeps_legacy_search():
    legacy = sample(numericDisplay={"温度": "800 °C"})
    library = {"samples": [legacy], "growth": {"growths": []}}
    assert run({"library": library, "queries": ["800c"]}) == [True]


def test_sample_page_numbers_come_from_growth_layers():
    """The page of a Sample with Growth layers lists them, never the old numbers for the same conditions."""
    harness = textwrap.dedent(
        """
        const fs = require("fs"), vm = require("vm");
        const [, dir, payload] = process.argv;
        const {growths, samples} = JSON.parse(payload);
        const ctx = {state: {library: {samples, growth: {growths}}, report: null, filters: {}}, Intl, console, isEmptyMetadataValue: (v) => !v};
        vm.createContext(ctx);
        vm.runInContext(fs.readFileSync(dir + "/app-search.js", "utf8") + "\\nthis.entries = sampleNumericEntries; this.old = [...OLD_GROWTH_FIELDS];", ctx);
        console.log(JSON.stringify({entries: ctx.entries(samples[0]), old: ctx.old}));
        """
    )

    def show(growths):
        old = sample(numericDisplay={"温度": "100 °C", "电阻": "5 kΩ"})
        out = subprocess.run(["node", "-e", harness, str(SEARCH_JS.parent), json.dumps({"samples": [old], "growths": growths})],
                             capture_output=True, text=True, check=True)
        return json.loads(out.stdout)

    assert show([])["entries"] == [["温度", "100 °C"], ["电阻", "5 kΩ"]]
    one = show([layer(0, 700, 60)])
    assert one["entries"] == [["Growth Date", "2026-11-01"], ["Growth Temperature", "700 °C"], ["Oxygen Pressure", "60 mTorr"], ["电阻", "5 kΩ"]]
    assert ["Layer 2 · Growth Temperature", "650 °C"] in show([layer(0, 700, 60), layer(1, 650, 60)])["entries"]

    swift = (ROOT / "Sources/SpinLabApp/Library/Growth/GrowthNumericFields.swift").read_text(encoding="utf-8")
    table = swift.split("names:", 1)[1].split("\n    ]", 1)[0]
    assert set(re.findall(r'"([^"\x00-\x7f]+)"', table)) == set(one["old"])
    for page in ("app-notes-report.js", "compare.js"):
        assert "sampleNumericEntries(sample)" in (SEARCH_JS.parent / page).read_text(encoding="utf-8")


def test_compare_shows_tag_units_not_shorthand():
    harness = textwrap.dedent(
        """
        const fs = require("fs"), vm = require("vm");
        const [, dir, payload] = process.argv;
        const ctx = {state: {library: JSON.parse(payload), report: null, filters: {}}, Intl, console, document: {}, registerFeature() {}};
        vm.createContext(ctx);
        const src = ["app-search.js", "compare.js"].map((f) => fs.readFileSync(dir + "/" + f, "utf8")).join("\\n");
        vm.runInContext(src + "\\nthis.val = compareNumericValue; this.dims = COMPARE_DIMENSIONS;", ctx);
        const s = ctx.state.library.samples[0];
        const out = {};
        for (const d of ctx.dims) out[d.key] = [d.label, ctx.val(s, d)?.display ?? null];
        console.log(JSON.stringify(out));
        """
    )
    p = {"unit": "mTorr", "tag": "oxygenPressure", "label": "Oxygen Pressure", "value": 100, "display": "100 mTorr"}
    n = {"unit": "pulses", "tag": "growthPulseCount", "label": "Growth Pulses", "value": 2000, "display": "2000 pulses"}
    g = layer(1, 700, 100)
    g["parameters"] = [dict(p), dict(n)]
    library = {"samples": [sample()], "growth": {"growths": [g], "tags": [
        {"id": "oxygenPressure", "label": "Oxygen Pressure", "unit": "mTorr"},
        {"id": "growthPulseCount", "label": "Growth Pulses", "unit": "pulses"},
        {"id": "frontEnergy", "label": "Front Energy", "unit": "mJ"},
    ]}}
    out = subprocess.run(["node", "-e", harness, str(ROOT / "Resources" / "WebLibraryTemplate"), json.dumps(library)],
                         capture_output=True, text=True, check=True)
    got = json.loads(out.stdout)
    assert got["oxygen"] == ["Oxygen Pressure", "100 mTorr"]
    assert got["thickness"] == ["Growth Pulses", "2,000 pulses"]
    assert "O₂" not in out.stdout and " ps" not in out.stdout and " mT\"" not in out.stdout


def test_compare_defines_no_unit_or_name_of_its_own():
    """Names and units are published Tag data; a changed Tag label/unit flows through, V1 shows the recorded text."""
    src = (ROOT / "Resources" / "WebLibraryTemplate" / "compare.js").read_text()
    for forbidden in ('"mTorr"', '"pulses"', '"mJ"', '"°C"', "Oxygen Pressure", "Growth Pulses", "Growth Temperature"):
        assert forbidden not in src, forbidden


def test_compare_names_come_from_published_tags_without_data_and_energy_is_front_energy_only():
    harness = textwrap.dedent(
        """
        const fs = require("fs"), vm = require("vm");
        const [, dir, payload] = process.argv;
        const ctx = {state: {library: JSON.parse(payload), report: null, filters: {}}, Intl, console, document: {}, registerFeature() {}};
        vm.createContext(ctx);
        const src = ["app-search.js", "compare.js"].map((f) => fs.readFileSync(dir + "/" + f, "utf8")).join("\\n");
        vm.runInContext(src + "\\nthis.val = compareNumericValue; this.dims = COMPARE_DIMENSIONS;", ctx);
        const s = ctx.state.library.samples[0];
        const energy = ctx.dims.find((d) => d.key === "energy");
        console.log(JSON.stringify({labels: ctx.dims.map((d) => d.label), energy: ctx.val(s, energy)?.display ?? null, tags: energy.growthTags}));
        """
    )
    g = layer(1, 700, 100)
    g["parameters"] = [
        {"unit": "mJ", "tag": "laserOutputEnergy", "label": "Laser Output Energy", "value": 252, "display": "252 mJ"},
    ]
    library = {"samples": [sample()], "growth": {"growths": [g], "tags": [
        {"id": "oxygenPressure", "label": "Oxygen Pressure", "unit": "mTorr"},
        {"id": "frontEnergy", "label": "Front Energy", "unit": "mJ"},
    ]}}
    out = subprocess.run(["node", "-e", harness, str(ROOT / "Resources" / "WebLibraryTemplate"), json.dumps(library)],
                         capture_output=True, text=True, check=True)
    got = json.loads(out.stdout)
    assert "Oxygen Pressure" in got["labels"] and "Front Energy" in got["labels"]  # no sample has oxygen data
    assert got["tags"] == ["frontEnergy"]
    assert got["energy"] is None  # a Laser Output Energy value is never compared as Energy
