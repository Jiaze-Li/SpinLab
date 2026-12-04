from __future__ import annotations

import json
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import migrate_d1_sample_notes as migrator

REPO_ROOT = Path(__file__).resolve().parents[2]


def _write_sample(lib: Path, uid: str, sample_id: str, **extra: object) -> Path:
    sample_dir = lib / "records" / "samples" / uid
    sample_dir.mkdir(parents=True, exist_ok=True)
    payload = {
        "id": sample_id,
        "displayName": sample_id,
        "batchId": "PN100",
        "substrateRaw": "STO(001)",
        "substrateDisplay": "STO(001)",
        "substrateTokens": ["STO", "001"],
        "substrateTags": ["STO"],
        "metadata": {},
        "orderedMetadata": [],
        "numericTags": {},
        "numericDisplay": {},
        "updatedAt": "2026-12-03T00:00:00Z",
        "sampleUID": uid,
        "legacySampleKey": sample_id,
        "origin": "native",
        **extra,
    }
    path = sample_dir / "sample.json"
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    return path


def test_freeze_first_lossless_d1_migration(tmp_path: Path) -> None:
    lib = tmp_path / "synth-lib"
    (lib / "_spinlab").mkdir(parents=True)
    (lib / "records" / "batches" / "PN100").mkdir(parents=True)
    (lib / "_spinlab" / "layout_version.json").write_text(json.dumps({"version": 2}), encoding="utf-8")
    (lib / "_spinlab" / "library_identity.json").write_text(
        json.dumps({"schemaVersion": 1, "libraryId": "lib-phase3-test", "createdAt": "2026-12-03T00:00:00Z"}),
        encoding="utf-8",
    )

    p_identical = _write_sample(lib, "smp_11111111111111111111111111111111", "PN100 - Identical", notes="Same\nLine2")
    p_blank = _write_sample(
        lib,
        "smp_22222222222222222222222222222222",
        "PN100 - Blank",
        metadata={"purpose": "Hall", "note": "From D1 中文"},
    )
    p_cleared = _write_sample(lib, "smp_33333333333333333333333333333333", "PN100 - Cleared", notes="")
    p_conflict = _write_sample(lib, "smp_44444444444444444444444444444444", "PN100 - Conflict", notes="Desktop version")
    p_unverified = _write_sample(lib, "smp_77777777777777777777777777777777", "PN100 - Unverified")
    _write_sample(lib, "smp_55555555555555555555555555555555", "PN100 - AmbigA", legacySampleKey="DUP_KEY")
    _write_sample(lib, "smp_66666666666666666666666666666666", "PN100 - AmbigB", legacySampleKey="DUP_KEY")

    (lib / "records" / "batches" / "PN100" / "batch.json").write_text(
        json.dumps({
            "id": "PN100",
            "displayName": "PN100",
            "sheetName": "PN100",
            "metadata": {},
            "numericTags": {},
            "numericDisplay": {},
            "sampleKeys": [
                "PN100 - Identical",
                "PN100 - Blank",
                "PN100 - Cleared",
                "PN100 - Conflict",
                "PN100 - Unverified",
                "PN100 - AmbigA",
                "PN100 - AmbigB",
            ],
            "updatedAt": "2026-12-03T00:00:00Z",
        }),
        encoding="utf-8",
    )
    (lib / "index").mkdir(parents=True)
    (lib / "index" / "library_index.json").write_text(
        json.dumps({
            "version": 2,
            "batches": [json.loads((lib / "records" / "batches" / "PN100" / "batch.json").read_text(encoding="utf-8"))],
            "samples": [
                json.loads(p.read_text(encoding="utf-8"))
                for p in sorted((lib / "records" / "samples").glob("*/sample.json"))
            ],
            "metadataColumnOrder": [],
        }),
        encoding="utf-8",
    )

    manifest_path = tmp_path / "verified_sources.json"
    manifest_path.write_text(
        json.dumps({
            "libraryId": "lib-phase3-test",
            "verifiedSampleIds": [
                "PN100 - Blank",
                "PN100 - Cleared",
                "PN100 - Conflict",
            ],
        }),
        encoding="utf-8",
    )

    db_path = tmp_path / "d1.sqlite"
    conn = sqlite3.connect(str(db_path))
    conn.execute("CREATE TABLE sample_notes (sample_id TEXT PRIMARY KEY, note_text TEXT NOT NULL, updated_at TEXT NOT NULL)")
    rows = [
        ("smp_11111111111111111111111111111111", "Same\r\nLine2", "2026-12-01T00:00:00Z"),
        ("PN100 - Blank", "From D1 中文", "2026-12-01T00:00:00Z"),
        ("PN100 - Cleared", "Old D1 note should not resurrect", "2026-12-01T00:00:00Z"),
        ("PN100 - Conflict", "D1 version", "2026-12-01T00:00:00Z"),
        ("PN100 - Unverified", "Unverified source library note", "2026-12-01T00:00:00Z"),
        ("DUP_KEY", "Ambiguous text", "2026-12-01T00:00:00Z"),
        ("ORPHAN-999", "Orphan text", "2026-12-01T00:00:00Z"),
    ]
    conn.executemany("INSERT INTO sample_notes VALUES (?, ?, ?)", rows)
    conn.commit()
    conn.close()

    backup_json = tmp_path / "backup.json"
    # Backup must fail without freeze confirmation
    with pytest.raises(RuntimeError, match="frozen-confirmed"):
        migrator.export_sqlite_backup(db_path, backup_json, frozen_confirmed=False)

    backup = migrator.export_sqlite_backup(db_path, backup_json, frozen_confirmed=True)
    assert backup["rowCount"] == 7
    assert backup["frozen"] is True
    assert backup["drained"] is True
    assert backup["rowsSha256"].startswith("sha256:")

    # Immutable backup refuses overwrite
    with pytest.raises(FileExistsError):
        migrator.export_sqlite_backup(db_path, backup_json, frozen_confirmed=True)

    # Unfrozen backup JSON is rejected
    unfrozen_backup = tmp_path / "unfrozen.json"
    unfrozen_backup.write_text(json.dumps({"rows": [], "frozen": False, "drained": True, "rowCount": 0}), encoding="utf-8")
    with pytest.raises(RuntimeError, match="freeze"):
        migrator.reconcile_and_optionally_apply(library_root=lib, backup_path=unfrozen_backup)

    # Backup missing rowCount or with mismatched rowCount / rowsSha256 is rejected even if frozen=True
    missing_count_backup = tmp_path / "missing_count.json"
    missing_count_backup.write_text(json.dumps({"rows": [], "frozen": True, "drained": True}), encoding="utf-8")
    with pytest.raises(RuntimeError, match="rowCount"):
        migrator.reconcile_and_optionally_apply(library_root=lib, backup_path=missing_count_backup)

    mismatch_count_backup = tmp_path / "mismatch_count.json"
    mismatch_count_backup.write_text(
        json.dumps({
            "rows": [{"sample_id": "smp_1", "note_text": "x", "updated_at": ""}],
            "frozen": True,
            "drained": True,
            "rowCount": 99,
        }),
        encoding="utf-8",
    )
    with pytest.raises(RuntimeError, match="rowCount"):
        migrator.reconcile_and_optionally_apply(library_root=lib, backup_path=mismatch_count_backup)

    bad_sha_backup = tmp_path / "bad_sha.json"
    bad_sha_backup.write_text(
        json.dumps({
            "rows": [{"sample_id": "smp_1", "note_text": "x", "updated_at": ""}],
            "frozen": True,
            "drained": True,
            "rowCount": 1,
            "rowsSha256": "sha256:0000",
        }),
        encoding="utf-8",
    )
    with pytest.raises(RuntimeError, match="rowsSha256"):
        migrator.reconcile_and_optionally_apply(library_root=lib, backup_path=bad_sha_backup)

    # Dry-run does not mutate sample.json; unverified source stays in unverifiedSources
    dry_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        verified_source_manifest=manifest_path,
        apply_changes=False,
    )
    assert dry_report["counts"]["totalD1Rows"] == 7
    assert dry_report["counts"]["identical"] == 1
    assert dry_report["counts"]["importCandidate"] == 1
    assert dry_report["counts"]["applied"] == 0
    assert dry_report["counts"]["conflictExplicitEmpty"] == 1
    assert dry_report["counts"]["conflict"] == 1
    assert dry_report["counts"]["unverifiedSource"] == 1
    assert dry_report["counts"]["orphan"] == 1
    assert dry_report["counts"]["ambiguous"] == 1
    assert "notes" not in json.loads(p_blank.read_text(encoding="utf-8"))

    # Build SpinLabApp once and pass --swift-runner to verify formal Swift write boundary
    build_proc = subprocess.run(["swift", "build"], cwd=REPO_ROOT, capture_output=True, text=True, check=False)
    assert build_proc.returncode == 0, build_proc.stderr
    bin_path_proc = subprocess.run(
        ["swift", "build", "--show-bin-path"], cwd=REPO_ROOT, capture_output=True, text=True, check=True
    )
    swift_bin = Path(bin_path_proc.stdout.strip()) / "SpinLabApp"

    apply_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        verified_source_manifest=manifest_path,
        apply_changes=True,
        swift_runner=swift_bin,
    )
    assert apply_report["counts"]["applied"] == 1
    assert json.loads(p_blank.read_text(encoding="utf-8"))["notes"] == "From D1 中文"
    assert "notes" not in json.loads(p_unverified.read_text(encoding="utf-8"))
    assert json.loads(p_cleared.read_text(encoding="utf-8"))["notes"] == ""
    assert json.loads(p_conflict.read_text(encoding="utf-8"))["notes"] == "Desktop version"
    assert json.loads(p_identical.read_text(encoding="utf-8"))["notes"] == "Same\nLine2"

    # Re-running is idempotent
    rerun_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        verified_source_manifest=manifest_path,
        apply_changes=True,
        swift_runner=swift_bin,
    )
    assert rerun_report["counts"]["identical"] == 2
    assert rerun_report["counts"]["applied"] == 0

    # Wrong libraryId fails closed
    with pytest.raises(RuntimeError, match="Target libraryId mismatch"):
        migrator.reconcile_and_optionally_apply(
            library_root=lib,
            backup_path=backup_json,
            expected_library_id="wrong-lib",
            apply_changes=False,
        )

    # Historical SQLite table untouched
    conn = sqlite3.connect(str(db_path))
    assert conn.execute("SELECT COUNT(*) FROM sample_notes").fetchone()[0] == 7
    conn.close()
