#!/usr/bin/env python3
"""Independent check of a V1 -> V2 migration (design-11 §3.2), written apart from the Swift tool.

Compares a V1 Library with the V2 copy the migration built from it, reading both read-only:
Samples (UID set, sample.json bytes, Trash), Batches (records minus the structural member list,
membership rebuilt from the Samples), the carried Library-level files, every raw file against its
Source (one Source per file, right Sample, sha256 of file, record and payload), the context each
Source got from its sidecar (workflow, origin, conditions, channels, original path, file name),
Datasets (exactly one Source each), the 3ω dispositions, pending operations and SQLite integrity.

Prints counts only, so the output can be posted. Every difference with names and paths goes to
--detail-out, a local file. Exit 0 only when there is no difference.

Usage: python3 -I reconcile.py --v1 <V1 Library> --v2 <V2 copy> --report <migration_report-*.json>
                              [--dispositions <list.json>] --detail-out <local file>
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path

CARRIED = ["_spinlab/library_identity.json", "_spinlab/result_definitions.json", "_spinlab/condition_aliases.json"]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def children(path: Path):
    if not path.is_dir():
        return []
    return sorted((p for p in path.iterdir() if p.name != ".DS_Store"), key=lambda p: p.name)


def all_files(path: Path):
    out = []
    for p in children(path):
        if p.is_dir():
            out += all_files(p)
        else:
            out.append(p)
    return out


# ---------- V1 side (mirrors V1LibraryScanner's folder rules, not its code) ----------

def v1_batch_dirs(root: Path):
    for entry in children(root / "batches"):
        if not entry.is_dir():
            continue
        if (entry / "batch.json").exists():
            yield entry
        else:
            for nested in children(entry):
                if nested.is_dir():
                    yield nested


def trimmed(value):
    if not isinstance(value, str):
        return None
    t = value.strip()
    return t or None


def sidecar_context(sidecar: dict):
    """What the builder derives from a sidecar: workflow, origin, conditions {k: (value, origin)}, legacy path."""
    version = sidecar.get("version", 1)
    workflow_raw = sidecar.get("workflow") or ""
    if isinstance(version, int) and version >= 2:
        auto = trimmed(sidecar.get("autoDetectedWorkflow")) or workflow_raw
        override = trimmed(sidecar.get("workflowOverride"))
        source = sidecar.get("workflowSource") or ("manual" if override else "auto")
        rule_conditions = {k: (v or {}).get("value", "") for k, v in ((sidecar.get("ruleSnapshot") or {}).get("fields") or {}).get("conditions", {}).items()}
        overrides = {k: (v or {}).get("value", "") for k, v in ((sidecar.get("userOverrides") or {}).get("conditions") or {}).items()}
    else:
        auto, override, source = workflow_raw, None, "auto"
        rule_conditions = dict(sidecar.get("conditions") or {})
        overrides = {}
    resolved = override or trimmed(auto) or trimmed(workflow_raw) or ""
    effective = dict(rule_conditions)
    effective.update(overrides)
    conditions = {k: (v, "manual" if k in overrides else "rule") for k, v in effective.items() if v}
    legacy = sidecar.get("sourceFilePath") or ""
    if "device" not in conditions:
        device = device_from_path(legacy)
        if device:
            conditions["device"] = (device, "fallback")
    workflow = resolved.strip() or None
    origin = ("manual" if source == "manual" else "rule") if workflow else "unknown"
    channels = [c.strip() for c in (sidecar.get("channels") or []) if isinstance(c, str) and c.strip()]
    if not channels or (workflow or "").lower() == "afm":
        channels = None
    else:
        channels = sorted(set(channels))
    return workflow, origin, conditions, legacy, channels


def device_from_path(path: str):
    for component in reversed([c for c in path.split("/") if c]):
        name = component.lower()
        if not name.startswith("device"):
            continue
        rest = name[len("device"):].lstrip("_-")
        if rest and rest.isdigit():
            return "device" + rest
    return None


def scan_v1(root: Path):
    samples, batches, files, problems = {}, {}, [], []
    for bdir in v1_batch_dirs(root):
        try:
            braw = (bdir / "batch.json").read_bytes()
            bobj = json.loads(braw)
        except Exception as e:  # noqa: BLE001
            problems.append(f"V1 batch.json unreadable: {bdir.name}: {e}")
            continue
        batches[bobj.get("id")] = bobj
        for sdir in children(bdir / "samples"):
            if not sdir.is_dir():
                continue
            try:
                sraw = (sdir / "sample.json").read_bytes()
                sobj = json.loads(sraw)
            except Exception as e:  # noqa: BLE001
                problems.append(f"V1 sample.json unreadable: {bdir.name}/{sdir.name}: {e}")
                continue
            uid = sobj.get("sampleUID")
            if not uid:
                problems.append(f"V1 sample without sampleUID: {bdir.name}/{sdir.name}")
                continue
            samples[uid] = {"bytes": sraw, "obj": sobj, "folder": f"{bdir.name}/{sdir.name}"}
            mroot = sdir / "measurements"
            for f in all_files(mroot):
                if f.name.endswith(".spinlab.json"):
                    continue
                rel = f.relative_to(sdir).as_posix()
                side = Path(str(f) + ".spinlab.json")
                sidecar, side_problem = None, None
                if side.exists():
                    try:
                        sidecar = json.loads(side.read_bytes())
                    except Exception as e:  # noqa: BLE001
                        side_problem = str(e)
                files.append({
                    "oldPath": f"{bdir.name}/{sdir.name}/{rel}", "uid": uid, "rel": rel, "name": f.name,
                    "size": f.stat().st_size, "sha": sha256_file(f), "sidecar": sidecar, "sidecarProblem": side_problem,
                })
    return samples, batches, files, problems


# ---------- V2 side ----------

def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--v1", required=True, type=Path)
    ap.add_argument("--v2", required=True, type=Path)
    ap.add_argument("--report", required=True, type=Path)
    ap.add_argument("--dispositions", type=Path)
    ap.add_argument("--detail-out", required=True, type=Path)
    a = ap.parse_args()

    diffs: list[tuple[str, str]] = []  # (category, local detail)
    counts: dict[str, object] = collections.OrderedDict()

    def diff(category, detail):
        diffs.append((category, detail))

    v1_samples, v1_batches, v1_files, problems = scan_v1(a.v1)
    for p in problems:
        diff("v1 unreadable", p)
    counts["V1 samples"] = len(v1_samples)
    counts["V1 batches"] = len(v1_batches)
    counts["V1 raw files"] = len(v1_files)

    v2 = a.v2
    if not (v2 / "_spinlab/layout_version.json").exists():
        diff("layout", "no _spinlab/layout_version.json")
    if (v2 / "_spinlab/migration_in_progress.json").exists():
        diff("layout", "migration sentinel still present")
    for top in ("batches", "samples"):
        if (v2 / top).exists():
            diff("layout", f"top-level {top}/ exists in the copy")

    # Samples
    v2_samples = {}
    for sdir in children(v2 / "records/samples"):
        p = sdir / "sample.json"
        if not p.exists():
            diff("samples", f"no sample.json in {sdir.name}")
            continue
        raw = p.read_bytes()
        uid = json.loads(raw).get("sampleUID")
        v2_samples[uid] = {"bytes": raw, "obj": json.loads(raw)}
    for uid in sorted(set(v1_samples) ^ set(v2_samples), key=str):
        diff("sample UID set", f"{uid}")
    for uid in sorted(set(v1_samples) & set(v2_samples)):
        if v1_samples[uid]["bytes"] != v2_samples[uid]["bytes"]:
            diff("sample.json bytes", uid)
    trash1 = {u for u, s in v1_samples.items() if s["obj"].get("deletedAt")}
    trash2 = {u for u, s in v2_samples.items() if s["obj"].get("deletedAt")}
    if trash1 != trash2:
        diff("trash set", f"V1 {sorted(trash1)} V2 {sorted(trash2)}")
    counts["V2 samples"] = len(v2_samples)
    counts["Trash"] = len(trash2)

    # Batches
    v2_batches = {}
    for bdir in children(v2 / "records/batches"):
        p = bdir / "batch.json"
        if p.exists():
            o = json.loads(p.read_bytes())
            v2_batches[o.get("id")] = o
    for bid in sorted(set(v1_batches) ^ set(v2_batches), key=str):
        diff("batch set", str(bid))
    members = collections.defaultdict(set)
    for s in v2_samples.values():
        members[s["obj"].get("batchId")].add(s["obj"].get("id"))
    for bid in sorted(set(v1_batches) & set(v2_batches), key=str):
        expected = dict(v1_batches[bid])
        keys = set(expected.pop("sampleKeys", []) or [])
        if expected != v2_batches[bid]:
            diff("batch.json fields", str(bid))
        if keys != members.get(bid, set()):
            diff("batch membership", f"{bid}: V1 {len(keys)} V2 {len(members.get(bid, set()))}")
    counts["V2 batches"] = len(v2_batches)

    # Library-level files
    for rel in CARRIED:
        s, t = a.v1 / rel, v2 / rel
        if s.exists() != t.exists() or (s.exists() and s.read_bytes() != t.read_bytes()):
            diff("library files", rel)

    # Database
    # Read a private copy (with its WAL), so nothing is written next to the Library and no committed row is missed.
    scratch = Path(tempfile.mkdtemp(prefix="spinlab-reconcile-"))
    for suffix in ("", "-wal", "-shm"):
        src = v2 / f"_spinlab/library.sqlite{suffix}"
        if src.exists():
            shutil.copy2(src, scratch / f"library.sqlite{suffix}")
    con = sqlite3.connect(str(scratch / "library.sqlite"))
    con.row_factory = sqlite3.Row
    ic = con.execute("PRAGMA integrity_check").fetchone()[0]
    counts["SQLite integrity_check"] = ic
    if ic != "ok":
        diff("sqlite", ic)
    assets = {r["asset_id"]: dict(r) for r in con.execute("SELECT * FROM assets")}
    links = {r["asset_id"]: dict(r) for r in con.execute("SELECT * FROM sample_asset_links")}
    ctx = {r["source_id"]: dict(r) for r in con.execute("SELECT * FROM source_context")}
    outcome = {r["source_id"]: dict(r) for r in con.execute("SELECT * FROM standardization_outcome")}
    deps = [dict(r) for r in con.execute("SELECT * FROM asset_dependencies")]
    ops = collections.Counter(r["state"] for r in con.execute("SELECT state FROM asset_operations"))
    counts["operations by state"] = dict(sorted(ops.items()))
    for state, n in ops.items():
        if state.lower() in ("pending", "failed", "started", "in_progress"):
            diff("operations", f"{n} operation(s) in state {state}")

    sources = {k: v for k, v in assets.items() if v["kind"] == "source"}
    datasets = {k: v for k, v in assets.items() if v["kind"] == "dataset"}
    counts["V2 sources"] = len(sources)
    counts["V2 datasets"] = len(datasets)
    counts["asset kinds"] = dict(collections.Counter(v["kind"] for v in assets.values()))

    by_v1path = collections.defaultdict(list)
    for sid, c in ctx.items():
        interp = json.loads(c["interpretation_json"] or "{}")
        if "migration.v1Path" in interp:
            by_v1path[interp["migration.v1Path"]].append(sid)

    ds_of_source = collections.defaultdict(list)
    ds_links = collections.Counter()
    for d in deps:
        if d["dependency_kind"] == "dataset_source":
            ds_of_source[d["upstream_asset_id"]].append(d["consumer_asset_id"])
            ds_links[d["consumer_asset_id"]] += 1
    for did in datasets:
        if ds_links[did] != 1:
            diff("dataset source", f"{did} has {ds_links[did]} source(s)")
        else:
            up = next(d["upstream_asset_id"] for d in deps if d["consumer_asset_id"] == did and d["dependency_kind"] == "dataset_source")
            if up not in sources:
                diff("dataset source", f"{did} source {up} is not a source asset")

    disp = {}
    if a.dispositions and a.dispositions.exists():
        for e in json.loads(a.dispositions.read_bytes()).get("entries", []):
            disp[e["sha256"]] = e["disposition"]
    disp_counts = collections.Counter()
    seen_sources = set()
    context_diffs = collections.Counter()
    per_workflow = collections.defaultdict(lambda: [0, 0])  # [standardized, source-only]

    for f in v1_files:
        hits = by_v1path.get(f["oldPath"], [])
        if len(hits) != 1:
            diff("file -> source", f"{f['oldPath']}: {len(hits)} source(s)")
            continue
        sid = hits[0]
        seen_sources.add(sid)
        asset = sources.get(sid)
        if asset is None:
            diff("file -> source", f"{f['oldPath']}: {sid} is not a source asset")
            continue
        link = links.get(sid)
        if not link or link["sample_uid"] != f["uid"] or link["ownership_status"] != "active":
            diff("sample link", f"{f['oldPath']}: link {link and link['sample_uid']} / {link and link['ownership_status']}")
        if asset["sha256"] != f["sha"]:
            diff("sha256 record", f["oldPath"])
        if asset["byte_size"] != f["size"]:
            diff("byte size", f["oldPath"])
        if asset["original_filename"] != f["name"]:
            diff("file name", f["oldPath"])
        payload = v2 / asset["storage_rel_path"] / "payload.bin"
        if not payload.exists() or sha256_file(payload) != f["sha"]:
            diff("payload sha256", f["oldPath"])

        c = ctx[sid]
        got_conditions = {k: (v.get("value"), v.get("origin")) for k, v in json.loads(c["conditions_json"] or "{}").items()}
        got_channels_raw = link and link.get("effective_channels_json")
        got_channels = sorted({ch["id"] for ch in json.loads(got_channels_raw)}) if got_channels_raw else None
        if f["sidecar"] is not None:
            wf, origin, conditions, legacy, channels = sidecar_context(f["sidecar"])
        else:
            if f["sidecarProblem"]:
                context_diffs["sidecar unreadable here (tool may read it)"] += 1
            wf, origin, conditions, legacy, channels = None, "unknown", {}, None, None
        checks = [
            ("workflow", c["workflow_id"] == wf),
            ("workflow origin", c["workflow_origin"] == origin),
            ("conditions", got_conditions == conditions),
            ("original path", (c["legacy_path"] or None) == (legacy or None)),
            ("channels", got_channels == channels),
        ]
        for name, ok in checks:
            if not ok:
                diff(f"context: {name}", f"{f['oldPath']}")
                context_diffs[name] += 1

        n_ds = len(ds_of_source.get(sid, []))
        per_workflow[(c["workflow_id"] or "(none)").lower()][0 if n_ds else 1] += 1
        interp = json.loads(c["interpretation_json"] or "{}")
        expected = disp.get(f["sha"])
        got = interp.get("standardization.disposition")
        want = {"declined": "declined", "oneOmegaOnly": "profile:threeomega_zurich_lvm_1omega_only"}.get(expected)
        if got != want:
            diff("3w disposition", f"{f['oldPath']}: expected {want} got {got}")
        if expected:
            disp_counts[f"{expected}: {'with Dataset' if n_ds else 'Source-only'}"] += 1
            if expected == "declined" and n_ds:
                diff("3w disposition", f"{f['oldPath']}: declined but has {n_ds} Dataset(s)")

    for sid in sorted(set(sources) - seen_sources):
        diff("extra source", sid)
    for sid in sources:
        if sid not in links:
            diff("source without sample", sid)

    # Report (the tool's own view)
    rep = json.loads(a.report.read_bytes())
    counts["report status"] = rep.get("status")
    counts["report differences"] = len(rep.get("differences", []))
    if rep.get("differences"):
        for d in rep["differences"]:
            diff("tool reconciler", d)
    counts["report samples / sources"] = f"{len(rep.get('samples', []))} / {len(rep.get('sources', []))}"
    report_paths = collections.Counter(s["oldPath"] for s in rep.get("sources", []))
    for p, n in report_paths.items():
        if n != 1:
            diff("report", f"{p} listed {n} times")
    if set(report_paths) != {f["oldPath"] for f in v1_files}:
        diff("report", f"report file set differs from the V1 files ({len(set(report_paths) ^ {f['oldPath'] for f in v1_files})})")
    reasons = collections.Counter()
    for s in rep.get("sources", []):
        if s.get("sourceOnlyReason") is not None:
            reasons[(s["sourceOnlyReason"].split(":")[0]).strip()] += 1
    counts["standardized / Source-only"] = f"{sum(1 for s in rep.get('sources', []) if s.get('sourceOnlyReason') is None)} / {sum(reasons.values())}"
    counts["Source-only by reason code"] = dict(sorted(reasons.items(), key=lambda kv: -kv[1]))
    counts["General files without workflow"] = sum(1 for s in rep.get("sources", []) if s.get("workflowUnknownReason"))
    findings = collections.Counter(f"{x.get('check')} {x.get('severity')}" for x in rep.get("findings", []))
    counts["preflight findings"] = dict(sorted(findings.items()))
    counts["not migrated (archived in source)"] = rep.get("notMigrated", {})
    counts["by workflow [with Dataset, Source-only]"] = {k: v for k, v in sorted(per_workflow.items())}
    counts["3w dispositions"] = dict(sorted(disp_counts.items()))
    if context_diffs:
        counts["context differences"] = dict(context_diffs)

    con.close()
    shutil.rmtree(scratch, ignore_errors=True)
    by_cat = collections.Counter(c for c, _ in diffs)
    a.detail_out.parent.mkdir(parents=True, exist_ok=True)
    with open(a.detail_out, "w", encoding="utf-8") as out:
        out.write("LOCAL ONLY: contains sample names and paths. Do not share.\n")
        for c, d in diffs:
            out.write(f"[{c}] {d}\n")

    for k, v in counts.items():
        print(f"{k}: {v}")
    print(f"DIFFERENCES: {len(diffs)}" + (f" {dict(by_cat)}" if diffs else ""))
    return 0 if not diffs else 1


if __name__ == "__main__":
    sys.exit(main())
