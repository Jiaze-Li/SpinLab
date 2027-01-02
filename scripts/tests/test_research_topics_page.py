"""Research topic pages of the Web Library (#666 part C): export safety, template wiring and real headless Chrome."""
from __future__ import annotations

import contextlib
import http.server
import json
import os
import shutil
import subprocess
import sys
import threading
from functools import partial
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
TEMPLATE_DIR = ROOT / "Resources" / "WebLibraryTemplate"
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_web_library_page as page_check  # noqa: E402
import export_static_library as exporter  # noqa: E402
import research_topics_fixture as fixture  # noqa: E402
import validate_web_library as validator  # noqa: E402
def _rules_book(directory: Path, treatments: list[dict]) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "library_import_rules.json").write_text(
        json.dumps({"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}}), encoding="utf-8"
    )
    (directory / "sample_identification.json").write_text(
        json.dumps({
            "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
            "substrate": {"treatments": treatments, "materials": [{"displayName": "STO"}], "orientations": [{"displayName": "001"}]},
        }), encoding="utf-8"
    )
    return directory
from test_web_library_publish_guards import _export, _make_library  # noqa: E402

NEW_FILES = ["research-plan.js", "op-crypto.js", "topics.html", "topics.css", "topics-core.js", "topics-claims.js", "topics-screening.js", "topics-figures.js", "combined-figures.js", "topics-harmonics.js", "topics-harmonics.css", "topics.js", "research-link.js", "topics-news.js", "site-nav.js"]

# The marks of what SpinLab calculated and what an AI wrote.
NEW_FILES.append("topics-tools.js")


@pytest.fixture(scope="module")
def rules_book(tmp_path_factory: pytest.TempPathFactory) -> Path:
    path = _rules_book(tmp_path_factory.mktemp("rules_book"), [{"displayName": "o"}])
    os.environ["SPINLAB_RULES_BOOK_DIR"] = str(path)
    yield path
    os.environ.pop("SPINLAB_RULES_BOOK_DIR", None)


@pytest.fixture(scope="module")
def site(tmp_path_factory: pytest.TempPathFactory, rules_book: Path) -> Path:
    """A synthetic Library export plus the synthetic two-week research fixture (and a hostile copy under hostile/)."""
    work = tmp_path_factory.mktemp("research_site")
    library = work / "lib"
    _make_library(library)
    # The shared helper writes Samples without a displayName; the page shows that name, so give each one (synthetic).
    index_path = library / "index" / "library_index.json"
    index = json.loads(index_path.read_text(encoding="utf-8"))
    for entry in index["samples"]:
        entry["displayName"] = entry["id"]
        if entry["id"] == "PN4-a":  # an ID of the older form
            entry["id"] = "PN4||STO|111"
    for batch in index["batches"]:
        batch["sampleKeys"] = ["PN4||STO|111" if key == "PN4-a" else key for key in batch["sampleKeys"]]
    index_path.write_text(json.dumps(index), encoding="utf-8")
    out = work / "public"
    _export(library, out)
    fixture.build(out)
    hostile = out / "hostile"
    hostile.mkdir()
    for name in NEW_FILES:
        shutil.copy(out / name, hostile / name)
    shutil.copy(out / "styles.css", hostile / "styles.css")
    fixture.build_hostile(hostile)
    # A copy whose re-measurement update is damaged: the topic home must name it (images are not needed there).
    partial = out / "partial"
    partial.mkdir()
    for name in NEW_FILES + ["styles.css"]:
        shutil.copy(out / name, partial / name)
    shutil.copytree(out / "research", partial / "research", ignore=shutil.ignore_patterns("*.png"))
    (partial / "research" / fixture.TOPIC_A / "updates" / fixture.UPD_R2 / "update.json").write_text("{broken", encoding="utf-8")
    # Synthetic topics for judgement parity: broken first known ref, missing synthesis, and uncertain/conflict only.
    judgement_cases = out / "judgement_cases"
    judgement_cases.mkdir()
    for name in NEW_FILES + ["styles.css"]:
        shutil.copy(out / name, judgement_cases / name)
    jc_research = judgement_cases / "research"
    jc_research.mkdir()
    case_specs = [
        ("top_missing_first_known", "Missing first known ref", "Does a valid second known claim still show?",
         [{"id": "c2", "state": "supported", "change": "new", "text": "Second known claim is established.",
           "scope": "30 K", "limits": [], "evidence": [], "counterEvidence": []}],
         {"known": [{"updateID": "upd_1", "claimID": "missing_c"}, {"updateID": "upd_1", "claimID": "c2"}],
          "uncertain": [], "conflicts": [], "next": []}),
        ("top_no_synthesis", "No synthesis in newest update", "What happens when synthesis is omitted?", [], None),
        ("top_uncertain_only", "Uncertain and conflicting only", "What happens when nothing is known?",
         [{"id": "u1", "state": "uncertain", "change": "new", "text": "Only uncertain point.",
           "scope": "", "limits": [], "evidence": [], "counterEvidence": []}],
         {"known": [], "uncertain": [{"updateID": "upd_1", "claimID": "u1"}],
          "conflicts": [{"text": "Two runs disagree.", "claims": []}], "next": []}),
    ]
    jc_index = {"schema": "spinlab.research-index/v1", "generatedAt": "2026-12-16T09:00:00Z", "topics": []}
    for tid, title, question, claims, syn in case_specs:
        tdir = jc_research / tid
        udir = tdir / "updates" / "upd_1"
        udir.mkdir(parents=True)
        update = {"schema": "spinlab.research-update/v1", "id": "upd_1", "topicID": tid,
                  "createdAt": "2026-12-16T08:00:00Z", "kind": "newMeasurement", "title": title,
                  "summary": title, "author": {"kind": "agent", "name": "test"}, "appVersion": "7.24.0",
                  "claims": claims, "evidence": [], "figures": [], "coverage": [], "samples": [],
                  "inputs": {"selected": 0, "analyzed": 0, "excluded": 0, "failed": 0, "items": []}}
        if syn is not None:
            update["synthesis"] = syn
        (udir / "update.json").write_text(json.dumps(update, indent=1), encoding="utf-8")
        (tdir / "topic.json").write_text(json.dumps({
            "schema": "spinlab.research-topic/v1", "id": tid, "title": title,
            "question": question, "createdAt": "2026-12-16T08:00:00Z", "updateIDs": ["upd_1"],
        }, indent=1), encoding="utf-8")
        (tdir / "status.json").write_text(json.dumps({
            "schema": "spinlab.research-status/v1", "checkedAt": "2026-12-16T08:00:00Z", "datasets": {},
        }, indent=1), encoding="utf-8")
        jc_index["topics"].append({"id": tid, "title": title, "question": question, "updates": ["upd_1"]})
    (jc_research / "index.json").write_text(json.dumps(jc_index, indent=1), encoding="utf-8")
    # The same topic with published screening results; a copy, so the other tests keep counting the updates of topic A.
    screened = out / "screening"
    screened.mkdir()
    for name in NEW_FILES + ["styles.css"]:
        shutil.copy(out / name, screened / name)
    shutil.copytree(out / "research", screened / "research")
    fixture.build_screening(screened)
    fixture.build_results(screened)
    _harmonic_case(out)
    _two_sample_case(out, "harmonics-before", recorded=False)
    _two_sample_case(out, "harmonics-two", recorded=True)
    return out


def _harmonic_case(site: Path) -> None:
    """An independent sealed-sidecar shape. Use separate copies so old update tests still exercise v1."""
    case = site / "harmonics"
    case.mkdir()
    for name in NEW_FILES + ["styles.css"]:
        shutil.copy(site / name, case / name)
    topic = case / "research" / fixture.TOPIC_A
    shutil.copytree(site / "research" / fixture.TOPIC_A, topic)
    folder = topic / "updates" / fixture.UPD_A1
    update = json.loads((folder / "update.json").read_text())
    base = next(f for f in update["figures"] if f["view"] == "processed")
    update["samples"] = [s for s in update["samples"] if s["uid"] == base["sampleUID"]]
    update["coverage"], update["figures"] = [], []
    for temp in (30, 70, 90):
        devices = ["0deg", "30deg", "60deg"] if temp != 30 else ["0deg", "30deg"]
        for harmonic in (1, 2, 3):
            fid = f"fig_{temp}_{harmonic}"
            refs = [{"id": f"dst_{temp}_{i}", "revision": 1} for i in range(len(devices))]
            # Real means differ in the last digits between harmonics and temperatures; they stay one row and one series.
            conditions = dict(base["conditions"], currentRmsA=0.002 * (1 + harmonic * 1e-6), frequencyHz=317.3 + temp * 1e-13)
            f = dict(base, id=fid, temperatureK=temp + (harmonic - 2) * 0.003, conditions=conditions, devices=devices, harmonic=harmonic, datasets=refs,
                     device=None, referenceDevice=None, data=f"figures/{fid}.json", featured=True,
                     origin={"source": "spinlab", "parameters": {"harmonicReport": "v1"}})
            update["figures"].append(f)
            update["coverage"].append(dict(sampleUID=f["sampleUID"], temperatureK=temp, harmonic=harmonic,  # one value per temperature
                                           devices=devices, state="drawn", figures=[fid]))
            traces = [dict(device=device, datasetID=ref["id"], revision=1, fieldT=[1, 0, -1, 0, 1],
                           volts=[value * (1 + i) * 1e-6 for value in [1, 1, -1, -1, 1]])
                      for i, (device, ref) in enumerate(zip(devices, refs))]
            pairs = [dict(devices=[devices[0], d], passes=i != 2 or temp != 70, correlation=-0.98, mismatch=0.082,
                          deltaVolts=i * 1e-6) for i, d in enumerate(devices[1:], 1)]
            if temp == 90 and harmonic == 3:  # The 1ω check passes, but 3ω has no comparison and no signal of one device.
                traces, pairs = traces[:2], []
            report = dict(schema="spinlab.harmonic-report/v1", component="Y" if harmonic == 2 else "X",
                          traces=traces, pairs=pairs)
            if harmonic == 2 and temp == 30:
                report["component"] = "X"  # A mismatched channel must not appear as Y.
            sidecar = dict(schema="spinlab.figure-data/v1", figureID=fid, kind="loopOverlay",
                           view="processed", harmonicReport=report)
            (folder / f["data"]).write_text(json.dumps(sidecar))
            if temp == 90 and harmonic == 2:  # A second figure of the same conditions: neither may be picked.
                twin = dict(f, id=fid + "_twin", data=f"figures/{fid}_twin.json")
                update["figures"].append(twin)
                (folder / twin["data"]).write_text(json.dumps(dict(sidecar, figureID=twin["id"])))
    update["figures"].append(dict(f, id="fig_10_3", temperatureK=10, devices=["0deg"], datasets=[], data="figures/fig_10_3.json"))
    (folder / "update.json").write_text(json.dumps(update))


def _two_sample_case(site: Path, name: str, recorded: bool) -> None:
    """Sample A measured 1ω at 70.02 K and 3ω at 69.98 K, Sample B at 69.50 K. `recorded` is a report that carries Workbench's
    conditions and screening limits; without it the report is one saved before Workbench recorded them."""
    case = site / name
    shutil.copytree(site / "harmonics", case)
    folder = case / "research" / fixture.TOPIC_A / "updates" / fixture.UPD_A1
    update = json.loads((folder / "update.json").read_text())
    base = update["figures"][0]
    a = update["samples"][0]
    b = dict(a, uid="smp_other", name="Other sample", batch="OTHER")
    update["samples"], update["figures"], update["coverage"] = [a, b], [], []
    for sample, temperatures, condition in ((a, {1: 70.02, 3: 69.98}, 70.0), (b, {1: 69.5, 3: 69.5}, 69.5)):
        for harmonic, temperature in temperatures.items():
            fid = f"fig_{sample['batch'].lower().replace(' ', '')}_{harmonic}"
            devices = ["0deg", "30deg"]
            refs = [{"id": f"dst_{fid}_{d}", "revision": 1} for d in devices]
            f = dict(base, id=fid, sampleUID=sample["uid"], temperatureK=temperature, harmonic=harmonic, devices=devices,
                     datasets=refs, data=f"figures/{fid}.json")
            if recorded:
                f["conditions"] = dict(f["conditions"], group=dict(temperatureK=condition, columnTemperatureK=69.75, currentRmsA=0.002, frequencyHz=317.3))
            update["figures"].append(f)
            update["coverage"].append(dict(sampleUID=sample["uid"], temperatureK=condition, harmonic=harmonic, devices=devices,
                                           state="drawn", figures=[fid]))
            traces = [dict(device=d, datasetID=ref["id"], revision=1, fieldT=[1, 0, -1, 0, 1], volts=[1e-6, 1e-6, -1e-6, -1e-6, 1e-6])
                      for d, ref in zip(devices, refs)]
            pair = dict(devices=devices, passes=True, correlation=0.999, mismatch=0.01) if harmonic == 1 else dict(devices=devices, deltaVolts=1.5e-6)
            report = dict(schema="spinlab.harmonic-report/v1", component="X", traces=traces, pairs=[pair])
            if recorded and harmonic == 1:  # Not today's limits: the page shows the ones the report was made with.
                report["screening"] = dict(minimumCorrelation=0.98, maximumMismatch=0.04)
            (folder / f["data"]).write_text(json.dumps(dict(schema="spinlab.figure-data/v1", figureID=fid, kind="loopOverlay",
                                                            view="processed", harmonicReport=report)))
    (folder / "update.json").write_text(json.dumps(update))


def test_new_pages_are_template_files_and_in_the_service_worker_shell() -> None:
    assert set(NEW_FILES) <= set(exporter.WEB_TEMPLATE_FILES)
    assert set(NEW_FILES) <= set(validator.WEB_TEMPLATE_FILES)
    shell = (TEMPLATE_DIR / "sw.js").read_text(encoding="utf-8")
    for name in NEW_FILES:
        if name != "research-link.js":
            assert f"./{name}" in shell, name
    for name in ("topics-core.js", "topics-claims.js", "topics-screening.js", "topics-figures.js", "combined-figures.js", "topics-harmonics.js", "topics-harmonics.css", "topics.js", "topics.css"):
        assert f"./{name}?v=__ASSET_VERSION__" in shell
    assert "./topics-tools.js?v=__ASSET_VERSION__" in shell


def test_export_validates_and_versions_the_topics_page(site: Path) -> None:
    errors = validator.validate_output_directory(site, False)
    assert errors == []
    text = (site / "topics.html").read_text(encoding="utf-8")
    assert "__ASSET_VERSION__" not in text and "?v=" in text
    assert "./site-nav.js" in (site / "index.html").read_text(encoding="utf-8")
    assert "./topics.html" in (site / "site-nav.js").read_text(encoding="utf-8")


def test_full_export_never_deletes_or_rewrites_research(tmp_path: Path, rules_book: Path) -> None:
    library = tmp_path / "lib"
    _make_library(library)
    out = tmp_path / "public"
    _export(library, out)
    fixture.build(out, images=False)
    before = {p.relative_to(out).as_posix(): p.read_bytes() for p in (out / "research").rglob("*") if p.is_file()}
    assert before
    _export(library, out)
    _export(library, out)
    after = {p.relative_to(out).as_posix(): p.read_bytes() for p in (out / "research").rglob("*") if p.is_file()}
    assert after == before
    assert validator.validate_output_directory(out, False) == []


def test_validator_flags_a_hand_edited_topics_page(site: Path, tmp_path: Path) -> None:
    copy = tmp_path / "copy"
    shutil.copytree(site, copy)
    (copy / "topics.js").write_text((copy / "topics.js").read_text(encoding="utf-8") + "\n// edited\n", encoding="utf-8")
    assert any("edited directly" in e for e in validator.validate_output_directory(copy, False))


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_the_online_check_reads_a_screening_result_as_published(site: Path, tmp_path: Path) -> None:
    """Its page opens with the researcher's question. The check looked for the update's title only, so it called every
    published screening result notReadable."""
    import publish_research_topics as publish

    folder = tmp_path / "site"
    shutil.copytree(site / "screening", folder)
    shutil.copy(site / "mobile-store.js", folder)
    update = (folder / "research" / fixture.TOPIC_A / "updates" / fixture.UPD_S2 / "update.json").read_bytes()
    assert json.loads(update)["title"] != fixture.SCREENING_QUESTION
    with _serve(folder) as url:
        status, reason, checks, _ = publish.verify_page_readable(url, fixture.TOPIC_A, fixture.UPD_S2, update, 1, 0.5)
        assert status == "readable", (reason, checks)
        other = json.loads(update)
        other["title"] = other["summary"] = other["screening"]["question"] = "Another result"
        status, reason, _, _ = publish.verify_page_readable(url, fixture.TOPIC_A, fixture.UPD_S2, json.dumps(other).encode(), 1, 0.5)
        assert status == "notReadable" and "expected update text" in reason


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_the_online_check_reads_a_tool_result_added_alone(site: Path, tmp_path: Path) -> None:
    import publish_research_topics as publish

    folder = tmp_path / "site"
    shutil.copytree(site / "screening", folder)
    shutil.copy(site / "mobile-store.js", folder)
    update = (folder / "research" / fixture.TOPIC_A / "updates" / fixture.UPD_R1 / "update.json").read_bytes()
    with _serve(folder) as url:
        status, reason, checks, _ = publish.verify_page_readable(url, fixture.TOPIC_A, fixture.UPD_R1, update, 1, 0.5)
    assert status == "readable", (reason, checks)


@contextlib.contextmanager
def _serve(folder: Path):
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args: object) -> None:
            pass

    class QuietServer(http.server.ThreadingHTTPServer):
        # Chrome opens 6+ concurrent connections for CSS/JS/data; default backlog (5) drops them.
        request_queue_size = 64
        daemon_threads = True

    server = QuietServer(("127.0.0.1", 0), partial(Quiet, directory=str(folder)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_port}"
    finally:
        server.shutdown()
        server.server_close()


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_page_check_loads_topics_page_and_shows_plain_empty_state(site: Path, tmp_path: Path) -> None:
    empty = tmp_path / "empty"
    shutil.copytree(site, empty, ignore=shutil.ignore_patterns("research", "hostile"))
    result = subprocess.run([sys.executable, str(SCRIPTS / "check_web_library_page.py"), "--output-dir", str(empty)],
                            capture_output=True, text=True)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "topics page: empty" in result.stdout
    with_research = subprocess.run([sys.executable, str(SCRIPTS / "check_web_library_page.py"), "--output-dir", str(site)],
                                   capture_output=True, text=True)
    assert with_research.returncode == 0, with_research.stdout + with_research.stderr
    assert "topics page: ready" in with_research.stdout


def test_page_check_rejects_a_stuck_topics_page() -> None:
    assert page_check.evaluate_topics_dom('<main id="topics-root" data-state="loading">') != []
    assert page_check.evaluate_topics_dom('<main id="topics-root" data-state="error"><div class="rs-error">x</div>') != []
    assert page_check.evaluate_topics_dom("<html></html>") != []
    assert page_check.evaluate_topics_dom('<main id="topics-root" data-state="empty">') == []


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_research_pages_in_real_chrome_at_phone_and_computer_size(site: Path, tmp_path: Path) -> None:
    captures = Path(os.environ.get("SPINLAB_RESEARCH_CAPTURES", tmp_path / "captures"))
    # One browser per screen size: a page that is still navigating when the next size starts made the run flaky.
    for size in ("phone", "desktop"):
        result = subprocess.run(["node", str(SCRIPTS / "tests" / "research_topics_browser.mjs"), str(site), str(captures)],
                                capture_output=True, text=True, timeout=400, env={**os.environ, "RESEARCH_SIZE": size})
        assert result.returncode == 0, result.stdout + result.stderr
        assert f"RESEARCH_TOPICS_PASS {size}: ok" in result.stdout
    assert json.loads((site / "research" / "index.json").read_text(encoding="utf-8"))["topics"]
