"""Publish script, template guard, asset-version and real-page checks (all on temporary fixtures; nothing is pushed anywhere real)."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from library_fixture import initialize_library

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
TEMPLATE_DIR = ROOT / "Resources" / "WebLibraryTemplate"
sys.path.insert(0, str(SCRIPTS))

import check_web_library_changes as change_check  # noqa: E402
import check_web_library_page as page_check  # noqa: E402
import export_static_library as exporter  # noqa: E402
import validate_web_library as validator  # noqa: E402

def _rules_book(directory: Path, treatments: list[dict]) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    _write_json(directory / "library_import_rules.json", {"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}})
    _write_json(directory / "sample_identification.json", {
        "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
        "substrate": {"treatments": treatments, "materials": [{"displayName": "STO"}], "orientations": [{"displayName": "001"}]},
    })
    return directory


def _seed_exported_data(library: Path, out: Path) -> None:
    index = json.loads((library / "index" / "library_index.json").read_text(encoding="utf-8"))
    samples = index.get("samples", [])
    batches = index.get("batches", [])
    _write_json(out / "data" / "library.json", {
        "schemaVersion": 1, "layoutVersion": 2, "libraryId": "lib-fixture", "exportedAt": None,
        "publishVersion": "pub_fixture", "resultCatalog": {"version": 1, "definitions": []},
        "sourceSummary": {
            "sourceRootName": library.name, "libraryId": "lib-fixture", "exportedAt": None,
            "publishVersion": "pub_fixture", "indexVersion": index.get("version", 2),
            "indexCreatedAt": index.get("createdAt"), "indexUpdatedAt": index.get("updatedAt"),
            "batchCount": len(batches), "sampleCount": len(samples), "chartCount": 0, "chartBytes": 0,
            "metadataColumnOrder": index.get("metadataColumnOrder", []),
        },
        "batches": batches, "samples": samples,
        "filters": {"batchIds": [b["id"] for b in batches], "sheetNames": [], "substrates": [],
                    "numericTagNames": [], "metadataKeys": [], "assetGroups": []},
    })
    _write_json(out / "data" / "news.json", {"schema": "spinlab.news/v1", "generatedAt": "2026-01-01T00:00:00Z", "items": []})
    schema = json.loads((ROOT / "Sources" / "SpinLabApp" / "config" / "new_sample_form_schema.json").read_text(encoding="utf-8"))
    _write_json(out / "data" / "new_sample_form.json", {
        "version": 1,
        "required": schema["required"],
        "numberFields": schema["numberFields"],
        "rheedFields": schema["rheedFields"],
        "batchPrefixes": ["PN"], "labs": ["LabA"], "growthMaterials": ["SRO"],
        "substrate": {"treatments": ["o"], "defaultTreatment": "o", "materials": ["STO"], "orientations": ["001"]},
        "libraryId": "lib-fixture", "publishVersion": "pub_fixture",
    })
    _write_json(out / "data" / "export_report.json", {
        "exportedAt": "2026-01-01T00:00:00Z", "forced": False,
        "thresholds": {"chartBytesWarn": 209715200, "chartBytesFail": 524288000,
                       "imageBytesWarn": 5242880, "imageBytesFail": 20971520,
                       "imageCountWarn": 2000, "imageCountFail": 5000},
        "assetStats": {"chartCount": 0, "chartBytes": 0, "largestChartKey": None, "largestChartBytes": 0, "sampleKeys": [], "assets": []},
        "warnings": [], "errors": [],
    })


@pytest.fixture(autouse=True)
def _fixture_rules_book(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Every export here reads a fixture Rules Book and an isolated publish work dir, never real user folders."""
    rules_book = _rules_book(tmp_path_factory.mktemp("rules_book"), [{"displayName": "o"}])
    monkeypatch.setenv("SPINLAB_RULES_BOOK_DIR", str(rules_book))
    monkeypatch.setenv("SPINLAB_PUBLISH_WORK_DIR", str(tmp_path_factory.mktemp("publish_work")))
    return rules_book


def _write_json(path: Path, payload: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _make_library(root: Path) -> None:
    initialize_library(root)
    ids = [f"PN{n}-a" for n in range(1, 5)] + [f"LNO{n}-a" for n in range(1, 3)]
    _write_json(
        root / "index" / "library_index.json",
        {
            "version": 1,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-01-01T00:00:00Z",
            "batches": [{"id": i.split("-")[0], "displayName": i.split("-")[0], "sampleKeys": [i]} for i in ids],
            "samples": [{"id": i, "batchId": i.split("-")[0]} for i in ids],
            "metadataColumnOrder": [],
        },
    )


def _export(library: Path, out: Path) -> None:
    _seed_exported_data(library, out)
    subprocess.run(
        [sys.executable, str(SCRIPTS / "export_static_library.py"), "--output-dir", str(out),
         "--template-dir", str(TEMPLATE_DIR)],
        check=True, capture_output=True, text=True,
    )


def _git(*args: str, cwd: Path) -> str:
    env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True, env=env).stdout


# --- no runtime function overrides (AC-09) ---------------------------------------------------------

def test_shipped_templates_have_no_runtime_overrides() -> None:
    sources = {p.name: p.read_text(encoding="utf-8") for p in TEMPLATE_DIR.glob("*.js")}
    assert validator.find_runtime_overrides(sources) == []


def test_guard_flags_a_function_replaced_by_another_file() -> None:
    sources = {
        "app.js": "function renderSampleList() {}\nfunction other() {}\n",
        "feature.js": "const base = renderSampleList;\nrenderSampleList = function wrapped() { base(); };\n",
    }
    problems = validator.find_runtime_overrides(sources)
    assert len(problems) == 1 and "feature.js:2" in problems[0] and "renderSampleList" in problems[0]


def test_guard_flags_a_reassignment_inside_the_declaring_file() -> None:
    problems = validator.find_runtime_overrides({"app.js": "function a() {}\na = function () {};\n"})
    assert len(problems) == 1


def test_guard_ignores_comparisons_and_unrelated_assignments() -> None:
    sources = {"app.js": "function a() {}\nlet b = 1;\nif (a == b) {}\nconst c = a;\n"}
    assert validator.find_runtime_overrides(sources) == []


def test_validator_reports_override_in_exported_output(tmp_path: Path) -> None:
    out = tmp_path / "out"
    out.mkdir()
    (out / "app.js").write_text("function render() {}\n", encoding="utf-8")
    (out / "x.js").write_text("render = function () {};\n", encoding="utf-8")
    errors: list[str] = []
    validator.validate_no_runtime_function_overrides(out, errors)
    assert len(errors) == 1


def test_removed_compare_scripts_are_not_shipped_and_are_cleaned_up(tmp_path: Path) -> None:
    for retired in ("compare-overview.js", "compare-scope.js", "compare.js", "compare.css", "compare-overview.css"):
        assert retired not in exporter.WEB_TEMPLATE_FILES
    out = tmp_path / "public"
    out.mkdir()
    for retired in ("compare-scope.js", "compare.js", "compare.css", "compare-overview.css"):
        (out / retired).write_text("old", encoding="utf-8")
    exporter.clean_generated_output(out)
    for retired in ("compare-scope.js", "compare.js", "compare.css", "compare-overview.css"):
        assert not (out / retired).exists()


# --- asset versions and cache (AC-11) --------------------------------------------------------------

def test_export_versions_assets_and_sets_no_cache(tmp_path: Path) -> None:
    library = tmp_path / "lib"
    _make_library(library)
    out = tmp_path / "out"
    _export(library, out)
    errors: list[str] = []
    validator.validate_asset_versioning(out, errors)
    assert errors == []
    for page in ("index.html", "new-sample.html"):
        text = (out / page).read_text(encoding="utf-8")
        assert "__ASSET_VERSION__" not in text
        assert "?v=" in text
    assert "Cache-Control: no-cache" in (out / "_headers").read_text(encoding="utf-8")


def test_asset_version_is_stable_and_changes_with_content(tmp_path: Path) -> None:
    copy = tmp_path / "template"
    shutil.copytree(TEMPLATE_DIR, copy)
    first = exporter.web_asset_version(copy)
    assert exporter.web_asset_version(copy) == first
    (copy / "app.js").write_text((copy / "app.js").read_text(encoding="utf-8") + "\n// changed\n", encoding="utf-8")
    assert exporter.web_asset_version(copy) != first


def test_asset_check_flags_unversioned_scripts_placeholder_and_missing_headers(tmp_path: Path) -> None:
    out = tmp_path / "out"
    out.mkdir()
    (out / "index.html").write_text(
        '<script src="./app.js"></script><script src="./b.js?v=__ASSET_VERSION__"></script>', encoding="utf-8")
    errors: list[str] = []
    validator.validate_asset_versioning(out, errors)
    joined = "\n".join(errors)
    assert "placeholder" in joined and "./app.js without" in joined and "_headers" in joined


# --- real page check (AC-10, AC-12) ----------------------------------------------------------------

GOOD_RESULT = {
    "stage": "done", "errors": [],
    "samples": {
        "cards": 9, "modeTabs": 2, "activeView": "list", "hasCompareTab": False, "hasWorkspace": False,
        "scanBarHidden": True, "syncHidden": False, "syncText": "Synced 11-16 08:00",
        "newSampleHref": "./new-sample.html", "growthHref": "./growth.html",
    },
    "plots": {"activeView": "scan", "scanBarHidden": False, "cards": 9},
    "restored": {"activeView": "list", "scanBarHidden": True, "cards": 9},
}


def test_page_check_evaluation_rules() -> None:
    good = GOOD_RESULT
    assert page_check.evaluate(good) == []
    empty = json.loads(json.dumps(good))
    empty["samples"]["cards"] = 0
    assert any("no sample card" in f for f in page_check.evaluate(empty))
    with_compare = json.loads(json.dumps(good))
    with_compare["samples"]["hasCompareTab"] = True
    assert any("Compare tab" in f for f in page_check.evaluate(with_compare))
    with_ws = json.loads(json.dumps(good))
    with_ws["samples"]["hasWorkspace"] = True
    assert any(".workspace" in f for f in page_check.evaluate(with_ws))
    no_sync = json.loads(json.dumps(good))
    no_sync["samples"]["syncHidden"] = True
    assert any("sync time" in f for f in page_check.evaluate(no_sync))
    no_new = json.loads(json.dumps(good))
    no_new["samples"]["newSampleHref"] = None
    assert any("New sample" in f for f in page_check.evaluate(no_new))
    no_growth = json.loads(json.dumps(good))
    no_growth["samples"]["growthHref"] = None
    assert any("Add Layer / Edit" in f for f in page_check.evaluate(no_growth))
    bad_plots = json.loads(json.dumps(good))
    bad_plots["plots"]["scanBarHidden"] = True
    assert any("Plots mode" in f for f in page_check.evaluate(bad_plots))
    stuck = json.loads(json.dumps(good))
    stuck["restored"]["activeView"] = "scan"
    assert any("restore List mode" in f for f in page_check.evaluate(stuck))


def _library_dom(result: dict) -> str:
    return f'<pre id="check-result">{json.dumps(result)}</pre>'


GOOD_PAGE = _library_dom(GOOD_RESULT)
WRONG_PAGE = _library_dom({**GOOD_RESULT, "samples": {**GOOD_RESULT["samples"], "hasCompareTab": True}})
TOPICS_PAGE = '<main id="topics-root" data-state="empty">'
STUCK_TOPICS_PAGE = '<main id="topics-root" data-state="loading">'
TOO_SLOW = subprocess.TimeoutExpired("chrome", 90)


@pytest.mark.parametrize(("answers", "exit_code", "says"), [
    ([TOO_SLOW, GOOD_PAGE, TOO_SLOW, TOPICS_PAGE], 0, "PASS"),  # one slow start per page is tried again
    ([TOO_SLOW, TOO_SLOW], 4, "NOT VERIFIED: Chrome did not finish the Library page in 2 tries of 90 s each (load average "),
    ([GOOD_PAGE, TOO_SLOW, TOO_SLOW], 4, "NOT VERIFIED: Chrome did not finish topics.html in 2 tries of 90 s each (load average "),
    ([WRONG_PAGE, TOO_SLOW, TOO_SLOW], 1, "FAIL: retired Compare tab is still present"),  # slowness never hides a wrong page
    ([GOOD_PAGE, STUCK_TOPICS_PAGE], 1, "FAIL: topics.html ended in state 'loading'"),  # a wrong page gets no second try
])
def test_page_check_tells_a_slow_chrome_from_a_wrong_page(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
    answers: list, exit_code: int, says: str,
) -> None:
    (tmp_path / "index.html").write_text("<body></body>", encoding="utf-8")
    left, profiles = list(answers), []

    def dump_dom(chrome: str, url: str, profile_dir: Path) -> str:
        profiles.append(profile_dir)
        answer = left.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer

    monkeypatch.setattr(page_check, "dump_dom", dump_dom)
    monkeypatch.setattr(page_check, "find_chrome", lambda: "chrome")
    monkeypatch.setattr(sys, "argv", ["check_web_library_page.py", "--output-dir", str(tmp_path)])
    assert page_check.main() == exit_code
    printed = capsys.readouterr()
    assert says in (printed.err if exit_code == 4 else printed.out)
    assert ("PASS" in printed.out) == (exit_code == 0)
    assert left == [] and len(set(profiles)) == len(answers)  # every answer used, each from a Chrome of its own


def test_page_check_reports_not_run_without_a_browser(tmp_path: Path) -> None:
    result = subprocess.run(
        [sys.executable, str(SCRIPTS / "check_web_library_page.py"), "--output-dir", str(tmp_path)],
        env={**os.environ, "SPINLAB_CHROME": str(tmp_path / "no-such-chrome")}, capture_output=True, text=True,
    )
    assert result.returncode == 3
    assert result.stdout.startswith("NOT RUN")
    assert "PASS" not in result.stdout


def test_page_check_does_not_wait_for_a_program_chrome_left_running(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """After about 20 s Chrome starts its updater, which outlives it and keeps its output open."""
    chrome = tmp_path / "chrome"
    chrome.write_text("#!/bin/sh\nsleep 20 &\necho '<html>page ✓</html>'\n", encoding="utf-8")
    chrome.chmod(0o755)
    monkeypatch.setattr(page_check, "PAGE_LIMIT_SECONDS", 5)
    assert page_check.dump_dom(str(chrome), "http://127.0.0.1/", tmp_path) == "<html>page ✓</html>\n"


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_real_chrome_sees_list_plots_sync_time_and_new_sample_menu(tmp_path: Path) -> None:
    library = tmp_path / "lib"
    _make_library(library)
    out = tmp_path / "out"
    _export(library, out)
    dump = tmp_path / "result.json"
    result = subprocess.run(
        [sys.executable, str(SCRIPTS / "check_web_library_page.py"), "--output-dir", str(out), "--dump-json", str(dump)],
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.startswith("PASS")
    page = json.loads(dump.read_text(encoding="utf-8"))
    assert page["samples"]["cards"] > 0
    assert page["samples"]["modeTabs"] == 2
    assert page["samples"]["hasCompareTab"] is False
    assert page["samples"]["hasWorkspace"] is False


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_real_chrome_fails_when_a_script_breaks_the_library_page(tmp_path: Path) -> None:
    library = tmp_path / "lib"
    _make_library(library)
    out = tmp_path / "out"
    _export(library, out)
    (out / "overview.js").write_text(
        (out / "overview.js").read_text(encoding="utf-8")
        + '\nfeatures.push({ renderSampleList: (base) => { base(); const el = document.getElementById("ov-list"); if (el) el.innerHTML = ""; } });\n',
        encoding="utf-8",
    )
    result = subprocess.run(
        [sys.executable, str(SCRIPTS / "check_web_library_page.py"), "--output-dir", str(out)], capture_output=True, text=True)
    assert result.returncode == 1
    assert "FAIL" in result.stdout and "PASS" not in result.stdout


# --- publish script (AC-03, AC-10) -----------------------------------------------------------------

def _publish_fixture(tmp_path: Path) -> tuple[dict[str, str], Path, Path]:
    library = tmp_path / "lib"
    _make_library(library)
    bare = tmp_path / "remote.git"
    subprocess.run(["git", "init", "--bare", "-b", "main", str(bare)], check=True, capture_output=True)
    web = tmp_path / "web"
    web.mkdir()
    _git("init", "-b", "main", cwd=web)
    (web / "README.md").write_text("web", encoding="utf-8")
    _git("add", "README.md", cwd=web)
    _git("commit", "-m", "init", cwd=web)
    _git("remote", "add", "origin", str(bare), cwd=web)
    _git("push", "-u", "origin", "main", cwd=web)
    env = {**os.environ, "SPINLAB_LIBRARY_ROOT": str(library), "SPINLAB_WEB_LIBRARY_DIR": str(web),
           "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}
    return env, web, bare


def _run_publish(env: dict[str, str], *arguments: str) -> subprocess.CompletedProcess[str]:
    if "SPINLAB_LIBRARY_ROOT" in env and "SPINLAB_WEB_LIBRARY_DIR" in env:
        lib = Path(env["SPINLAB_LIBRARY_ROOT"])
        web = Path(env["SPINLAB_WEB_LIBRARY_DIR"])
        if (lib / "index" / "library_index.json").is_file() and (web / ".git").is_dir():
            _seed_exported_data(lib, web / "public")
    return subprocess.run(
        ["/bin/bash", str(SCRIPTS / "publish_web_library.sh"), "--skip-data-export", *arguments],
        env=env, capture_output=True, text=True,
    )


def test_publish_script_pushes_to_local_remote_then_reports_no_changes(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")  # NOT RUN path; real-page path covered above
    first = _run_publish(env)
    assert first.returncode == 0, first.stdout + first.stderr
    assert "Page check NOT RUN" in first.stdout
    assert "Cloudflare Pages will redeploy automatically." in first.stdout
    assert "Update SpinLab web snapshot" in _git("log", "--oneline", "-1", cwd=bare)
    second = _run_publish(env)
    assert second.returncode == 0, second.stdout + second.stderr
    assert "No web snapshot changes to publish." in second.stdout
    assert "Cloudflare Pages will redeploy" not in second.stdout


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_publish_script_runs_real_page_check_and_stops_before_git_when_it_fails(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    ok = _run_publish(env)
    assert ok.returncode == 0, ok.stdout + ok.stderr
    assert "PASS: web library page" in ok.stdout
    # Break a template copy used by the script: point it at a broken template dir via a patched export.
    head_before = _git("rev-parse", "HEAD", cwd=bare)
    broken = tmp_path / "broken-root"
    for rel in ("scripts", "Resources/WebLibraryTemplate", "Sources/SpinLabApp/config"):
        shutil.copytree(ROOT / rel, broken / rel, ignore=shutil.ignore_patterns("__pycache__"))
    app = broken / "Resources" / "WebLibraryTemplate" / "overview.js"
    app.write_text(app.read_text(encoding="utf-8") + '\nfeatures.push({ renderSampleList: (base) => { base(); const el = document.getElementById("ov-list"); if (el) el.innerHTML = ""; } });\n', encoding="utf-8")
    new_library = tmp_path / "lib2"
    _make_library(new_library)
    _write_json(new_library / "extra.json", {"changed": True})
    env2 = {**env, "SPINLAB_LIBRARY_ROOT": str(new_library)}
    _seed_exported_data(new_library, web / "public")
    failed = subprocess.run(["/bin/bash", str(broken / "scripts" / "publish_web_library.sh"), "--skip-data-export"], env=env2, capture_output=True, text=True)
    assert failed.returncode == 1, failed.stdout + failed.stderr
    assert "Page check failed" in failed.stdout
    # The failure must come from the page assertions, not from a missing file or a crash.
    assert "FAIL:" in failed.stdout
    assert "Traceback" not in failed.stdout + failed.stderr and "FileNotFoundError" not in failed.stdout + failed.stderr
    assert _git("rev-parse", "HEAD", cwd=bare) == head_before


# --- held publishes: published content would disappear, or the web repository has a conflict -----------------------

def _snapshot(**changes: object) -> dict:
    library = {
        "resultCatalog": {"definitions": [{"definitionID": "rdef_1", "name": "Tc"}]},
        "batches": [{"id": "PN1", "displayName": "PN1"}, {"id": "PN2", "displayName": "PN2"}],
        "samples": [
            {"id": "PN1-a", "sampleUID": "smp_1", "displayName": "PN1 a", "results": {"rdef_1": {"value": 1.0}}},
            {"id": "PN2-a", "sampleUID": "smp_2", "displayName": "PN2 a", "results": {}},
        ],
        "growth": {"growths": [{"id": "gr_1", "batchId": "PN1", "typeLabel": "PLD", "occurredOn": "2026-01-01"}]},
    }
    library.update(changes)
    return library


def _removed_names(published: dict, exported: dict) -> dict[str, list[str]]:
    removed = change_check.find_removals(published, exported)
    return {kind: sorted(items.values()) for kind, items in removed.items() if items}


def test_removals_name_each_missing_sample_batch_result_and_growth() -> None:
    published = _snapshot()
    assert _removed_names(published, _snapshot()) == {}
    assert _removed_names(published, _snapshot(samples=published["samples"][:1])) == {"samples": ["PN2 a"]}
    assert _removed_names(published, _snapshot(batches=published["batches"][:1])) == {"batches": ["PN2"]}
    no_result = [{**published["samples"][0], "results": {}}, published["samples"][1]]
    assert _removed_names(published, _snapshot(samples=no_result)) == {"results": ["PN1 a: Tc"]}
    assert _removed_names(published, _snapshot(growth={"growths": []})) == {"growths": ["PN1 PLD 2026-01-01"]}
    without_growth = {key: value for key, value in published.items() if key != "growth"}
    assert _removed_names(published, without_growth) == {"growths": ["PN1 PLD 2026-01-01"]}


def test_changes_and_additions_are_not_removals() -> None:
    published = _snapshot()
    renamed = [{**published["samples"][0], "id": "PN1-b", "displayName": "PN1 b", "results": {"rdef_1": {"value": 2.0}}},
               published["samples"][1], {"id": "PN3-a", "sampleUID": "smp_3"}]
    assert _removed_names(published, _snapshot(samples=renamed)) == {}
    # A snapshot from before Samples had UIDs is matched by id; the same id with another UID is another Sample.
    old = _snapshot(samples=[{"id": "PN1-a"}, {"id": "PN2-a"}])
    assert _removed_names(old, _snapshot()) == {}
    other = [{**published["samples"][0], "sampleUID": "smp_9"}, published["samples"][1]]
    assert _removed_names(published, _snapshot(samples=other)) == {"samples": ["PN1 a"]}


def test_an_agreement_names_all_four_kinds_so_no_other_removal_passes_with_it() -> None:
    """Agreed: PN2 a goes. A Sample emptied of its results, a Batch emptied of its Growth records and a missing
    Batch are each another set, alone or on top of it, although the Samples removed stay the same."""
    published = _snapshot()
    fingerprint = lambda exported: change_check.removals_fingerprint(change_check.find_removals(published, exported))
    kept = published["samples"][0]
    agreed = fingerprint(_snapshot(samples=[kept]))
    others = [
        _snapshot(samples=[{**kept, "results": {}}]),
        _snapshot(samples=[kept], growth={"growths": []}),
        _snapshot(samples=[kept], batches=published["batches"][:1]),
        _snapshot(samples=[{**kept, "results": {}}, published["samples"][1]]),
        _snapshot(growth={"growths": []}),
    ]
    fingerprints = [fingerprint(other) for other in others]
    assert agreed not in fingerprints
    assert len(set(fingerprints)) == len(others)
    # Changes that remove nothing more do not ask again.
    assert fingerprint(_snapshot(samples=[{**kept, "displayName": "renamed"}])) == agreed


def _drop_samples(library: Path, *ids: str) -> None:
    path = library / "index" / "library_index.json"
    index = json.loads(path.read_text(encoding="utf-8"))
    index["samples"] = [sample for sample in index["samples"] if sample["id"] not in ids]
    _write_json(path, index)


def _held(result: subprocess.CompletedProcess[str]) -> dict:
    line = next(line for line in result.stdout.splitlines() if line.startswith("HELD "))
    return json.loads(line.removeprefix("HELD "))


def test_publish_is_held_when_a_sample_would_disappear_until_exactly_that_is_allowed(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    assert _run_publish(env).returncode == 0
    head = _git("rev-parse", "HEAD", cwd=bare)
    web_head = _git("rev-parse", "HEAD", cwd=web)
    library = Path(env["SPINLAB_LIBRARY_ROOT"])

    _drop_samples(library, "PN1-a")
    held = _run_publish(env)
    assert held.returncode == change_check.HELD, held.stdout + held.stderr
    first = _held(held)
    assert first["samples"] == ["PN1-a"] and first["batches"] == [] and first["results"] == [] and first["growths"] == []
    assert _git("rev-parse", "HEAD", cwd=bare) == head
    assert _git("rev-parse", "HEAD", cwd=web) == web_head
    assert _run_publish(env).returncode == change_check.HELD, "held again, not taken as already published"

    # Agreeing to one set of removals does not let another one through.
    _drop_samples(library, "PN2-a")
    other = _run_publish(env, "--allow-removals", first["fingerprint"])
    assert other.returncode == change_check.HELD
    assert _held(other)["samples"] == ["PN1-a", "PN2-a"]
    assert _git("rev-parse", "HEAD", cwd=bare) == head

    agreed = _run_publish(env, "--allow-removals", _held(other)["fingerprint"])
    assert agreed.returncode == 0, agreed.stdout + agreed.stderr
    published = json.loads(_git("show", "HEAD:public/data/library.json", cwd=bare))
    assert "PN1-a" not in [sample["id"] for sample in published["samples"]]
    assert "No web snapshot changes" in _run_publish(env).stdout


def test_a_held_publish_goes_out_by_itself_when_the_content_is_back(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    library = Path(env["SPINLAB_LIBRARY_ROOT"])
    assert _run_publish(env).returncode == 0
    _drop_samples(library, "PN1-a")
    assert _run_publish(env).returncode == change_check.HELD
    _make_library(library)
    back = _run_publish(env)
    assert back.returncode == 0, back.stdout + back.stderr
    assert "No web snapshot changes" in back.stdout


def test_a_whole_publish_adds_no_file_to_the_app_bundle(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    _seed_exported_data(Path(env["SPINLAB_LIBRARY_ROOT"]), web / "public")
    bundle = tmp_path / "bundle"
    for rel in ("scripts", "Resources/WebLibraryTemplate", "Sources/SpinLabApp/config"):
        shutil.copytree(ROOT / rel, bundle / rel, ignore=shutil.ignore_patterns("__pycache__"))
    before = sorted(bundle.rglob("*"))
    env = {k: v for k, v in env.items() if k not in ("PYTHONDONTWRITEBYTECODE", "PYTHONPYCACHEPREFIX", "PYTHONPATH")}
    result = subprocess.run(["/bin/bash", str(bundle / "scripts" / "publish_web_library.sh"), "--skip-data-export"], capture_output=True, text=True,
                            env={**env, "SPINLAB_CHROME": str(tmp_path / "no-such-chrome")})
    assert result.returncode == 0, result.stdout + result.stderr
    assert "public/data/library.json" in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    assert sorted(bundle.rglob("*")) == before


def test_a_crash_of_the_change_check_is_never_a_go_ahead(tmp_path: Path) -> None:
    result = subprocess.run(
        [sys.executable, str(SCRIPTS / "check_web_library_changes.py"), "--repo-dir", str(tmp_path)], capture_output=True, text=True)
    assert result.returncode == change_check.FAILED
    assert result.returncode not in (change_check.PUBLISH, change_check.NO_CHANGES)


def test_an_unpushed_snapshot_is_pushed_by_the_next_publish(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    env["SPINLAB_PUBLISH_WORK_DIR"] = str(tmp_path / "work")
    head_before = _git("rev-parse", "HEAD", cwd=web)
    away = tmp_path / "away.git"
    bare.rename(away)
    offline = _run_publish(env)
    assert offline.returncode == 1
    assert "cannot be reached" in offline.stdout and "Conflict" not in offline.stdout
    assert _git("rev-parse", "HEAD", cwd=web) == head_before, "configured checkout is never modified"
    away.rename(bare)
    assert "public/data/library.json" not in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    again = _run_publish(env)
    assert again.returncode == 0, again.stdout + again.stderr
    assert "Cloudflare Pages will redeploy" in again.stdout
    assert "public/data/library.json" in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    assert _git("rev-parse", "HEAD", cwd=web) == head_before, "configured checkout stays untouched"


def test_unified_transport_keeps_checkout_untouched_and_retries_cleanly_when_remote_moves(tmp_path: Path) -> None:
    """Whole-site publish never touches the checkout, preserves public/research/, and retries linearly when remote moves."""
    import concurrent.futures
    from web_library_export import publish_transport as transport

    env, web, bare = _publish_fixture(tmp_path)
    work_dir = tmp_path / "work"
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    env["SPINLAB_PUBLISH_WORK_DIR"] = str(work_dir)
    assert _run_publish(env).returncode == 0

    # Dirty checkout with uncommitted, staged, and unpushed commit.
    (web / "notes.txt").write_text("uncommitted", encoding="utf-8")
    (web / "staged.txt").write_text("staged", encoding="utf-8")
    _git("add", "staged.txt", cwd=web)
    (web / "local.txt").write_text("local", encoding="utf-8")
    _git("add", "local.txt", cwd=web)
    _git("commit", "-m", "unpushed local commit", cwd=web)
    (web / "staged2.txt").write_text("staged2", encoding="utf-8")
    _git("add", "staged2.txt", cwd=web)
    checkout_status_before = _git("status", "--porcelain=v2", "--branch", cwd=web)
    checkout_head_before = _git("rev-parse", "HEAD", cwd=web)

    # Another writer pushes a research topic directly to remote.
    other = tmp_path / "other"
    _git("clone", str(bare), str(other), cwd=tmp_path)
    topic_file = other / "public" / "research" / "top_demo" / "topic.json"
    topic_file.parent.mkdir(parents=True)
    topic_file.write_text('{"id":"top_demo","updateIDs":["upd_1"]}\n', encoding="utf-8")
    _git("add", "-A", cwd=other)
    _git("commit", "-m", "Publish research topic top_demo", cwd=other)
    _git("push", cwd=other)
    remote_topic_head = _git("rev-parse", "HEAD", cwd=bare)

    # Update library and publish via shared transport.
    library = Path(env["SPINLAB_LIBRARY_ROOT"])
    index = json.loads((library / "index" / "library_index.json").read_text(encoding="utf-8"))
    index["samples"].append({"id": "PN9-a", "batchId": "PN1"})
    _write_json(library / "index" / "library_index.json", index)
    res = _run_publish(env)
    assert res.returncode == 0, res.stdout + res.stderr

    # Checkout is untouched; remote has a single linear commit on top of remote_topic_head preserving public/research/.
    assert _git("status", "--porcelain=v2", "--branch", cwd=web) == checkout_status_before
    assert _git("rev-parse", "HEAD", cwd=web) == checkout_head_before
    assert _git("rev-parse", "HEAD^", cwd=bare).strip() == remote_topic_head.strip()
    assert _git("show", "HEAD:public/research/top_demo/topic.json", cwd=bare).strip() == '{"id":"top_demo","updateIDs":["upd_1"]}'
    assert "local.txt" not in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    assert "staged2.txt" not in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)

    # Corrupt the shared private clone index and verify automatic recovery.
    key = transport.target_key(str(bare), "main")
    clone = work_dir / f"clone-{key}"
    (clone / ".git" / "index").write_bytes(b"corrupted")
    index["samples"].append({"id": "PN10-a", "batchId": "PN1"})
    _write_json(library / "index" / "library_index.json", index)
    recovered = _run_publish(env)
    assert recovered.returncode == 0, recovered.stdout + recovered.stderr
    assert "PN10-a" in _git("show", "HEAD:public/data/library.json", cwd=bare)

    # Concurrent whole-site publish and research-topic publish serialize on the same lock and clone.
    topic_stage = tmp_path / "topic-stage"
    topic_dir = topic_stage / "top_conc"
    (topic_dir / "updates" / "upd_c1").mkdir(parents=True)
    _write_json(topic_dir / "topic.json", {"id": "top_conc", "title": "Conc", "updateIDs": ["upd_c1"]})
    _write_json(topic_dir / "status.json", {"schema": "spinlab.research-status/v1", "checkedAt": "2026-01-01T00:00:00Z", "datasets": {}})
    _write_json(topic_dir / "updates" / "upd_c1" / "update.json", {"id": "upd_c1", "title": "C1", "summary": "S", "figures": []})
    _write_json(topic_stage / "index-entry.json", {
        "id": "top_conc", "title": "Conc", "latestUpdateID": "upd_c1",
        "updates": [{"id": "upd_c1", "title": "C1"}],
    })
    index["samples"].append({"id": "PN11-a", "batchId": "PN1"})
    _write_json(library / "index" / "library_index.json", index)

    def run_topic() -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                sys.executable, str(SCRIPTS / "publish_research_topics.py"),
                "--web-repo", str(web), "--remote", str(bare), "--branch", "main",
                "--site", "http://127.0.0.1:9/", "--topic", "top_conc",
                "--stage", str(topic_stage), "--work-dir", str(work_dir),
                "--verify-seconds", "0", "--verify-interval", "0.1",
            ],
            capture_output=True, text=True,
        )

    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        f_site = pool.submit(_run_publish, env)
        f_topic = pool.submit(run_topic)
        r_site = f_site.result()
        r_topic = f_topic.result()

    assert r_site.returncode == 0, r_site.stdout + r_site.stderr
    assert r_topic.returncode == 0, r_topic.stdout + r_topic.stderr
    topic_payload = json.loads(r_topic.stdout.strip().splitlines()[-1])
    assert topic_payload["state"] == "pushed", topic_payload
    tree = _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    assert "public/research/top_conc/topic.json" in tree
    assert "PN11-a" in _git("show", "HEAD:public/data/library.json", cwd=bare)


def test_held_whole_site_does_not_block_topic_publish_and_unauthorized_topic_never_leaks(tmp_path: Path) -> None:
    """Whole-site removal hold does not block an authorized topic; unauthorized topics never appear in site commits."""
    env, web, bare = _publish_fixture(tmp_path)
    work_dir = tmp_path / "work"
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    env["SPINLAB_PUBLISH_WORK_DIR"] = str(work_dir)
    assert _run_publish(env).returncode == 0

    # Plant an unauthorized/local-only topic in the Library with a distinctive secret title & filename.
    library = Path(env["SPINLAB_LIBRARY_ROOT"])
    secret_topic = library / "records" / "research" / "top_secret_local"
    (secret_topic / "updates" / "upd_secret").mkdir(parents=True)
    _write_json(secret_topic / "topic.json", {"id": "top_secret_local", "title": "CONFIDENTIAL_UNAUTH_TITLE", "updateIDs": ["upd_secret"]})
    _write_json(secret_topic / "updates" / "upd_secret" / "update.json", {
        "id": "upd_secret", "title": "SECRET_UPDATE_TITLE", "localOnly": True, "summary": "never publish",
    })
    (secret_topic / "updates" / "upd_secret" / "secret_note_file.txt").write_text("secret", encoding="utf-8")

    # Drop a sample so whole-site publish is HELD.
    _drop_samples(library, "PN1-a")
    held = _run_publish(env)
    assert held.returncode == change_check.HELD, held.stdout + held.stderr

    # Authorized topic publish still succeeds while whole-site is held.
    topic_stage = tmp_path / "auth-topic-stage"
    topic_dir = topic_stage / "top_auth"
    (topic_dir / "updates" / "upd_a1").mkdir(parents=True)
    _write_json(topic_dir / "topic.json", {"id": "top_auth", "title": "Auth", "updateIDs": ["upd_a1"]})
    _write_json(topic_dir / "status.json", {"schema": "spinlab.research-status/v1", "checkedAt": "2026-01-01T00:00:00Z", "datasets": {}})
    _write_json(topic_dir / "updates" / "upd_a1" / "update.json", {"id": "upd_a1", "title": "A1", "summary": "Ok", "figures": []})
    _write_json(topic_stage / "index-entry.json", {
        "id": "top_auth", "title": "Auth", "latestUpdateID": "upd_a1",
        "updates": [{"id": "upd_a1", "title": "A1"}],
    })
    tp = subprocess.run(
        [
            sys.executable, str(SCRIPTS / "publish_research_topics.py"),
            "--web-repo", str(web), "--remote", str(bare), "--branch", "main",
            "--site", "http://127.0.0.1:9/", "--topic", "top_auth",
            "--stage", str(topic_stage), "--work-dir", str(work_dir),
            "--verify-seconds", "0", "--verify-interval", "0.1",
        ],
        capture_output=True, text=True,
    )
    assert tp.returncode == 0 and json.loads(tp.stdout.strip().splitlines()[-1])["state"] == "pushed", tp.stdout + tp.stderr

    # Verify the unauthorized topic's ID, title, and filenames appear nowhere in the remote repository.
    all_files = _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)
    for forbidden in ("top_secret_local", "CONFIDENTIAL_UNAUTH_TITLE", "SECRET_UPDATE_TITLE", "secret_note_file.txt"):
        assert forbidden not in all_files
    for rel in all_files.splitlines():
        if rel.endswith((".json", ".html", ".js", ".css", ".txt")):
            content = _git("show", f"HEAD:{rel}", cwd=bare)
            for forbidden in ("top_secret_local", "CONFIDENTIAL_UNAUTH_TITLE", "SECRET_UPDATE_TITLE", "secret_note_file.txt"):
                assert forbidden not in content, f"leaked {forbidden} in {rel}"


def test_publish_script_stops_before_git_when_chrome_never_answers(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    heads = _git("rev-parse", "HEAD", cwd=bare), _git("rev-parse", "HEAD", cwd=web)
    chrome = tmp_path / "chrome"
    chrome.write_text("#!/bin/sh\nexec sleep 600\n", encoding="utf-8")
    chrome.chmod(0o755)
    scratch = tmp_path / "scratch"
    scratch.mkdir()
    # A copy of the publish files, so that the time limit can be short here without a setting that could change the real one.
    root = tmp_path / "root"
    for rel in ("scripts", "Resources/WebLibraryTemplate", "Sources/SpinLabApp/config"):
        shutil.copytree(ROOT / rel, root / rel, ignore=shutil.ignore_patterns("__pycache__"))
    check = root / "scripts" / "check_web_library_page.py"
    source = check.read_text(encoding="utf-8")
    assert source.count("PAGE_LIMIT_SECONDS = 90\n") == 1
    check.write_text(source.replace("PAGE_LIMIT_SECONDS = 90\n", "PAGE_LIMIT_SECONDS = 1\n"), encoding="utf-8")

    _seed_exported_data(Path(env["SPINLAB_LIBRARY_ROOT"]), web / "public")
    stopped = subprocess.run(["/bin/bash", str(root / "scripts" / "publish_web_library.sh"), "--skip-data-export"], capture_output=True, text=True,
                             env={**env, "SPINLAB_CHROME": str(chrome), "TMPDIR": str(scratch)})
    assert stopped.returncode == 4, stopped.stdout + stopped.stderr
    # The app shows the last line of stderr as the reason, and the last step named on stdout as the stage.
    assert stopped.stderr.splitlines()[-1].startswith("NOT VERIFIED: Chrome did not finish the Library page")
    assert "load average" in stopped.stderr and "Traceback" not in stopped.stderr
    assert "nothing was committed or pushed" in stopped.stdout.splitlines()[-1]
    assert "Checking web snapshot changes" not in stopped.stdout and "Page check failed" not in stopped.stdout
    assert (_git("rev-parse", "HEAD", cwd=bare), _git("rev-parse", "HEAD", cwd=web)) == heads
    assert _git("diff", "--cached", "--name-only", cwd=web) == ""
    assert list(scratch.glob("spinlab-page-check-*")) == []


def test_publish_script_has_no_library_of_its_own(tmp_path: Path) -> None:
    env, web, bare = _publish_fixture(tmp_path)
    head = _git("rev-parse", "HEAD", cwd=bare)
    no_root = {k: v for k, v in env.items() if k != "SPINLAB_LIBRARY_ROOT"}
    missing = _run_publish(no_root)
    assert missing.returncode == 1
    assert "No Library given" in missing.stdout and "Exporting" not in missing.stdout
    gone = _run_publish({**env, "SPINLAB_LIBRARY_ROOT": str(tmp_path / "nope")})
    assert gone.returncode == 1
    assert "Library folder does not exist" in gone.stdout and "Exporting" not in gone.stdout
    assert _git("rev-parse", "HEAD", cwd=bare) == head
    script_text = (SCRIPTS / "publish_web_library.sh").read_text(encoding="utf-8")
    assert "/Users/jack" not in script_text
    assert "../SpinLab-Web-Library" not in script_text


def test_publish_script_requires_explicit_web_repo_and_supports_switching_repos(tmp_path: Path) -> None:
    env, web1, bare1 = _publish_fixture(tmp_path / "one")
    _, web2, bare2 = _publish_fixture(tmp_path / "two")
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")

    # 1. Missing web repo fails fast without probing sibling folders
    no_web = {k: v for k, v in env.items() if k != "SPINLAB_WEB_LIBRARY_DIR"}
    missing_web = _run_publish(no_web)
    assert missing_web.returncode == 1
    assert "No web library repository given" in missing_web.stdout and "Exporting" not in missing_web.stdout

    # 2. Non-existent web repo folder fails fast
    gone_web = _run_publish({**env, "SPINLAB_WEB_LIBRARY_DIR": str(tmp_path / "missing-web")})
    assert gone_web.returncode == 1
    assert "Missing web library repo" in gone_web.stdout and "Exporting" not in gone_web.stdout

    # 3. Folder without .git fails fast
    not_git = tmp_path / "plain-dir"
    not_git.mkdir()
    bad_git = _run_publish({**env, "SPINLAB_WEB_LIBRARY_DIR": str(not_git)})
    assert bad_git.returncode == 1
    assert "not a git repository" in bad_git.stdout and "Exporting" not in bad_git.stdout

    # 4. Switching web repo publishes to the newly selected repo without touching the first
    head1_before = _git("rev-parse", "HEAD", cwd=bare1)
    head2_before = _git("rev-parse", "HEAD", cwd=bare2)
    _seed_exported_data(Path(env["SPINLAB_LIBRARY_ROOT"]), web2 / "public")
    run2 = subprocess.run(
        [
            "/bin/bash",
            str(SCRIPTS / "publish_web_library.sh"),
            "--skip-data-export",
            "--library-root",
            env["SPINLAB_LIBRARY_ROOT"],
            "--web-repo",
            str(web2),
        ],
        env={k: v for k, v in env.items() if k not in {"SPINLAB_LIBRARY_ROOT", "SPINLAB_WEB_LIBRARY_DIR"}},
        capture_output=True,
        text=True,
    )
    assert run2.returncode == 0, run2.stdout + run2.stderr
    assert _git("rev-parse", "HEAD", cwd=bare1) == head1_before
    assert _git("rev-parse", "HEAD", cwd=bare2) != head2_before


def test_standalone_scripts_require_explicit_paths_and_bundled_layout_runs_isolated(tmp_path: Path) -> None:
    # 1. validate_web_library.py without --output-dir fails immediately
    val_missing = subprocess.run(
        [sys.executable, str(SCRIPTS / "validate_web_library.py")],
        capture_output=True,
        text=True,
    )
    assert val_missing.returncode != 0
    assert "--output-dir" in val_missing.stderr

    # 2. export_static_library.py without required args fails immediately
    exp_missing = subprocess.run(
        [sys.executable, str(SCRIPTS / "export_static_library.py")],
        capture_output=True,
        text=True,
    )
    assert exp_missing.returncode != 0
    assert "--output-dir" in exp_missing.stderr

    # 3. Simulated packaged Contents/Resources/Publish/ layout (no Sources/ or Resources/ parent tree)
    publish_bundle = tmp_path / "PublishBundle"
    (publish_bundle / "scripts" / "tests").mkdir(parents=True)
    (publish_bundle / "config").mkdir(parents=True)
    for name in (
        "publish_web_library.sh",
        "export_static_library.py",
        "validate_web_library.py",
        "check_web_library_page.py",
        "check_web_library_changes.py",
    ):
        shutil.copy2(SCRIPTS / name, publish_bundle / "scripts" / name)
    if (SCRIPTS / "web_library_export").is_dir():
        shutil.copytree(SCRIPTS / "web_library_export", publish_bundle / "scripts" / "web_library_export")
    shutil.copy2(SCRIPTS / "tests" / "web_library_compare_harness.js", publish_bundle / "scripts" / "tests" / "web_library_compare_harness.js")
    shutil.copytree(TEMPLATE_DIR, publish_bundle / "WebLibraryTemplate")
    shutil.copy2(ROOT / "Sources" / "SpinLabApp" / "config" / "new_sample_form_schema.json", publish_bundle / "config" / "new_sample_form_schema.json")

    env, web, bare = _publish_fixture(tmp_path / "bundled-run")
    _seed_exported_data(Path(env["SPINLAB_LIBRARY_ROOT"]), web / "public")
    env["SPINLAB_CHROME"] = str(tmp_path / "no-such-chrome")
    bundled_res = subprocess.run(
        [
            "/bin/bash",
            str(publish_bundle / "scripts" / "publish_web_library.sh"),
            "--skip-data-export",
            "--library-root",
            env["SPINLAB_LIBRARY_ROOT"],
            "--web-repo",
            str(web),
        ],
        env={k: v for k, v in env.items() if k not in {"SPINLAB_LIBRARY_ROOT", "SPINLAB_WEB_LIBRARY_DIR"}},
        cwd=publish_bundle,
        capture_output=True,
        text=True,
    )
    assert bundled_res.returncode == 0, bundled_res.stdout + bundled_res.stderr
    assert (web / "public" / "data" / "library.json").is_file()
    assert (web / "public" / "data" / "new_sample_form.json").is_file()
    assert "public/data/library.json" in _git("ls-tree", "-r", "--name-only", "HEAD", cwd=bare)


def test_validator_checks_live_sample_alignment_against_v2_library(tmp_path: Path) -> None:
    lib = tmp_path / "lib_v2"
    initialize_library(lib)
    _write_json(lib / "records" / "samples" / "smp_live" / "sample.json", {"id": "PN1-a", "sampleUID": "smp_live", "batchId": "PN1"})
    _write_json(lib / "records" / "samples" / "smp_trash" / "sample.json", {
        "id": "PN2-a", "sampleUID": "smp_trash", "batchId": "PN2", "deletedAt": "2026-12-20T00:00:00Z",
    })
    _write_json(lib / "index" / "library_index.json", {
        "version": 2, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "metadataColumnOrder": [],
        "batches": [{"id": "PN1", "displayName": "PN1", "sampleKeys": ["PN1-a"]}, {"id": "PN2", "displayName": "PN2", "sampleKeys": ["PN2-a"]}],
        "samples": [
            {"id": "PN1-a", "sampleUID": "smp_live", "batchId": "PN1"},
            {"id": "PN2-a", "sampleUID": "smp_trash", "batchId": "PN2", "deletedAt": "2026-12-20T00:00:00Z"},
        ],
    })
    out = tmp_path / "public"
    _export(lib, out)
    # Valid: trashed stays in library.json with deletedAt, live set matches exactly.
    assert validator.validate_output_directory(out, False, source_template_dir=TEMPLATE_DIR, library_root=lib) == []

    # Invalid 1: missing live sample in library.json.
    lib_json = out / "data" / "library.json"
    data = json.loads(lib_json.read_text(encoding="utf-8"))
    missing_live = {**data, "samples": [s for s in data["samples"] if s["sampleUID"] != "smp_live"]}
    _write_json(lib_json, missing_live)
    errs = validator.validate_output_directory(out, False, source_template_dir=TEMPLATE_DIR, library_root=lib)
    assert any("smp_live" in e for e in errs)

    # Invalid 2: trashed sample exposed without deletedAt.
    exposed_trash = {**data, "samples": [{**s, **({"deletedAt": None} if s["sampleUID"] == "smp_trash" else {})} for s in data["samples"]]}
    _write_json(lib_json, exposed_trash)
    errs = validator.validate_output_directory(out, False, source_template_dir=TEMPLATE_DIR, library_root=lib)
    assert any("smp_trash" in e for e in errs)

    # Invalid 3: trashed sample appears in raw-plots/overview.json.
    _write_json(lib_json, data)
    _write_json(out / "raw-plots" / "overview.json", {"schema": "spinlab.raw-plot-overview/v1", "samples": [{"uid": "smp_trash"}]})
    errs = validator.validate_output_directory(out, False, source_template_dir=TEMPLATE_DIR, library_root=lib)
    assert any("overview.json" in e and "smp_trash" in e for e in errs)
