"""Stage 8: verifies Layer 1 (Library, Overview, Compare, New Data News) works identically when Layer 2 (Research) is absent."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from library_fixture import initialize_library

ROOT = Path(__file__).resolve().parents[2]
TEMPLATE_DIR = ROOT / "Resources" / "WebLibraryTemplate"
EXPORT_SCRIPT = ROOT / "scripts" / "export_static_library.py"
sys.path.insert(0, str(ROOT / "scripts"))
import check_web_library_page as page_check  # noqa: E402


def _rules_book(directory: Path, treatments: list[dict]) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    _write_json(directory / "library_import_rules.json", {"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}})
    _write_json(directory / "sample_identification.json", {
        "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
        "substrate": {"treatments": treatments, "materials": [{"displayName": "STO"}], "orientations": [{"displayName": "001"}]},
    })
    return directory


def _write_json(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def _png() -> bytes:
    return b"\x89PNG\r\n\x1a\n" + b"layer1-independence-fixture"


def _make_v2_library(tmp_path: Path) -> Path:
    lib = tmp_path / "lib"
    uid = "smp_11111111111141118111111111111111"
    initialize_library(lib)
    _write_json(lib / "_spinlab" / "library_identity.json", {"schemaVersion": 1, "libraryId": "lib-test-1"})
    _write_json(lib / "index" / "result_definitions.json", {"version": 1, "definitions": []})
    _write_json(
        lib / "records" / "samples" / uid / "sample.json",
        {
            "id": "S1",
            "sampleUID": uid,
            "batchId": "PN1",
            "displayName": "PN1-STO",
            "substrateDisplay": "STO(001)",
            "results": {},
        },
    )
    _write_json(
        lib / "index" / "library_index.json",
        {
            "version": 2,
            "batches": [{"id": "PN1", "displayName": "PN1"}],
            "samples": [{"id": "S1", "sampleUID": uid, "batchId": "PN1", "displayName": "PN1-STO", "substrateDisplay": "STO(001)"}],
        },
    )
    png = _png()
    sha = hashlib.sha256(png).hexdigest()
    img_path = lib / "_spinlab" / "raw_plots" / "images" / uid / "src_1" / "1-1-x.png"
    img_path.parent.mkdir(parents=True, exist_ok=True)
    img_path.write_bytes(png)
    _write_json(
        lib / "_spinlab" / "raw_plots" / "index" / uid / "src_1.json",
        {
            "schema": "spinlab.raw-plots/v1",
            "sourceID": "src_1",
            "sampleUID": uid,
            "sampleName": "PN1-STO",
            "fileName": "3w_0deg_10K.lvm",
            "workflowID": "3w",
            "method": "AHE",
            "device": "0deg",
            "temperatureK": 10.0,
            "measuredAt": "2026-12-26T12:00:00Z",
            "inputs": [],
            "fingerprint": "fp1",
            "plots": [
                {
                    "id": "1-1-x",
                    "image": "1-1-x.png",
                    "signal": "3ω X",
                    "harmonic": 3,
                    "component": "x",
                    "xQuantity": "field",
                    "segment": 1,
                    "segments": 1,
                    "temperatureK": 10.0,
                    "currentMA": 1.0,
                    "frequencyHz": 13.7,
                    "points": 2,
                    "loop": {"height": 1.25, "unit": "Ω", "ratio": 5.0, "centre": 0.0, "hcT": 0.1},
                    "origins": {"harmonic": "file", "temperature": "file", "current": "file", "frequency": "file"},
                    "review": [],
                    "bytes": len(png),
                    "sha256": sha,
                }
            ],
            "notDrawn": [],
        },
    )
    _write_json(
        lib / "_spinlab" / "raw_plots" / "curves" / uid / "src_1.json",
        {
            "schema": "spinlab.raw-plot-curves/v1",
            "sourceID": "src_1",
            "sampleUID": uid,
            "curves": [{"id": "1-1-x", "x": [-1.0, 1.0], "y": [-0.625, 0.625]}],
        },
    )
    _write_json(
        lib / "_spinlab" / "raw_plots" / "groups" / f"{uid}.json",
        {
            "schema": "spinlab.raw-plots-groups/v1",
            "sampleUID": uid,
            "methodVersion": 6,
            "sourceFingerprints": {"src_1": "fp1"},
            "groups": [
                {
                    "groupID": "g_0",
                    "excitationGroupID": "ex_0",
                    "temperatureK": 10.0,
                    "currentMA": 1.0,
                    "frequencyHz": 13.7,
                    "plotIDs": ["src_1/1-1-x"],
                    "harmonics": {"3": {"harmonic": 3, "unit": "Ω", "spread": None}},
                }
            ],
            "unplaced": [],
        },
    )
    return lib


def _make_rules_dir(tmp_path: Path) -> Path:
    rules = tmp_path / "rules"
    rules.mkdir(parents=True, exist_ok=True)
    return _rules_book(rules, [{"displayName": "o"}])


def _run_export(lib: Path, out: Path, rules: Path) -> None:
    index = json.loads((lib / "index" / "library_index.json").read_text(encoding="utf-8"))
    uid = index["samples"][0]["sampleUID"]
    _write_json(out / "data" / "library.json", {
        "schemaVersion": 1, "layoutVersion": 2, "libraryId": "lib-test-1", "exportedAt": None,
        "publishVersion": "pub_l1", "resultCatalog": {"version": 1, "definitions": []},
        "sourceSummary": {"sourceRootName": lib.name, "libraryId": "lib-test-1", "exportedAt": None, "publishVersion": "pub_l1",
                          "indexVersion": 2, "batchCount": len(index["batches"]), "sampleCount": len(index["samples"]),
                          "chartCount": 0, "chartBytes": 0, "metadataColumnOrder": []},
        "batches": index["batches"], "samples": [{**index["samples"][0], "rawPlotCount": 1}],
        "filters": {"batchIds": ["PN1"], "sheetNames": [], "substrates": ["STO(001)"],
                    "numericTagNames": [], "metadataKeys": [], "assetGroups": []},
    })
    _write_json(out / "data" / "news.json", {
        "schema": "spinlab.news/v1", "generatedAt": "2026-12-26T12:00:00Z",
        "items": [{"id": f"newdata/{uid}/2026-12-26", "category": "new-data", "createdAt": "2026-12-26T12:00:00Z",
                   "message": "PN1-STO added 0° harmonic loops at 10 K.", "samples": [{"uid": uid, "id": "S1", "name": "PN1-STO"}]}],
    })
    _write_json(out / "data" / "export_report.json", {
        "exportedAt": "2026-12-26T12:00:00Z", "forced": False,
        "thresholds": {"chartBytesWarn": 209715200, "chartBytesFail": 524288000,
                       "imageBytesWarn": 5242880, "imageBytesFail": 20971520,
                       "imageCountWarn": 2000, "imageCountFail": 5000},
        "assetStats": {"chartCount": 0, "chartBytes": 0, "largestChartKey": None, "largestChartBytes": 0, "sampleKeys": [], "assets": []},
        "warnings": [], "errors": [],
    })
    _write_json(out / "raw-plots" / "overview.json", {"schema": "spinlab.raw-plot-overview/v1", "libraryId": "lib-test-1", "samples": [
        {
            "uid": uid, "id": "S1", "name": "PN1-STO", "batch": "PN1",
            "loops": [{
                "id": "src_1/1-1-x", "harmonic": 3, "component": "x", "device": "0deg",
                "temperatureK": 10.0, "currentMA": 1.0, "frequencyHz": 13.7,
                "deltaR": 1.25, "unit": "Ω", "ratio": 5.0, "centre": 0.0, "hcT": 0.1,
                "measuredAt": "2026-12-26T12:00:00Z", "file": "3w_0deg_10K.lvm",
                "review": [], "origins": {}, "test": "AHE",
                "conditionGroupID": "g_0", "excitationGroupID": "ex_0",
            }],
            "series": [], "tests": {"AHE": 1}, "newest": "2026-12-26T12:00:00Z", "stamp": "abc123",
            "conditionGroups": [{
                "groupID": "g_0", "excitationGroupID": "ex_0",
                "temperatureK": 10.0, "currentMA": 1.0, "frequencyHz": 13.7,
                "harmonics": {"3": {"harmonic": 3, "unit": "Ω", "spread": None}},
            }],
        }
    ]})
    _write_json(out / "raw-plots" / "curves" / f"{uid}.json", {
        "schema": "spinlab.raw-plot-curves/v1", "sampleUID": uid,
        "curves": {"src_1/1-1-x": {"x": [-1.0, 1.0], "y": [-0.625, 0.625]}},
    })
    _write_json(out / "raw-plots" / "samples" / f"{uid}.json", {"schema": "spinlab.raw-plots-web/v1", "sampleUID": uid, "plots": []})
    res = subprocess.run(
        [sys.executable, str(EXPORT_SCRIPT), "--output-dir", str(out), "--template-dir", str(TEMPLATE_DIR)],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, res.stdout + res.stderr


def test_layer1_outputs_identical_with_and_without_layer2(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    rules = _make_rules_dir(tmp_path)

    out_with_l2 = tmp_path / "public_with_l2"
    _write_json(
        out_with_l2 / "research" / "index.json",
        {"schema": "spinlab.research-index/v1", "topics": [{"id": "t1", "title": "Topic 1", "question": "Q?", "updates": []}]},
    )
    _run_export(lib, out_with_l2, rules)

    out_no_l2 = tmp_path / "public_no_l2"
    _run_export(lib, out_no_l2, rules)
    (out_no_l2 / "topics.html").unlink(missing_ok=True)
    assert not (out_no_l2 / "research").exists()

    lib_with = json.loads((out_with_l2 / "data" / "library.json").read_text(encoding="utf-8"))
    lib_without = json.loads((out_no_l2 / "data" / "library.json").read_text(encoding="utf-8"))
    for d in (lib_with, lib_without):
        d.pop("exportedAt", None)
        if "sourceSummary" in d:
            d["sourceSummary"].pop("exportedAt", None)
    assert lib_with == lib_without

    assert (out_with_l2 / "raw-plots" / "overview.json").read_text(encoding="utf-8") == (out_no_l2 / "raw-plots" / "overview.json").read_text(encoding="utf-8")
    for rel in ["raw-plots/curves", "raw-plots/samples"]:
        with_files = sorted(p.relative_to(out_with_l2) for p in (out_with_l2 / rel).rglob("*.json"))
        without_files = sorted(p.relative_to(out_no_l2) for p in (out_no_l2 / rel).rglob("*.json"))
        assert with_files == without_files and with_files
        for f in with_files:
            assert (out_with_l2 / f).read_text(encoding="utf-8") == (out_no_l2 / f).read_text(encoding="utf-8")

    news_with = json.loads((out_with_l2 / "data" / "news.json").read_text(encoding="utf-8"))
    news_without = json.loads((out_no_l2 / "data" / "news.json").read_text(encoding="utf-8"))
    assert [it for it in news_with["items"] if it["category"] == "new-data"] == [
        it for it in news_without["items"] if it["category"] == "new-data"
    ]


def test_index_html_checks_news_availability_before_redirect() -> None:
    html = (TEMPLATE_DIR / "index.html").read_text(encoding="utf-8")
    assert 'fetch("./news.html", { method: "HEAD" })' in html
    assert 'if (r.ok) location.replace("./news.html")' in html
    assert "./site-nav.js" in html
    site_nav = (TEMPLATE_DIR / "site-nav.js").read_text(encoding="utf-8")
    assert '"./news.html"' in site_nav
    assert '"./topics.html?view=research"' in site_nav


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_layer1_standalone_in_real_chrome_without_topics_or_research(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    rules = _make_rules_dir(tmp_path)
    out = tmp_path / "public_standalone"
    _run_export(lib, out, rules)
    (out / "topics.html").unlink(missing_ok=True)
    shutil.rmtree(out / "research", ignore_errors=True)
    assert not (out / "topics.html").exists()
    assert not (out / "research").exists()
    result = subprocess.run(
        [shutil.which("node"), str(ROOT / "scripts" / "tests" / "layer1_standalone_browser.mjs"), str(out)],
        capture_output=True,
        text=True,
        timeout=180,
        env={**os.environ, "SPINLAB_CHROME": page_check.find_chrome()},
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.count("ok   ") >= 5


def test_research_link_noop_when_research_absent() -> None:
    script = r"""
const fs = require('node:fs');
const vm = require('node:vm');
const code = fs.readFileSync(process.argv[1], 'utf8');

function runWith(researchObj) {
  let registered = null;
  const ctx = {
    window: researchObj ? { Research: researchObj } : {},
    document: { querySelectorAll: () => [] },
    escapeHtml: (s) => String(s),
    queueMicrotask: () => {},
    registerFeature: (f) => { registered = f; },
  };
  vm.runInNewContext(code, ctx);
  return registered.renderMetadataPanel(() => '<base/>', { id: 'S1', displayName: 'S1' });
}

const withoutL2 = runWith(null);
if (withoutL2 !== '<base/>') throw new Error('expected bare base without Research, got: ' + withoutL2);
const withL2 = runWith({ store: { index: async () => ({ status: 'missing' }) }, safeId: () => true });
if (!withL2.includes('data-research-for="S1"')) throw new Error('expected Research section when Research is loaded, got: ' + withL2);
"""
    res = subprocess.run(["node", "-e", script, str(TEMPLATE_DIR / "research-link.js")], capture_output=True, text=True)
    assert res.returncode == 0, res.stdout + res.stderr


def test_news_renders_new_data_when_research_index_missing() -> None:
    script = r"""
const fs = require('node:fs');
const vm = require('node:vm');
const code = fs.readFileSync(process.argv[1], 'utf8');

(async () => {
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const R = {
    esc,
    params: () => new URLSearchParams(''),
    isPublished: () => true,
    libraryHref: (id) => './index.html?view=library&sample=' + encodeURIComponent(id),
    href: (patch) => './topics.html',
    store: {
      news: async () => ({
        status: 'ok',
        data: { items: [{ id: 'newdata/smp_1/2026-12-26', category: 'new-data', createdAt: '2026-12-26T12:00:00Z', message: 'S1 added 0° harmonic loops at 10 K.', samples: [{ uid: 'smp_1', id: 'S1', name: 'S1' }] }] },
      }),
      index: async () => ({ status: 'missing' }),
    },
  };
  const root = { innerHTML: '', querySelectorAll: () => [], querySelector: () => null };
  let finalState = null;
  const ctx = { window: { Research: R }, location: { search: '' }, localStorage: { getItem: () => null, setItem: () => {} }, URLSearchParams, Date, Set, Map, Number, String, Array, Math, JSON };
  vm.runInNewContext(code, ctx);
  await R.renderNews({
    root,
    state: (s) => { finalState = s; },
    alertBox: (m) => '<alert>' + m + '</alert>',
    setTitle: () => {},
    rerender: () => {},
  });
  if (finalState !== 'ready') throw new Error('expected ready, got: ' + finalState);
  if (!root.innerHTML.includes('S1 added 0° harmonic loops at 10 K.')) throw new Error('missing new-data item');
  if (root.innerHTML.includes('<alert>')) throw new Error('unexpected error banner when research/index.json is missing');
})().catch((e) => { console.error(e); process.exit(1); });
"""
    res = subprocess.run(["node", "-e", script, str(TEMPLATE_DIR / "topics-news.js")], capture_output=True, text=True)
    assert res.returncode == 0, res.stdout + res.stderr
