"""Short-message News feed export (`data/news.json`, `spinlab.news/v1`), validation, and Chrome UI tests (#936)."""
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
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_web_library_page as page_check  # noqa: E402
import validate_web_library as validator  # noqa: E402
from web_library_export import is_safe_news_thumbnail_src  # noqa: E402
from test_export_static_library_chart_assets import _run_export, _write_json  # noqa: E402
from test_new_sample_form import _rules_book  # noqa: E402

PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082"
)


@pytest.fixture(autouse=True)
def _fixture_rules_book(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> Path:
    rules_book = _rules_book(tmp_path_factory.mktemp("rules_book"), [{"displayName": "o"}])
    monkeypatch.setenv("SPINLAB_RULES_BOOK_DIR", str(rules_book))
    return rules_book


def _add_record(
    library: Path,
    source: str,
    plots: list[dict],
    *,
    uid: str,
    measured_at: str | None = "2026-12-26T14:20:00Z",
    method: str = "3w",
    device: str | None = "0deg",
    write_images: bool = True,
    file_name: str | None = None,
) -> list[str]:
    root = library / "_spinlab" / "raw_plots"
    entries = []
    shas = []
    for i, plot in enumerate(plots):
        data = PNG + f"{uid}:{source}:{i}".encode()
        sha = hashlib.sha256(data).hexdigest()
        shas.append(sha)
        image = f"{i}.png"
        if write_images:
            pic = root / "images" / uid / source / image
            pic.parent.mkdir(parents=True, exist_ok=True)
            pic.write_bytes(data)
        entries.append({"id": str(i), "image": image, "sha256": sha, "segment": 1, "segments": 1, "review": [], **plot})
    record: dict = {
        "schema": "spinlab.raw-plots/v1",
        "sourceID": source,
        "sampleUID": uid,
        "fileName": file_name or f"{source}.lvm",
        "method": method,
        "device": device,
        "plots": entries,
        "notDrawn": [],
    }
    if measured_at is not None:
        record["measuredAt"] = measured_at
    _write_json(root / "index" / uid / f"{source}.json", record)
    return shas


def _make_v2_library(tmp_path: Path) -> Path:
    lib = tmp_path / "lib"
    initialize_library(lib)
    samples = [
        {"id": "PN150-STO110", "sampleUID": "smp_active", "batchId": "PN150", "displayName": "PN150-STO110"},
        {"id": "PN118-STO001", "sampleUID": "smp_paused", "batchId": "PN118", "displayName": "PN118-STO001", "paused": True},
        {"id": "PN144-STO110", "sampleUID": "smp_rt", "batchId": "PN144", "displayName": "PN144-STO110"},
        {"id": "PN999-TRASH", "sampleUID": "smp_trashed", "batchId": "PN999", "displayName": "PN999-TRASH", "deletedAt": "2026-12-20T00:00:00Z"},
    ]
    for s in samples:
        _write_json(lib / "records" / "samples" / s["sampleUID"] / "sample.json", s)
    _write_json(
        lib / "index" / "library_index.json",
        {
            "version": 2,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-12-26T15:00:00Z",
            "metadataColumnOrder": [],
            "batches": [{"id": s["batchId"], "displayName": s["batchId"], "sampleKeys": [s["id"]]} for s in samples],
            "samples": samples,
        },
    )
    return lib


def test_news_export_groups_new_data_excludes_invalid_and_adds_paused_hint(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    # Active sample: two records on the same day, different angles/temps + a `beside` plot (3w signal preferred)
    _add_record(
        lib, "src_a0",
        [
            {"signal": "1w Y", "component": "y", "harmonic": 1, "temperatureK": 30.01, "xQuantity": "field"},
            {"signal": "3w X", "component": "x", "harmonic": 3, "temperatureK": 30.01, "xQuantity": "field"},
        ],
        uid="smp_active", device="0deg", measured_at="2026-12-26T10:00:00Z",
    )
    shas_a30 = _add_record(
        lib, "src_a30",
        [
            {"signal": "2w Y", "component": "y", "harmonic": 2, "temperatureK": 70.0, "xQuantity": "field"},
            {"signal": "3w X", "component": "x", "harmonic": 3, "temperatureK": 70.0, "xQuantity": "field"},
        ],
        uid="smp_active", device="30deg", measured_at="2026-12-26T14:20:00Z",
    )
    # Active sample: empty plots (unconverted), unknown test, and missing date -> all excluded
    _add_record(lib, "src_empty", [], uid="smp_active", measured_at="2026-12-25T10:00:00Z")
    _add_record(
        lib, "src_unknown",
        [{"signal": "R", "xQuantity": "field"}],
        uid="smp_active", method="unknown", measured_at="2026-12-24T10:00:00Z",
    )
    _add_record(
        lib, "src_nodate",
        [{"signal": "R", "xQuantity": "temperature"}],
        uid="smp_active", method="RT", measured_at=None,
    )
    # Paused sample: R-T and MR on same day -> includes paused notice
    _add_record(
        lib, "src_p_rt",
        [{"signal": "Bridge 1", "xQuantity": "temperature"}],
        uid="smp_paused", method="RT", device="wafer", measured_at="2026-12-25T18:00:00Z",
    )
    _add_record(
        lib, "src_p_mr",
        [{"signal": "Bridge 1", "xQuantity": "field"}],
        uid="smp_paused", method="MR", device="0deg", measured_at="2026-12-25T18:05:00Z",
    )
    # Active RT-only without image -> no thumbnail
    _add_record(
        lib, "src_rt_noimg",
        [{"signal": "Bridge 1", "xQuantity": "temperature"}],
        uid="smp_rt", method="RT", device="wafer", measured_at="2026-12-23T09:00:00Z", write_images=False,
    )
    # Trashed sample and unknown UID -> excluded
    _add_record(
        lib, "src_trash",
        [{"signal": "3w X", "component": "x", "harmonic": 3, "temperatureK": 70.0, "xQuantity": "field"}],
        uid="smp_trashed", measured_at="2026-12-26T16:00:00Z",
    )
    _add_record(
        lib, "src_ghost",
        [{"signal": "3w X", "component": "x", "harmonic": 3, "temperatureK": 70.0, "xQuantity": "field"}],
        uid="smp_nonexistent", measured_at="2026-12-26T16:00:00Z",
    )
    # Optional analysis notes
    _write_json(
        lib / "_spinlab" / "news_notes.json",
        {
            "schema": "spinlab.news-notes/v1",
            "notes": [
                {
                    "id": "n1",
                    "createdAt": "2026-12-26T14:35:00Z",
                    "message": "PN150-STO110 3ω shows possible 2-fold angular symmetry at 70 K; consider measuring 90° next.",
                    "sampleUIDs": ["smp_active", "smp_trashed"],
                    "author": "AI",
                    "basis": "70 K, 1.0 mA",
                    "thumbnail": {"src": f"./raw-plots/images/{shas_a30[1][:2]}/{shas_a30[1]}.png", "alt": "3w loop"},
                },
                {
                    "id": "n_text",
                    "createdAt": "2026-12-20T12:00:00Z",
                    "message": "PN144-STO110 R–T shows Tc near 150 K.",
                    "sampleUIDs": ["smp_rt"],
                    "author": "Jack",
                },
                {
                    "id": "n_trash_only",
                    "createdAt": "2026-12-26T15:00:00Z",
                    "message": "Should be excluded because only trashed sample.",
                    "sampleUIDs": ["smp_trashed"],
                },
                {
                    "id": "n_unsafe_thumb",
                    "createdAt": "2026-12-22T12:00:00Z",
                    "message": "Valid note whose unsafe thumbnail is stripped.",
                    "sampleUIDs": ["smp_active"],
                    "thumbnail": {"src": "./raw-plots/other.png", "alt": "bad"},
                },
            ],
        },
    )

    out = tmp_path / "public"
    res = _run_export(lib, out)
    assert res.returncode == 0, res.stdout + res.stderr

    news_path = out / "data" / "news.json"
    assert news_path.is_file()
    raw_text = news_path.read_text(encoding="utf-8")
    assert "/Users/" not in raw_text and ".lvm" not in raw_text and ".dat" not in raw_text

    news = json.loads(raw_text)
    assert news["schema"] == "spinlab.news/v1"
    assert news["generatedAt"]
    items = news["items"]
    assert [it["id"] for it in items] == [
        "note/n1",
        "newdata/smp_active/2026-12-26",
        "newdata/smp_paused/2026-12-25",
        "newdata/smp_rt/2026-12-23",
        "note/n_unsafe_thumb",
        "note/n_text",
    ]
    n1 = items[0]
    assert n1["category"] == "analysis-note"
    assert n1["author"] == "AI" and n1["basis"] == "70 K, 1.0 mA"
    assert [s["uid"] for s in n1["samples"]] == ["smp_active"]
    assert n1["thumbnail"]["src"] == f"./raw-plots/images/{shas_a30[1][:2]}/{shas_a30[1]}.png"

    a_day = items[1]
    assert a_day["category"] == "new-data"
    assert a_day["createdAt"] == "2026-12-26T14:20:00Z"
    assert a_day["message"] == "PN150-STO110 added 0° and 30° harmonic loops at 30 K and 70 K."
    assert a_day["thumbnail"]["src"].startswith("./raw-plots/images/")
    assert (out / a_day["thumbnail"]["src"].removeprefix("./")).is_file()

    p_day = items[2]
    assert p_day["samples"] == [{"uid": "smp_paused", "id": "PN118-STO001", "name": "PN118-STO001", "paused": True}]
    assert p_day["message"] == "PN118-STO001 added R–T and MR data (marked Paused, remains hidden in Library)."

    assert "thumbnail" not in items[3]
    assert items[3]["message"] == "PN144-STO110 added R–T data."
    assert "thumbnail" not in items[4]
    assert "thumbnail" not in items[5]
    assert validator.validate_output_directory(out, False, library_root=lib) == []


def test_news_notes_malformed_warns_without_failing_export(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    idx_path = lib / "index" / "library_index.json"
    idx = json.loads(idx_path.read_text(encoding="utf-8"))
    idx.pop("updatedAt", None)
    idx.pop("createdAt", None)
    _write_json(idx_path, idx)
    (lib / "_spinlab" / "news_notes.json").write_text("{not valid json", encoding="utf-8")
    out = tmp_path / "public"
    res = _run_export(lib, out)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "news_notes_unreadable" in res.stdout
    news = json.loads((out / "data" / "news.json").read_text(encoding="utf-8"))
    assert news["items"] == []
    assert news["generatedAt"] == "1970-01-01T00:00:00Z"
    assert validator.validate_output_directory(out, False, library_root=lib) == []


def test_is_safe_news_thumbnail_src_contract() -> None:
    sha = "0" * 64
    assert is_safe_news_thumbnail_src("./research/t1/updates/u1/fig.png")
    assert is_safe_news_thumbnail_src(f"./raw-plots/images/00/{sha}.png")
    for bad in (
        "./research/",
        "./research/a/../b.png",
        "./raw-plots/other.png",
        " ./research/a.png ",
        "../outside.png",
    ):
        assert not is_safe_news_thumbnail_src(bad), bad


def test_validator_rejects_invalid_news_json(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    out = tmp_path / "public"
    assert _run_export(lib, out).returncode == 0
    news_path = out / "data" / "news.json"
    base = json.loads(news_path.read_text(encoding="utf-8"))

    # Missing news.json
    news_path.unlink()
    assert any("news.json" in e for e in validator.validate_output_directory(out, False, library_root=lib))

    # Bad schema and empty generatedAt
    _write_json(news_path, {**base, "schema": "wrong/v0", "generatedAt": ""})
    errs_meta = "\n".join(validator.validate_output_directory(out, False, library_root=lib))
    assert "spinlab.news/v1" in errs_meta
    assert "generatedat" in errs_meta.lower()

    # Duplicate ID, invalid category, trashed sample, unsafe thumbnails, missing raw-plots thumbnail
    missing_sha = "0" * 64
    _write_json(
        news_path,
        {
            **base,
            "items": [
                {
                    "id": "dup",
                    "category": "new-data",
                    "createdAt": "2026-12-26T10:00:00Z",
                    "message": "ok",
                    "samples": [{"uid": "smp_trashed", "id": "PN999-TRASH", "name": "PN999-TRASH"}],
                    "thumbnail": {"src": f"./raw-plots/images/00/{missing_sha}.png", "alt": "x"},
                },
                {
                    "id": "dup",
                    "category": "verdict",
                    "createdAt": "2026-12-26T09:00:00Z",
                    "message": "bad",
                    "samples": [],
                    "thumbnail": {"src": "../outside.png", "alt": "x"},
                },
                {
                    "id": "bad_raw",
                    "category": "new-data",
                    "createdAt": "2026-12-26T08:00:00Z",
                    "message": "bad raw",
                    "samples": [],
                    "thumbnail": {"src": "./raw-plots/other.png", "alt": "x"},
                },
                {
                    "id": "bad_research",
                    "category": "analysis-note",
                    "createdAt": "2026-12-26T07:00:00Z",
                    "message": "bad research",
                    "samples": [],
                    "thumbnail": {"src": "./research/", "alt": "x"},
                },
            ],
        },
    )
    errs = validator.validate_output_directory(out, False, library_root=lib)
    joined = "\n".join(errs)
    assert "duplicate" in joined.lower()
    assert "category" in joined.lower()
    assert "smp_trashed" in joined
    assert "does not exist" in joined.lower()
    assert "items[1].thumbnail.src" in joined
    assert "items[2].thumbnail.src" in joined
    assert "items[3].thumbnail.src" in joined


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_short_message_news_in_real_chrome_desktop_and_phone(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    shas = _add_record(
        lib, "src_a",
        [{"signal": "3w X", "component": "x", "harmonic": 3, "temperatureK": 70.0, "xQuantity": "field"}],
        uid="smp_active", device="0deg", measured_at="2026-12-26T14:20:00Z",
    )
    _add_record(
        lib, "src_p",
        [{"signal": "Bridge 1", "xQuantity": "temperature"}],
        uid="smp_paused", method="RT", device="wafer", measured_at="2026-12-25T18:05:00Z",
    )
    _write_json(
        lib / "_spinlab" / "news_notes.json",
        {
            "schema": "spinlab.news-notes/v1",
            "notes": [
                {
                    "id": "n1",
                    "createdAt": "2026-12-26T14:35:00Z",
                    "message": "PN150-STO110 3ω shows possible 2-fold angular symmetry at 70 K; consider measuring 90° next.",
                    "sampleUIDs": ["smp_active"],
                    "author": "AI",
                    "basis": "70 K, 1.0 mA",
                    "thumbnail": {"src": f"./raw-plots/images/{shas[0][:2]}/{shas[0]}.png", "alt": "3w loop"},
                },
                {
                    "id": "n2",
                    "createdAt": "2026-12-20T12:00:00Z",
                    "message": "PN144-STO110 R–T shows Tc near 150 K across 0° and 30° devices.",
                    "sampleUIDs": ["smp_rt"],
                    "author": "Jack",
                },
            ],
        },
    )
    out = tmp_path / "public"
    assert _run_export(lib, out).returncode == 0
    # Add one legacy Research report to verify folding + opening the original report unchanged (with AI draft badge).
    upd_dir = out / "research" / "top_demo" / "updates" / "upd_1"
    (upd_dir / "figures").mkdir(parents=True, exist_ok=True)
    (upd_dir / "figures" / "fig1.png").write_bytes(PNG)
    _write_json(
        out / "research" / "index.json",
        {
            "schema": "spinlab.research-index/v1",
            "generatedAt": "2026-12-22T10:00:00Z",
            "topics": [
                {
                    "id": "top_demo",
                    "title": "SRO STO(110) 3ω study",
                    "question": "Does 3ω depend on angle?",
                    "updates": [
                        {
                            "id": "upd_1",
                            "createdAt": "2026-12-22T10:00:00Z",
                            "kind": "newMeasurement",
                            "title": "SRO STO(110) 3ω angular comparison — Dec 2026",
                            "summary": "Long report summary that must not sprawl on News.",
                        }
                    ],
                }
            ],
        },
    )
    _write_json(
        out / "research" / "top_demo" / "topic.json",
        {
            "schema": "spinlab.research-topic/v1",
            "id": "top_demo",
            "title": "SRO STO(110) 3ω study",
            "question": "Does 3ω depend on angle?",
            "createdAt": "2026-12-22T10:00:00Z",
            "updateIDs": ["upd_1"],
        },
    )
    _write_json(
        out / "research" / "top_demo" / "status.json",
        {"schema": "spinlab.research-status/v1", "checkedAt": "2026-12-22T10:00:00Z", "datasets": {}},
    )
    _write_json(
        upd_dir / "update.json",
        {
            "schema": "spinlab.research-update/v1",
            "id": "upd_1",
            "topicID": "top_demo",
            "createdAt": "2026-12-22T10:00:00Z",
            "kind": "newMeasurement",
            "title": "SRO STO(110) 3ω angular comparison — Dec 2026",
            "summary": "Long report summary that must not sprawl on News.",
            "author": {"kind": "agent", "name": "test"},
            "appVersion": "7.58.0",
            "claims": [],
            "evidence": [],
            "figures": [
                {
                    "id": "fig1",
                    "kind": "loopOverlay",
                    "view": "processed",
                    "image": "figures/fig1.png",
                    "caption": "Key figure",
                    "featured": True,
                    "temperatureK": 70,
                    "harmonic": 3,
                    "sampleUID": "smp_active",
                    "devices": ["0deg"],
                    "datasets": [],
                }
            ],
            "coverage": [],
            "samples": [{"uid": "smp_active", "webSampleID": "PN150-STO110", "name": "PN150-STO110"}],
            "inputs": {"selected": 0, "analyzed": 0, "excluded": 0, "failed": 0, "items": []},
        },
    )
    captures = Path(os.environ.get("SPINLAB_NEWS_CAPTURES", tmp_path / "captures"))
    result = subprocess.run(
        [shutil.which("node"), str(SCRIPTS / "tests" / "news_browser.mjs"), str(out), str(captures)],
        capture_output=True,
        text=True,
        timeout=180,
        env={**os.environ, "SPINLAB_CHROME": page_check.find_chrome()},
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.count("ok   desktop:") == result.stdout.count("ok   phone:") >= 5
