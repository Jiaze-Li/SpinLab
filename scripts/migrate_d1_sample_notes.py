#!/usr/bin/env python3
"""Freeze-first lossless migration tool for legacy D1 `sample_notes` -> `sample.json.notes`.

Safety guarantees:
1. Never drops or modifies historical D1 `sample_notes` rows.
2. Enforces freeze -> drain -> immutable backup -> provenance verification -> formal Swift write:
   - Backup refuses to overwrite any existing backup file and is marked read-only (0444).
   - Backup must certify `frozen: true`, `drained: true`, and `in_flight_writes == 0`.
3. Matches by exact unique identity (`sampleUID`, `id`, `legacySampleKey`) AND verifies source
   Library provenance (either globally unique `smp_<32-hex>` matching `sampleUID`, or explicit
   operator manifest for the target `libraryId`); unverified-source rows stay in manual review.
4. Compares normalized (`\\r\\n` -> `\\n`) text against formal `sample.notes` (including explicit `""`)
   and legacy `metadata["note"]` (never joining `metadata["purpose"]`).
5. Never writes `sample.json` from Python: `--apply` dispatches a verified plan to Swift's
   `LibraryNoteMigrationRunner` (`LibraryWriteLease` + `LibraryNoteService.setNote`).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sqlite3
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

SMP_UID_RE = re.compile(r"^smp_[0-9a-f]{32}$")


def normalize_note(text: str) -> str:
    return text.replace("\r\n", "\n")


def sha256_bytes(data: bytes) -> str:
    return f"sha256:{hashlib.sha256(data).hexdigest()}"


def sha256_text(text: str) -> str:
    return sha256_bytes(normalize_note(text).encode("utf-8"))


def read_json(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def write_json_atomic(path: Path, payload: Any, *, exclusive_readonly: bool = False) -> None:
    if exclusive_readonly and path.exists():
        raise FileExistsError(f"Immutable backup already exists and will not be overwritten: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    tmp.replace(path)
    if exclusive_readonly:
        path.chmod(0o444)


def export_sqlite_backup(sqlite_path: Path, backup_out: Path, *, frozen_confirmed: bool) -> dict[str, Any]:
    if not frozen_confirmed:
        raise RuntimeError("Refusing backup: --frozen-confirmed is required to certify freeze & drain.")
    if backup_out.exists():
        raise FileExistsError(f"Immutable backup already exists and will not be overwritten: {backup_out}")
    conn = sqlite3.connect(str(sqlite_path))
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(
            "SELECT sample_id, note_text, updated_at FROM sample_notes ORDER BY sample_id ASC"
        ).fetchall()
    finally:
        conn.close()
    records = [
        {
            "sample_id": str(row["sample_id"]),
            "note_text": str(row["note_text"]),
            "updated_at": str(row["updated_at"]),
        }
        for row in rows
    ]
    payload = {
        "schemaVersion": 1,
        "source": "sample_notes",
        "frozen": True,
        "drained": True,
        "in_flight_writes": 0,
        "exported_at": datetime.now(timezone.utc).isoformat(),
        "rowCount": len(records),
        "rowsSha256": sha256_bytes(
            json.dumps(records, ensure_ascii=False, sort_keys=True).encode("utf-8")
        ),
        "rows": records,
    }
    write_json_atomic(backup_out, payload, exclusive_readonly=True)
    return payload


def load_backup_rows(backup_path: Path) -> tuple[list[dict[str, str]], str]:
    raw = backup_path.read_bytes()
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict) or not isinstance(data.get("rows"), list):
        raise RuntimeError(f"Unsupported backup format in {backup_path}")
    if data.get("frozen") is not True or data.get("drained") is not True or data.get("in_flight_writes", 0) != 0:
        raise RuntimeError(
            f"Backup {backup_path} does not certify freeze + in-flight write drain "
            "(requires frozen=true, drained=true, in_flight_writes=0)."
        )
    rows = data["rows"]
    declared_count = data.get("rowCount")
    if isinstance(declared_count, bool) or not isinstance(declared_count, int) or declared_count != len(rows):
        raise RuntimeError(
            f"Backup {backup_path} rowCount integrity check failed: "
            f"declared rowCount={declared_count!r}, actual len(rows)={len(rows)}."
        )
    if "rowsSha256" in data:
        expected_sha = sha256_bytes(
            json.dumps(rows, ensure_ascii=False, sort_keys=True).encode("utf-8")
        )
        if data.get("rowsSha256") != expected_sha:
            raise RuntimeError(
                f"Backup {backup_path} rowsSha256 integrity check failed: "
                f"declared={data.get('rowsSha256')!r}, computed={expected_sha!r}."
            )
    normalized_rows: list[dict[str, str]] = []
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("sample_id"), str) or not isinstance(row.get("note_text"), str):
            raise RuntimeError(f"Invalid row in backup {backup_path}: {row!r}")
        normalized_rows.append(
            {
                "sample_id": row["sample_id"].strip(),
                "note_text": row["note_text"],
                "updated_at": str(row.get("updated_at") or ""),
            }
        )
    return normalized_rows, sha256_bytes(raw)


def load_verified_source_ids(manifest_path: Path | None, target_library_id: str) -> set[str]:
    if manifest_path is None:
        return set()
    data = read_json(manifest_path)
    if not isinstance(data, dict) or data.get("libraryId") != target_library_id:
        raise RuntimeError(
            f"Verified source manifest libraryId mismatch: expected '{target_library_id}', got {data.get('libraryId')!r}"
        )
    raw_ids = data.get("verifiedSampleIds")
    if not isinstance(raw_ids, list) or not all(isinstance(x, str) for x in raw_ids):
        raise RuntimeError(f"Invalid verifiedSampleIds in {manifest_path}")
    return {x.strip() for x in raw_ids if x.strip()}


def load_library_samples(library_root: Path) -> tuple[str, list[tuple[Path, dict[str, Any]]]]:
    identity_path = library_root / "_spinlab" / "library_identity.json"
    if not identity_path.exists():
        raise RuntimeError(f"Missing _spinlab/library_identity.json at {library_root}")
    identity = read_json(identity_path)
    library_id = identity.get("libraryId") if isinstance(identity, dict) else None
    if not isinstance(library_id, str) or not library_id.strip():
        raise RuntimeError(f"Invalid libraryId in {identity_path}")

    layout_path = library_root / "_spinlab" / "layout_version.json"
    layout_version = 1
    if layout_path.exists():
        layout_data = read_json(layout_path)
        layout_version = int(layout_data.get("version", 1))

    if layout_version == 2:
        sample_files = sorted((library_root / "records" / "samples").glob("*/sample.json"))
    else:
        sample_files = sorted((library_root / "batches").glob("*/samples/*/sample.json"))

    samples: list[tuple[Path, dict[str, Any]]] = []
    for path in sample_files:
        data = read_json(path)
        if not isinstance(data, dict):
            raise RuntimeError(f"Sample file is not a JSON object: {path}")
        if data.get("deletedAt") is not None:
            continue
        samples.append((path, data))
    return library_id.strip(), samples


def index_samples_by_identity(
    samples: list[tuple[Path, dict[str, Any]]],
) -> dict[str, list[tuple[Path, dict[str, Any]]]]:
    mapping: dict[str, list[tuple[Path, dict[str, Any]]]] = {}
    for path, sample in samples:
        keys = set()
        for field in ("sampleUID", "id", "legacySampleKey"):
            val = sample.get(field)
            if isinstance(val, str) and val.strip():
                keys.add(val.strip())
        for key in keys:
            mapping.setdefault(key, []).append((path, sample))
    return mapping


def _baseline_notes_for_sample(sample: dict[str, Any]) -> str:
    formal = sample.get("notes")
    if isinstance(formal, str):
        return normalize_note(formal)
    meta = sample.get("metadata") if isinstance(sample.get("metadata"), dict) else {}
    legacy = meta.get("note") if isinstance(meta.get("note"), str) else None
    return normalize_note(legacy.strip()) if legacy is not None else ""


def _invoke_swift_migration(
    *,
    library_root: Path,
    library_id: str,
    plan_entries: list[dict[str, Any]],
    swift_runner: Path | None,
    repo_root: Path,
) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="spinlab-note-plan-") as tmp_dir:
        tmp_path = Path(tmp_dir)
        plan_path = tmp_path / "plan.json"
        result_path = tmp_path / "result.json"
        write_json_atomic(
            plan_path,
            {
                "schemaVersion": 1,
                "libraryId": library_id,
                "entries": plan_entries,
            },
        )
        if swift_runner is not None:
            cmd = [str(swift_runner)]
        else:
            cmd = ["swift", "run", "--package-path", str(repo_root), "SpinLabApp"]
        cmd += [
            "--migrate-d1-notes",
            "--library-root",
            str(library_root),
            "--expected-library-id",
            library_id,
            "--plan-json",
            str(plan_path),
            "--result-out",
            str(result_path),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            raise RuntimeError(
                f"Formal Swift migration failed (exit {proc.returncode}): {proc.stderr or proc.stdout}"
            )
        return read_json(result_path)


def reconcile_and_optionally_apply(
    *,
    library_root: Path,
    backup_path: Path,
    expected_library_id: str | None = None,
    verified_source_manifest: Path | None = None,
    apply_changes: bool = False,
    swift_runner: Path | None = None,
    repo_root: Path | None = None,
) -> dict[str, Any]:
    rows, backup_sha = load_backup_rows(backup_path)
    library_id, samples = load_library_samples(library_root)
    if expected_library_id and library_id != expected_library_id:
        raise RuntimeError(
            f"Target libraryId mismatch: expected '{expected_library_id}', found '{library_id}'"
        )
    verified_source_ids = load_verified_source_ids(verified_source_manifest, library_id)

    by_identity = index_samples_by_identity(samples)
    report: dict[str, Any] = {
        "schemaVersion": 1,
        "libraryId": library_id,
        "backupSha256": backup_sha,
        "applyRequested": apply_changes,
        "counts": {
            "totalD1Rows": len(rows),
            "identical": 0,
            "importCandidate": 0,
            "applied": 0,
            "emptyD1Noop": 0,
            "conflict": 0,
            "conflictExplicitEmpty": 0,
            "conflictLegacyMetadata": 0,
            "unverifiedSource": 0,
            "orphan": 0,
            "ambiguous": 0,
        },
        "imports": [],
        "conflicts": [],
        "unverifiedSources": [],
        "orphans": [],
        "ambiguous": [],
    }

    plan_entries: list[dict[str, Any]] = []

    for row in rows:
        sid = row["sample_id"]
        d1_raw = row["note_text"]
        d1_norm = normalize_note(d1_raw)
        matches = by_identity.get(sid, [])

        if len(matches) == 0:
            report["counts"]["orphan"] += 1
            report["orphans"].append(
                {
                    "sample_id": sid,
                    "d1_note_text": d1_raw,
                    "d1_updated_at": row["updated_at"],
                }
            )
            continue

        if len(matches) > 1:
            report["counts"]["ambiguous"] += 1
            report["ambiguous"].append(
                {
                    "sample_id": sid,
                    "d1_note_text": d1_raw,
                    "matched_sample_paths": [str(p) for p, _ in matches],
                }
            )
            continue

        sample_path, sample = matches[0]
        is_globally_unique_uid = bool(SMP_UID_RE.match(sid)) and sample.get("sampleUID") == sid
        if not is_globally_unique_uid and sid not in verified_source_ids:
            report["counts"]["unverifiedSource"] += 1
            report["unverifiedSources"].append(
                {
                    "sample_id": sid,
                    "sample_uid": sample.get("sampleUID"),
                    "sample_path": str(sample_path),
                    "d1_note_text": d1_raw,
                    "d1_updated_at": row["updated_at"],
                    "reason": "source_library_unverified",
                }
            )
            continue

        formal_notes = sample.get("notes")
        meta = sample.get("metadata") if isinstance(sample.get("metadata"), dict) else {}
        legacy_meta_note = meta.get("note") if isinstance(meta.get("note"), str) else None
        legacy_meta_norm = normalize_note(legacy_meta_note.strip()) if legacy_meta_note is not None else None

        if formal_notes is not None:
            if not isinstance(formal_notes, str):
                raise RuntimeError(f"Invalid non-string notes in {sample_path}")
            formal_norm = normalize_note(formal_notes)
            if formal_norm == d1_norm:
                report["counts"]["identical"] += 1
                continue
            if formal_norm == "":
                report["counts"]["conflictExplicitEmpty"] += 1
                report["conflicts"].append(
                    {
                        "kind": "explicit_empty_on_formal_notes",
                        "sample_id": sid,
                        "sample_uid": sample.get("sampleUID"),
                        "sample_path": str(sample_path),
                        "formal_notes": formal_notes,
                        "d1_note_text": d1_raw,
                        "d1_updated_at": row["updated_at"],
                    }
                )
            else:
                report["counts"]["conflict"] += 1
                report["conflicts"].append(
                    {
                        "kind": "formal_notes_differs",
                        "sample_id": sid,
                        "sample_uid": sample.get("sampleUID"),
                        "sample_path": str(sample_path),
                        "formal_notes": formal_notes,
                        "d1_note_text": d1_raw,
                        "d1_updated_at": row["updated_at"],
                    }
                )
            continue

        if legacy_meta_norm is not None and legacy_meta_norm != d1_norm:
            report["counts"]["conflictLegacyMetadata"] += 1
            report["conflicts"].append(
                {
                    "kind": "legacy_metadata_note_differs",
                    "sample_id": sid,
                    "sample_uid": sample.get("sampleUID"),
                    "sample_path": str(sample_path),
                    "legacy_metadata_note": legacy_meta_note,
                    "d1_note_text": d1_raw,
                    "d1_updated_at": row["updated_at"],
                }
            )
            continue

        if d1_norm == "":
            report["counts"]["emptyD1Noop"] += 1
            continue

        baseline_text = _baseline_notes_for_sample(sample)
        expected_hash = sha256_text(baseline_text)
        notes_digest = sha256_text(d1_norm)
        report["counts"]["importCandidate"] += 1
        entry = {
            "sample_id": sid,
            "sample_uid": sample.get("sampleUID"),
            "sample_path": str(sample_path),
            "expected_notes_hash": expected_hash,
            "imported_notes": d1_norm,
            "notes_sha256": notes_digest,
            "applied": False,
        }
        report["imports"].append(entry)
        plan_entries.append(
            {
                "sample_id": sid,
                "sample_uid": sample.get("sampleUID"),
                "expected_notes_hash": expected_hash,
                "imported_notes": d1_norm,
                "notes_sha256": notes_digest,
            }
        )

    if apply_changes and plan_entries:
        swift_result = _invoke_swift_migration(
            library_root=library_root,
            library_id=library_id,
            plan_entries=plan_entries,
            swift_runner=swift_runner,
            repo_root=repo_root or Path(__file__).resolve().parents[1],
        )
        conflict_ids = {c["sample_id"]: c["reason"] for c in swift_result.get("conflicts", [])}
        report["counts"]["applied"] = int(swift_result.get("appliedCount", 0))
        for item in report["imports"]:
            if item["sample_id"] in conflict_ids:
                item["applied"] = False
                report["counts"]["conflict"] += 1
                report["conflicts"].append(
                    {
                        "kind": conflict_ids[item["sample_id"]],
                        "sample_id": item["sample_id"],
                        "sample_uid": item["sample_uid"],
                        "sample_path": item["sample_path"],
                        "d1_note_text": item["imported_notes"],
                    }
                )
            else:
                item["applied"] = True

    return report


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Freeze-first lossless D1 sample_notes migration & reconciliation tool."
    )
    parser.add_argument("--library-root", type=Path, help="Path to target SpinLab Library root")
    parser.add_argument("--backup-json", required=True, type=Path, help="Path to immutable D1 backup JSON")
    parser.add_argument("--from-sqlite", type=Path, help="Optional local Wrangler SQLite DB to export backup from")
    parser.add_argument("--frozen-confirmed", action="store_true", help="Certify freeze & drain for --from-sqlite")
    parser.add_argument("--expected-library-id", help="Expected _spinlab/library_identity.json libraryId")
    parser.add_argument("--verified-source-manifest", type=Path, help="Manifest of verified source sample_ids for this libraryId")
    parser.add_argument("--swift-runner", type=Path, help="Optional prebuilt SpinLabApp binary path")
    parser.add_argument("--report-out", type=Path, help="Path to write JSON reconciliation report")
    parser.add_argument("--apply", action="store_true", help="Apply verified conflict-free imports via Swift formal boundary")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.from_sqlite:
        export_sqlite_backup(
            args.from_sqlite.expanduser().resolve(),
            args.backup_json.expanduser().resolve(),
            frozen_confirmed=bool(args.frozen_confirmed),
        )
        if not args.library_root:
            return 0

    if not args.library_root:
        print("--library-root is required for reconciliation", file=sys.stderr)
        return 2

    report = reconcile_and_optionally_apply(
        library_root=args.library_root.expanduser().resolve(),
        backup_path=args.backup_json.expanduser().resolve(),
        expected_library_id=args.expected_library_id,
        verified_source_manifest=args.verified_source_manifest.expanduser().resolve() if args.verified_source_manifest else None,
        apply_changes=bool(args.apply),
        swift_runner=args.swift_runner.expanduser().resolve() if args.swift_runner else None,
    )
    if args.report_out:
        write_json_atomic(args.report_out.expanduser().resolve(), report)
    else:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
