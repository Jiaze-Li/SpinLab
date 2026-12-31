from __future__ import annotations

import hashlib
import json
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

from library_fixture import initialize_library

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_new_sample_form import _rules_book  # noqa: E402


ROOT = Path(__file__).resolve().parents[2]
EXPORT_SCRIPT = ROOT / "scripts" / "export_static_library.py"


def _write_json(path: Path, payload: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _write_png(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    # Tiny valid PNG signature + minimal bytes is enough for copy-based export.
    path.write_bytes(b"\x89PNG\r\n\x1a\nTEST")


def _setup_library_index(library_root: Path, sample_id: str = "S1") -> None:
    _write_json(
        library_root / "index" / "library_index.json",
        {
            "version": 1,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-01-01T00:00:00Z",
            "batches": [{"id": "B1", "displayName": "B1", "sampleKeys": [sample_id]}],
            "samples": [{"id": sample_id, "batchId": "B1"}],
            "metadataColumnOrder": [],
        },
    )


def _run_export(library_root: Path, output_dir: Path) -> subprocess.CompletedProcess[str]:
    # A fixture Rules Book keeps these tests independent of the machine's own SpinLab settings.
    rules_dir = output_dir.parent / "rules_book"
    rules_dir.mkdir(parents=True, exist_ok=True)
    rules_book = _rules_book(rules_dir, [{"displayName": "o"}])
    return subprocess.run(
        [
            "python3",
            str(EXPORT_SCRIPT),
            "--library-root",
            str(library_root),
            "--output-dir",
            str(output_dir),
            "--rules-book-dir",
            str(rules_book),
        ],
        cwd=ROOT,
        text=True,
        capture_output=True,
        check=False,
    )


def _read_report(output_dir: Path) -> dict:
    return json.loads((output_dir / "data" / "export_report.json").read_text(encoding="utf-8"))


@pytest.mark.parametrize(("version", "old_path"), [
    (None, "batches/B1/samples/S1"),
    (1, None),
    (2, "batches/B1/samples/S1"),
    (2, "samples/S1"),
])
def test_old_or_mixed_library_refused_before_writing(tmp_path: Path, version: int | None, old_path: str | None) -> None:
    root = tmp_path / "library"
    _setup_library_index(root)
    if old_path:
        _write_json(root / old_path / "sample.json", {"id": "S1"})
    if version == 2:
        initialize_library(root)
    elif version is not None:
        _write_json(root / "_spinlab" / "layout_version.json", {"version": version})
    output = tmp_path / "out"
    _write_json(output / "data" / "library.json", {"previous": True})

    def snapshot() -> dict:
        return {p: p.read_bytes() if p.is_file() else None for tree in (root, output) for p in tree.rglob("*")}

    before = snapshot()
    result = _run_export(root, output)
    assert result.returncode == 2, result.stdout + result.stderr
    assert "older version of SpinLab" in result.stderr
    assert before == snapshot()


def test_missing_rules_book_leaves_the_previous_export_untouched(tmp_path: Path) -> None:
    library_root = tmp_path / "library"
    output_dir = tmp_path / "out"
    initialize_library(library_root)
    _setup_library_index(library_root)
    previous = output_dir / "data" / "library.json"
    previous.parent.mkdir(parents=True)
    previous.write_text('{"previous": true}', encoding="utf-8")
    empty_rules_book = tmp_path / "rules-book"
    empty_rules_book.mkdir()

    result = subprocess.run(
        [
            "python3", str(EXPORT_SCRIPT),
            "--library-root", str(library_root),
            "--output-dir", str(output_dir),
            "--rules-book-dir", str(empty_rules_book),
        ],
        cwd=ROOT, text=True, capture_output=True, check=False,
    )
    assert result.returncode == 2, result.stderr + result.stdout
    assert "Traceback" not in result.stderr
    assert "new sample form" in result.stderr
    assert previous.read_text(encoding="utf-8") == '{"previous": true}'


def test_every_template_file_is_exported_and_validated() -> None:
    import sys
    sys.path.insert(0, str(ROOT / "scripts"))
    import export_static_library as exporter
    import validate_web_library as validator

    template_files = {p.name for p in (ROOT / "Resources" / "WebLibraryTemplate").iterdir() if p.is_file()}
    assert set(exporter.WEB_TEMPLATE_FILES) == template_files
    assert set(validator.WEB_TEMPLATE_FILES) == template_files


def test_compare_files_are_exported_unchanged(tmp_path: Path) -> None:
    library_root = tmp_path / "library"
    output_dir = tmp_path / "out"
    initialize_library(library_root)
    _setup_library_index(library_root)
    result = _run_export(library_root, output_dir)
    assert result.returncode == 0, result.stderr + "\n" + result.stdout
    template = ROOT / "Resources" / "WebLibraryTemplate"
    for name in ["compare.js", "compare.css", "compare-overview.css"]:
        assert (output_dir / name).read_bytes() == (template / name).read_bytes(), name
    index = (output_dir / "index.html").read_text(encoding="utf-8")
    for name in ["compare.css", "compare-overview.css", "compare.js"]:
        assert f'./{name}' in index, name
    for name in ["compare-overview.js", "compare-scope.js"]:
        assert not (output_dir / name).exists(), name
        assert name not in index, name


# MARK: - V2 Library: Plots come from the asset database, Samples are derived from Plot inputs.


def _v2_library(tmp_path: Path, samples: list[tuple[str, str]]) -> tuple[Path, sqlite3.Connection]:
    root = tmp_path / "library"
    initialize_library(root)
    _write_json(
        root / "index" / "library_index.json",
        {
            "version": 1,
            "batches": [{"id": "B1", "displayName": "B1", "sampleKeys": [key for key, _ in samples]}],
            "samples": [{"id": key, "batchId": "B1", "sampleUID": uid} for key, uid in samples],
            "metadataColumnOrder": [],
        },
    )
    for key, uid in samples:
        _write_json(root / "records" / "samples" / uid / "sample.json", {"id": key, "sampleUID": uid})
    db = sqlite3.connect(root / "_spinlab" / "library.sqlite")
    db.executescript(
        """
        CREATE TABLE assets (asset_id TEXT PRIMARY KEY, kind TEXT, format TEXT, status TEXT,
            storage_rel_path TEXT, files_json TEXT, created_at TEXT);
        CREATE TABLE sample_asset_links (asset_id TEXT PRIMARY KEY, sample_uid TEXT, ownership_status TEXT);
        CREATE TABLE asset_dependencies (consumer_asset_id TEXT, upstream_asset_id TEXT, dependency_kind TEXT);
        """
    )
    return root, db


def _asset(db: sqlite3.Connection, asset_id: str, kind: str, status: str = "ready", files: list[str] | None = None) -> str:
    rel = f"storage/{asset_id}/rev_1"
    db.execute(
        "INSERT INTO assets VALUES (?, ?, 'f', ?, ?, ?, ?)",
        (asset_id, kind, status, rel, json.dumps([{"name": n, "sha256": "x", "size": 1} for n in files or []]), asset_id),
    )
    return rel


def _source_for(db: sqlite3.Connection, source_id: str, sample_uid: str, status: str = "active") -> None:
    _asset(db, source_id, "source")
    db.execute("INSERT INTO sample_asset_links VALUES (?, ?, ?)", (source_id, sample_uid, status))


def _dataset(db: sqlite3.Connection, dataset_id: str, source_id: str | None = None, inputs: list[str] | None = None) -> None:
    _asset(db, dataset_id, "dataset")
    if source_id:
        db.execute("INSERT INTO asset_dependencies VALUES (?, ?, 'dataset_source')", (dataset_id, source_id))
    for upstream in inputs or []:
        db.execute("INSERT INTO asset_dependencies VALUES (?, ?, 'snapshot_input')", (dataset_id, upstream))


def _plot(db: sqlite3.Connection, root: Path, plot_id: str, datasets: list[str], status: str = "ready",
          title: str | None = None, write_png: bool = True) -> None:
    rel = _asset(db, plot_id, "plot", status, ["manifest.json", "plot.png"])
    for dataset_id in datasets:
        db.execute("INSERT INTO asset_dependencies VALUES (?, ?, 'live_input')", (plot_id, dataset_id))
    _write_json(root / rel / "manifest.json", {"title": title or "", "resolvedTitle": title or ""})
    if write_png:
        _write_png(root / rel / "plot.png")
        data = (root / rel / "plot.png").read_bytes()
        files = [{"name": "manifest.json", "sha256": "x", "size": 1},
                 {"name": "plot.png", "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}]
        db.execute("UPDATE assets SET files_json = ? WHERE asset_id = ?", (json.dumps(files), plot_id))


def test_v2_plots_are_exported_under_the_sample_their_inputs_belong_to(tmp_path: Path) -> None:
    root, db = _v2_library(tmp_path, [("PN1||STO|001", "smp_a"), ("PN2||STO|001", "smp_b")])
    _source_for(db, "src_a", "smp_a")
    _source_for(db, "src_b", "smp_b")
    _dataset(db, "ds_a", "src_a")
    _dataset(db, "ds_b", "src_b")
    _dataset(db, "ds_a_derived", inputs=["ds_a"])  # a derived Dataset reaches its Sample through its inputs
    _plot(db, root, "plt_one", ["ds_a_derived"], title="AHE 300 K")
    _plot(db, root, "plt_both", ["ds_a", "ds_b"])
    _write_png(root / "storage" / "plt_both" / "rev_1" / "orphan.png")
    db.commit()
    db.close()

    output_dir = tmp_path / "out"
    result = _run_export(root, output_dir)
    assert result.returncode == 0, result.stderr + "\n" + result.stdout

    assets = _read_report(output_dir)["assetStats"]["assets"]
    by_sample: dict[str, list[str]] = {}
    for asset in assets:
        by_sample.setdefault(asset["sample_key"], []).append(asset["source_file"])
        assert (output_dir / asset["url"]).exists()
    assert sorted(by_sample["PN1||STO|001"]) == ["AHE 300 K.png", "plt_both.png"]
    assert by_sample["PN2||STO|001"] == ["plt_both.png"]
    library = json.loads((output_dir / "data" / "library.json").read_text(encoding="utf-8"))
    assert library["layoutVersion"] == 2
    assert library["sourceSummary"]["chartCount"] == 3
    assert len(list((output_dir / "assets").iterdir())) == 3


def test_v2_plot_image_that_is_not_the_registered_one_is_named_and_not_exported(tmp_path: Path) -> None:
    root, db = _v2_library(tmp_path, [("PN1||STO|001", "smp_a")])
    _source_for(db, "src_a", "smp_a")
    _dataset(db, "ds_a", "src_a")
    _plot(db, root, "plt_good", ["ds_a"])
    _plot(db, root, "plt_changed", ["ds_a"])
    db.commit()
    db.close()
    image = root / "storage" / "plt_changed" / "rev_1" / "plot.png"
    data = image.read_bytes()
    image.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))

    output_dir = tmp_path / "out"
    result = _run_export(root, output_dir)
    assert result.returncode == 0, result.stderr + "\n" + result.stdout
    report = _read_report(output_dir)
    assert [asset["source_file"] for asset in report["assetStats"]["assets"]] == ["plt_good.png"]
    assert [w["plot_id"] for w in report["warnings"] if w["code"] == "damaged_active_chart_image"] == ["plt_changed"]


def test_v2_plots_that_are_not_ready_or_not_owned_are_left_out(tmp_path: Path) -> None:
    root, db = _v2_library(tmp_path, [("PN1||STO|001", "smp_a")])
    _source_for(db, "src_a", "smp_a")
    _source_for(db, "src_gone", "smp_trashed")  # Sample no longer in the published index
    _source_for(db, "src_old", "smp_a", status="historical")
    _dataset(db, "ds_a", "src_a")
    _dataset(db, "ds_gone", "src_gone")
    _dataset(db, "ds_old", "src_old")
    _plot(db, root, "plt_staging", ["ds_a"], status="staging")
    _plot(db, root, "plt_trashed", ["ds_gone"])
    _plot(db, root, "plt_historical", ["ds_old"])
    _plot(db, root, "plt_missing_png", ["ds_a"], write_png=False)
    db.commit()
    db.close()

    output_dir = tmp_path / "out"
    result = _run_export(root, output_dir)
    assert result.returncode == 0, result.stderr + "\n" + result.stdout
    report = _read_report(output_dir)
    assert report["assetStats"]["assets"] == []
    codes = [warning["code"] for warning in report["warnings"]]
    assert codes == ["missing_active_chart_png"]


def test_v2_library_without_asset_database_warns_instead_of_exporting_nothing_silently(tmp_path: Path) -> None:
    root, db = _v2_library(tmp_path, [("PN1||STO|001", "smp_a")])
    db.close()
    (root / "_spinlab" / "library.sqlite").unlink()

    output_dir = tmp_path / "out"
    result = _run_export(root, output_dir)
    assert result.returncode == 0, result.stderr + "\n" + result.stdout
    codes = [warning["code"] for warning in _read_report(output_dir)["warnings"]]
    assert codes == ["v2_asset_database_missing"]


@pytest.mark.parametrize("relative", ["index", "index/library_index.json"])
def test_linked_index_refused_before_writing(tmp_path: Path, relative: str) -> None:
    root = tmp_path / "library"
    initialize_library(root)
    _setup_library_index(root)
    path = root / relative
    external = path.rename(tmp_path / "external")
    path.symlink_to(external)
    output = tmp_path / "out"
    previous = output / "data" / "library.json"
    _write_json(previous, {"previous": True})
    before = previous.read_bytes()

    result = _run_export(root, output)
    assert result.returncode == 2, result.stderr + result.stdout
    assert "library index" in result.stderr
    assert previous.read_bytes() == before
