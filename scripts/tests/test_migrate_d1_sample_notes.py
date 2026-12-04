from __future__ import annotations

import json
import sqlite3
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import migrate_d1_sample_notes as migrator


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
    (lib / "_spinlab" / "layout_version.json").write_text(json.dumps({"version": 2}), encoding="utf-8")
    (lib / "_spinlab" / "library_identity.json").write_text(
        json.dumps({"schemaVersion": 1, "libraryId": "lib-phase3-test"}), encoding="utf-8"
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
    _write_sample(lib, "smp_55555555555555555555555555555555", "PN100 - AmbigA", legacySampleKey="DUP_KEY")
    _write_sample(lib, "smp_66666666666666666666666666666666", "PN100 - AmbigB", legacySampleKey="DUP_KEY")

    db_path = tmp_path / "d1.sqlite"
    conn = sqlite3.connect(str(db_path))
    conn.execute("CREATE TABLE sample_notes (sample_id TEXT PRIMARY KEY, note_text TEXT NOT NULL, updated_at TEXT NOT NULL)")
    rows = [
        ("smp_11111111111111111111111111111111", "Same\r\nLine2", "2026-12-01T00:00:00Z"),
        ("PN100 - Blank", "From D1 中文", "2026-12-01T00:00:00Z"),
        ("PN100 - Cleared", "Old D1 note should not resurrect", "2026-12-01T00:00:00Z"),
        ("PN100 - Conflict", "D1 version", "2026-12-01T00:00:00Z"),
        ("DUP_KEY", "Ambiguous text", "2026-12-01T00:00:00Z"),
        ("ORPHAN-999", "Orphan text", "2026-12-01T00:00:00Z"),
    ]
    conn.executemany("INSERT INTO sample_notes VALUES (?, ?, ?)", rows)
    conn.commit()
    conn.close()

    backup_json = tmp_path / "backup.json"
    backup = migrator.export_sqlite_backup(db_path, backup_json)
    assert backup["rowCount"] == 6
    assert backup["rowsSha256"].startswith("sha256:")

    # Dry-run does not mutate sample.json
    dry_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        apply_changes=False,
    )
    assert dry_report["counts"]["totalD1Rows"] == 6
    assert dry_report["counts"]["identical"] == 1
    assert dry_report["counts"]["importCandidate"] == 1
    assert dry_report["counts"]["applied"] == 0
    assert dry_report["counts"]["conflictExplicitEmpty"] == 1
    assert dry_report["counts"]["conflict"] == 1
    assert dry_report["counts"]["orphan"] == 1
    assert dry_report["counts"]["ambiguous"] == 1
    assert "notes" not in json.loads(p_blank.read_text(encoding="utf-8"))

    # Apply mutates only verified conflict-free blank-formal-note sample
    apply_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        apply_changes=True,
    )
    assert apply_report["counts"]["applied"] == 1
    assert json.loads(p_blank.read_text(encoding="utf-8"))["notes"] == "From D1 中文"
    assert json.loads(p_cleared.read_text(encoding="utf-8"))["notes"] == ""
    assert json.loads(p_conflict.read_text(encoding="utf-8"))["notes"] == "Desktop version"
    assert json.loads(p_identical.read_text(encoding="utf-8"))["notes"] == "Same\nLine2"

    # Re-running is idempotent
    rerun_report = migrator.reconcile_and_optionally_apply(
        library_root=lib,
        backup_path=backup_json,
        expected_library_id="lib-phase3-test",
        apply_changes=True,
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
    assert conn.execute("SELECT COUNT(*) FROM sample_notes").fetchone()[0] == 6
    conn.close()
