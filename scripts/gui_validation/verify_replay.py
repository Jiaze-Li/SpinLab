#!/usr/bin/env python3
"""Fail-closed objective evidence verifier for scripted SpinLab GUI replay.

Verifies manifest status, exit codes, HEAD/bundle identity, per-phase metrics,
focus-monitor zero-preemption evidence, virtual-display isolation (when used),
timeline integrity, and PNG screenshot presence/non-emptiness/dimensions.
Outputs machine-readable JSON and exits 0 only when every check passes.
"""
import argparse
import hashlib
import json
import os
import re
import struct
import sys

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
SHA256_HEX_RE = re.compile(r"^[0-9a-f]{64}$")

FLOW_SPECS = {
    "area_smoke": {
        "phases": ["launch1"],
        "screenshots": {
            "launch1": ["area_smoke.png"],
        },
        "max_duration_ms": 120000,
    },
    "sample_gallery": {
        "phases": ["launch1", "launch2"],
        "screenshots": {
            "launch1": ["sample.png", "gallery.png", "threeOmegaWorkbench.png"],
            "launch2": ["sample.png", "gallery.png", "ahe.png", "aheWorkbench.png"],
        },
        "max_duration_ms": 180000,
    },
    "three_omega_batch_screening": {
        "phases": ["launch1", "launch2"],
        "screenshots": {
            "launch1": [
                "00_inbox_confirm_target.png",
                "01_inbox_applied.png",
                "02_batch_overview_this_import.png",
                "03_batch_overview_historical.png",
                "04_batch_overview_merged.png",
                "05_workbench_3w_comparison.png",
                "06_workbench_2w_comparison.png",
            ],
            "launch2": [
                "07_gallery_after_restart.png",
                "08_reopened_workbench.png",
            ],
        },
        "max_duration_ms": 180000,
    },
    "inbox_discard": {
        "phases": ["launch1"],
        "screenshots": {
            "launch1": ["01_discards_planned.png"],  # no UI call after the confirm click
        },
        "max_duration_ms": 180000,
    },
    "publish_page": {
        "phases": ["launch1"],
        "screenshots": {
            "launch1": ["01_request_waiting.png", "02_confirm_sheet.png", "03_authorized.png",
                        "04_release_sheet.png", "05_after_retry.png", "06_revoked.png"],
        },
        "max_duration_ms": 180000,
    },
    "sample_history_warning": {
        "phases": ["launch1"],
        "screenshots": {
            "launch1": ["01_history_unreadable.png", "02_editor.png", "03_saved_with_warning.png", "04_after_save.png"],
        },
        "max_duration_ms": 180000,
    },
    "three_omega_sample_result": {
        "phases": ["launch1"],
        "screenshots": {
            "launch1": ["01_alpha_sheet.png", "02_results_computed.png", "03_replace_dialog.png", "04_results_hand_entered.png"],
        },
        "max_duration_ms": 240000,
    },
    "archive_folders_settings": {
        "phases": ["launch1", "launch2"],
        "screenshots": {
            "launch1": ["01_seeded_by_cli.png", "02_removed.png"],
            "launch2": ["03_after_cli_change_and_add.png"],
        },
        "max_duration_ms": 180000,
    },
    "archive_folders_failure": {
        "phases": ["launch1", "launch2"],
        "screenshots": {
            "launch1": ["01_seeded_read_only.png", "02_remove_failed.png"],
            "launch2": ["03_reloaded_after_restore.png", "04_removed_after_restore.png"],
        },
        "max_duration_ms": 180000,
    },
}

# archive_folders_settings: the settings file as it is after each step (record kept by file_watch.py), by folder name.
AF_STEPS = [
    ("seeded", {"PN": "archive/PN_folder", "PT": "archive/PT_folder"}),
    ("removed", {"PT": "archive/PT_folder"}),
]
AF_AFTER_CLI = {"PT": "archive/PT_changed", "SL": "archive/SL_folder"}


def _tail_map(mapping):
    out = {}
    for k, v in (mapping or {}).items():
        parts = str(v).rstrip("/").split("/")
        out[k] = "/".join(parts[-2:])
    return out


def verify_archive_folders(run_dir, label, failures):
    def load(path):
        try:
            return json.load(open(path, "r", encoding="utf-8"))
        except Exception as exc:
            failures.append(f"{label}: unreadable {os.path.basename(path)} ({exc})")
            return None

    # the command line wrote the two starting mappings and refused the unsafe ones
    seed = os.path.join(run_dir, "cli_seed")
    for name, state in (("set_PN", "ok"), ("set_PT", "ok"), ("refused_library", "refused"), ("refused_outside", "refused"), ("list", "ok")):
        d = load(os.path.join(seed, name + ".json"))
        if d is not None and d.get("state") != state:
            failures.append(f"{label}: cli {name} state={d.get('state')!r} (expected {state!r})")
    d = load(os.path.join(seed, "list.json"))
    if d is not None:
        folders = {f.get("prefix"): f for f in d.get("folders", [])}
        if _tail_map({k: v.get("path") for k, v in folders.items()}) != AF_STEPS[0][1] or not all(f.get("exists") for f in folders.values()):
            failures.append(f"{label}: cli list is not the two seeded mappings: {d.get('folders')}")

    def watch(phase):
        path = os.path.join(run_dir, f"{phase}.filewatch.jsonl")
        try:
            rows = [json.loads(ln) for ln in open(path, "r", encoding="utf-8") if ln.strip()]
        except Exception as exc:
            failures.append(f"{label}/{phase}: unreadable filewatch.jsonl ({exc})")
            return []
        return rows

    rows1 = watch("launch1")
    if rows1:
        seq = [_tail_map(r.get("archiveRootsByPrefix")) for r in rows1]
        want = [m for _n, m in AF_STEPS]
        if seq != want:
            failures.append(f"{label}/launch1: settings file went through {seq}, expected {want}")
    try:
        m_rows = [json.loads(ln) for ln in open(os.path.join(run_dir, "launch1.metrics.jsonl"), "r", encoding="utf-8") if ln.strip()]
        steps = ((m_rows[-1].get("flow_metrics") or {}).get("steps")) or []
    except Exception:
        steps = []
    if [s.get("name") for s in steps] != [n for n, _m in AF_STEPS]:
        failures.append(f"{label}/launch1: flow steps {steps!r} do not match {[n for n, _m in AF_STEPS]}")
    elif rows1:
        for step, (name, want) in zip(steps, AF_STEPS):
            at = [r for r in rows1 if r.get("t_ms", 0) <= step.get("t_ms", 0)]
            got = _tail_map(at[-1].get("archiveRootsByPrefix")) if at else None
            if got != want:
                failures.append(f"{label}/launch1: after step {name} the settings file held {got}, expected {want}")

    rows2 = watch("launch2")
    if rows2:
        final = [_tail_map(r.get("archiveRootsByPrefix")) for r in rows2]
        if final != [AF_AFTER_CLI]:
            failures.append(f"{label}/launch2: settings file after relaunch {final}, expected only {AF_AFTER_CLI}")

    # the command line edits between the launches: each answer lists the file as it is after the edit
    between = os.path.join(run_dir, "cli_between")
    for name, want in (("set_PT", {"PT": "archive/PT_changed"}), ("set_SL", AF_AFTER_CLI)):
        d = load(os.path.join(between, name + ".json"))
        if d is None:
            continue
        got = _tail_map({f.get("prefix"): f.get("path") for f in d.get("folders", [])})
        if d.get("state") != "ok" or got != want:
            failures.append(f"{label}: cli {name} gave state={d.get('state')!r} folders={got}, expected {want}")


def compute_file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def check_png(path):
    if os.path.islink(path):
        return False, "symlink_not_allowed", None
    if not os.path.isfile(path):
        return False, "missing", None
    size = os.path.getsize(path)
    if size < 24:
        return False, f"too_small:{size}", None
    with open(path, "rb") as f:
        header = f.read(24)
    if header[:8] != PNG_MAGIC or header[12:16] != b"IHDR":
        return False, "invalid_png_header", None
    width, height = struct.unpack(">II", header[16:24])
    if width <= 0 or height <= 0:
        return False, f"invalid_dimensions:{width}x{height}", None
    sha256 = compute_file_sha256(path)
    return True, None, {
        "size_bytes": size,
        "width": width,
        "height": height,
        "sha256": sha256,
    }


def verify_manifest(manifest, allow_dirty=False):
    failures = []
    screenshot_index = {}

    if not isinstance(manifest, dict):
        return {
            "pass": False,
            "failures": ["manifest: not a JSON object"],
            "screenshots": {},
        }

    if manifest.get("aborted") is True:
        failures.append(f"run aborted (signal={manifest.get('signal')})")
    if manifest.get("status") != "ok":
        failures.append(f"manifest status={manifest.get('status')!r} (expected 'ok')")
    if manifest.get("exit_code") != 0:
        failures.append(f"manifest exit_code={manifest.get('exit_code')!r} (expected 0)")

    head_sha = manifest.get("head_sha") or ""
    bundle_ver = manifest.get("bundle_version") or ""
    if not head_sha:
        failures.append("missing head_sha in manifest")
    if not bundle_ver:
        failures.append("missing bundle_version in manifest")
    elif not allow_dirty and bundle_ver.endswith("-dirty"):
        failures.append(f"dirty bundle_version not allowed: {bundle_ver}")

    mode = manifest.get("mode")
    if mode not in ("virtual-display", "background"):
        failures.append(f"invalid mode={mode!r}")

    requested_flows = manifest.get("requested_flows")
    flows = manifest.get("flows")
    if not isinstance(requested_flows, list) or not requested_flows:
        failures.append("requested_flows missing or empty")
        requested_flows = []
    if not isinstance(flows, dict):
        failures.append("flows missing or not an object")
        flows = {}

    for flow_name in requested_flows:
        spec = FLOW_SPECS.get(flow_name)
        if spec is None:
            failures.append(f"unknown flow in requested_flows: {flow_name}")
            continue
        frec = flows.get(flow_name)
        if not isinstance(frec, dict):
            failures.append(f"flow {flow_name}: missing execution record")
            continue
        if frec.get("timed_out") is True:
            failures.append(f"flow {flow_name}: timed out")
        if frec.get("aborted") is True:
            failures.append(f"flow {flow_name}: aborted")
        if frec.get("exit_code") != 0:
            failures.append(f"flow {flow_name}: exit_code={frec.get('exit_code')!r}")

        run_dir = frec.get("run_dir") or ""
        if not run_dir or not os.path.isdir(run_dir):
            failures.append(f"flow {flow_name}: missing run_dir {run_dir!r}")
            continue

        # Timeline check
        tl_path = os.path.join(run_dir, "timeline.jsonl")
        if not os.path.isfile(tl_path):
            failures.append(f"flow {flow_name}: missing timeline.jsonl")
        else:
            events = []
            try:
                with open(tl_path, "r", encoding="utf-8") as tf:
                    for line in tf:
                        line = line.strip()
                        if line:
                            events.append(json.loads(line))
            except Exception as exc:
                failures.append(f"flow {flow_name}: corrupt timeline.jsonl ({exc})")
                events = []
            if not events:
                failures.append(f"flow {flow_name}: empty timeline.jsonl")
            else:
                if not any(e.get("event") == "session_passed" and e.get("ok") is True for e in events):
                    failures.append(f"flow {flow_name}: timeline missing session_passed(ok=true)")
                bad_events = [e.get("event") for e in events if e.get("ok") is False]
                if bad_events:
                    failures.append(f"flow {flow_name}: timeline has failure events {bad_events}")
                preemptions = [e for e in events if e.get("event") == "focus_preemption"]
                if preemptions:
                    failures.append(f"flow {flow_name}: timeline recorded {len(preemptions)} focus_preemption event(s)")

        if flow_name == "archive_folders_settings":
            verify_archive_folders(run_dir, f"flow {flow_name}", failures)
        if flow_name == "archive_folders_failure":
            verify_archive_failure(run_dir, f"flow {flow_name}", failures)
        if flow_name == "three_omega_sample_result":
            verify_sample_result(run_dir, f"flow {flow_name}", failures)
        if flow_name == "publish_page":
            verify_publish_page(run_dir, f"flow {flow_name}", failures)
        if flow_name == "inbox_discard":
            verify_inbox_discard(run_dir, f"flow {flow_name}", failures)

        # Phase metrics, focus, VD, and screenshots
        shots_by_phase = frec.get("shots_dirs") or {}
        screenshot_index[flow_name] = {}
        for phase in spec["phases"]:
            abort_path = os.path.join(run_dir, f"{phase}.focus.abort")
            if os.path.exists(abort_path):
                failures.append(f"flow {flow_name}/{phase}: focus abort file present ({abort_path})")

            focus_path = os.path.join(run_dir, f"{phase}.focus.json")
            if not os.path.isfile(focus_path):
                failures.append(f"flow {flow_name}/{phase}: missing focus.json")
            else:
                try:
                    fd = json.load(open(focus_path, "r", encoding="utf-8"))
                    if fd.get("status") != "ok" or fd.get("stopped_cleanly") is not True:
                        failures.append(
                            f"flow {flow_name}/{phase}: focus_monitor did not stop cleanly "
                            f"(status={fd.get('status')!r}, stopped_cleanly={fd.get('stopped_cleanly')!r})"
                        )
                    if int(fd.get("preemption_count", -1)) != 0 or float(fd.get("total_foreground_ms", -1)) != 0.0:
                        failures.append(
                            f"flow {flow_name}/{phase}: foreground preemption detected "
                            f"(count={fd.get('preemption_count')}, ms={fd.get('total_foreground_ms')})"
                        )
                except Exception as exc:
                    failures.append(f"flow {flow_name}/{phase}: invalid focus.json ({exc})")

            metrics_path = os.path.join(run_dir, f"{phase}.metrics.jsonl")
            if not os.path.isfile(metrics_path):
                failures.append(f"flow {flow_name}/{phase}: missing metrics.jsonl")
            else:
                try:
                    m_rows = [json.loads(ln) for ln in open(metrics_path, "r", encoding="utf-8") if ln.strip()]
                except Exception as exc:
                    failures.append(f"flow {flow_name}/{phase}: invalid metrics.jsonl ({exc})")
                    m_rows = []
                if not m_rows:
                    failures.append(f"flow {flow_name}/{phase}: empty metrics.jsonl")
                else:
                    m = m_rows[-1]
                    if m.get("ok") is not True:
                        failures.append(f"flow {flow_name}/{phase}: metrics ok={m.get('ok')!r} reason={m.get('failure_reason')!r}")
                    if m.get("cua_exit_code") != 0:
                        failures.append(f"flow {flow_name}/{phase}: cua_exit_code={m.get('cua_exit_code')!r}")
                    if m.get("focus_ok_after_flow") is not True:
                        failures.append(f"flow {flow_name}/{phase}: focus_ok_after_flow={m.get('focus_ok_after_flow')!r}")
                    dur = m.get("duration_ms")
                    if not isinstance(dur, (int, float)) or dur <= 0 or dur > spec["max_duration_ms"]:
                        failures.append(f"flow {flow_name}/{phase}: duration_ms={dur!r} out of range (0, {spec['max_duration_ms']}]")
                    if mode == "virtual-display":
                        vd = m.get("virtual_display") or {}
                        if vd.get("requested") is not True or vd.get("verified") is not True or vd.get("error") is not None:
                            failures.append(f"flow {flow_name}/{phase}: virtual display not verified ({vd})")

            req_shots = spec["screenshots"].get(phase)
            if not req_shots:
                failures.append(f"flow {flow_name}/{phase}: spec missing required screenshots")
            else:
                sdir = shots_by_phase.get(phase) or ""
                if not sdir or not os.path.isdir(sdir):
                    failures.append(f"flow {flow_name}/{phase}: missing shots directory {sdir!r}")
                    continue
                screenshot_index[flow_name][phase] = {}
                for shot_name in req_shots:
                    spath = os.path.join(sdir, shot_name)
                    ok_png, err_png, meta_png = check_png(spath)
                    if not ok_png:
                        failures.append(f"flow {flow_name}/{phase}: screenshot {shot_name} invalid ({err_png})")
                    else:
                        screenshot_index[flow_name][phase][shot_name] = {
                            "path": spath,
                            **meta_png,
                        }

    return {
        "pass": len(failures) == 0,
        "head_sha": head_sha,
        "bundle_version": bundle_ver,
        "mode": mode,
        "requested_flows": requested_flows,
        "failure_count": len(failures),
        "failures": failures,
        "screenshots": screenshot_index,
    }


def verify_report_screenshots(report, check_files=True):
    failures = []
    if not isinstance(report, dict):
        return False, ["report: not a JSON object"]
    if report.get("pass") is not True:
        failures.append(f"report pass={report.get('pass')!r} (expected True)")
    screenshots = report.get("screenshots")
    if not isinstance(screenshots, dict) or not screenshots:
        failures.append("report screenshots missing or empty")
        return False, failures

    count = 0
    for flow_name, phases in screenshots.items():
        if not isinstance(phases, dict) or not phases:
            failures.append(f"flow {flow_name}: phases missing or empty")
            continue
        for phase, shots in phases.items():
            if not isinstance(shots, dict) or not shots:
                failures.append(f"flow {flow_name}/{phase}: shots missing or empty")
                continue
            for shot_name, meta in shots.items():
                count += 1
                label = f"{flow_name}/{phase}/{shot_name}"
                if not isinstance(meta, dict):
                    failures.append(f"{label}: metadata is not an object")
                    continue
                sha = meta.get("sha256")
                if not isinstance(sha, str) or not sha:
                    failures.append(f"{label}: missing sha256")
                elif not SHA256_HEX_RE.match(sha):
                    failures.append(f"{label}: invalid sha256 format/length (len={len(sha)})")

                size_bytes = meta.get("size_bytes")
                width = meta.get("width")
                height = meta.get("height")
                if not isinstance(size_bytes, int) or size_bytes <= 0:
                    failures.append(f"{label}: invalid size_bytes={size_bytes!r}")
                if not isinstance(width, int) or width <= 0 or not isinstance(height, int) or height <= 0:
                    failures.append(f"{label}: invalid dimensions={width!r}x{height!r}")

                if check_files:
                    spath = meta.get("path")
                    if not isinstance(spath, str) or not spath:
                        failures.append(f"{label}: missing path")
                        continue
                    ok_png, err_png, actual = check_png(spath)
                    if not ok_png:
                        failures.append(f"{label}: file invalid ({err_png})")
                        continue
                    if isinstance(sha, str) and SHA256_HEX_RE.match(sha) and actual["sha256"] != sha:
                        failures.append(
                            f"{label}: sha256 mismatch (report={sha}, file={actual['sha256']})"
                        )
                    if actual["size_bytes"] != size_bytes:
                        failures.append(
                            f"{label}: size_bytes mismatch (report={size_bytes!r}, file={actual['size_bytes']})"
                        )
                    if actual["width"] != width or actual["height"] != height:
                        failures.append(
                            f"{label}: dimensions mismatch (report={width}x{height}, file={actual['width']}x{actual['height']})"
                        )

    if count == 0:
        failures.append("report contains 0 screenshots")
    return len(failures) == 0, failures


def format_evidence_markdown(report, check_files=True):
    ok, failures = verify_report_screenshots(report, check_files=check_files)
    if not ok:
        raise ValueError("; ".join(failures))

    rows = []
    screenshots = report["screenshots"]
    for flow_name in sorted(screenshots.keys()):
        phases = screenshots[flow_name]
        for phase in sorted(phases.keys()):
            shots = phases[phase]
            for shot_name in sorted(shots.keys()):
                meta = shots[shot_name]
                rows.append((flow_name, phase, shot_name, meta))

    lines = [
        f"- **HEAD**: `{report.get('head_sha', '')}` | **Bundle**: `{report.get('bundle_version', '')}` | **Mode**: `{report.get('mode', '')}` | **Flows**: `{', '.join(report.get('requested_flows') or [])}`",
        f"- **Result**: `pass={str(report.get('pass')).lower()}`, `failure_count={report.get('failure_count')}`, **Screenshots**: `{len(rows)}` verified",
        "",
        "| Flow | Phase | Screenshot | Size | Bytes | SHA-256 |",
        "| --- | --- | --- | --- | ---: | --- |",
    ]
    for flow_name, phase, shot_name, meta in rows:
        dims = f"{meta['width']}x{meta['height']}"
        lines.append(
            f"| `{flow_name}` | `{phase}` | `{shot_name}` | `{dims}` | `{meta['size_bytes']}` | `{meta['sha256']}` |"
        )
    return "\n".join(lines)


def remap_manifest_paths(manifest, path_maps):
    """Rewrite guest path prefixes to host paths so evidence copied out of a guest is checked in place."""
    pairs = []
    for item in path_maps or []:
        old, sep, new = item.partition("=")
        if not sep or not old:
            raise SystemExit(f"invalid --path-map {item!r} (expected OLD=NEW)")
        pairs.append((old.rstrip("/"), new.rstrip("/")))
    if not pairs or not isinstance(manifest, dict):
        return manifest

    def fix(path):
        if not isinstance(path, str):
            return path
        for old, new in pairs:
            if path == old or path.startswith(old + "/"):
                return new + path[len(old):]
        return path

    for frec in (manifest.get("flows") or {}).values():
        if not isinstance(frec, dict):
            continue
        if "run_dir" in frec:
            frec["run_dir"] = fix(frec["run_dir"])
        if isinstance(frec.get("shots_dirs"), dict):
            frec["shots_dirs"] = {k: fix(v) for k, v in frec["shots_dirs"].items()}
    return manifest


def main():
    parser = argparse.ArgumentParser(description="Objective evidence verifier for SpinLab scripted GUI replay")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--manifest", help="Path to replay manifest.json")
    group.add_argument("--verify-report", help="Verify an existing report.json (hashes, sizes, dimensions against files)")
    group.add_argument("--format-evidence", help="Verify report.json and print a Markdown screenshot table from it")
    parser.add_argument("--out", default=None, help="Optional output path for JSON report (--manifest mode)")
    parser.add_argument("--path-map", action="append", default=[], metavar="OLD=NEW",
                        help="(--manifest mode) rewrite a path prefix in run_dir/shots_dirs, for evidence copied out of a guest")
    parser.add_argument("--allow-dirty", action="store_true", help="Allow -dirty CFBundleVersion (dev only)")
    args = parser.parse_args()

    if args.verify_report or args.format_evidence:
        report_path = args.verify_report or args.format_evidence
        try:
            with open(report_path, "r", encoding="utf-8") as f:
                report = json.load(f)
        except Exception as exc:
            err_report = {
                "pass": False,
                "failure_count": 1,
                "failures": [f"unreadable report {report_path}: {exc}"],
            }
            if args.format_evidence:
                print(f"ERROR: {err_report['failures'][0]}", file=sys.stderr)
            else:
                print(json.dumps(err_report, indent=2, ensure_ascii=False))
            sys.exit(1)

        if args.format_evidence:
            try:
                md = format_evidence_markdown(report, check_files=True)
            except ValueError as exc:
                print(f"ERROR: report verification failed: {exc}", file=sys.stderr)
                sys.exit(1)
            print(md)
            sys.exit(0)

        ok, failures = verify_report_screenshots(report, check_files=True)
        out = {
            "pass": ok,
            "report_path": report_path,
            "head_sha": report.get("head_sha") if isinstance(report, dict) else None,
            "failure_count": len(failures),
            "failures": failures,
        }
        print(json.dumps(out, indent=2, ensure_ascii=False))
        sys.exit(0 if ok else 1)

    try:
        with open(args.manifest, "r", encoding="utf-8") as f:
            manifest = json.load(f)
    except Exception as exc:
        report = {
            "pass": False,
            "failure_count": 1,
            "failures": [f"unreadable manifest {args.manifest}: {exc}"],
            "screenshots": {},
        }
    else:
        manifest = remap_manifest_paths(manifest, args.path_map)
        report = verify_manifest(manifest, allow_dirty=args.allow_dirty)

    out_text = json.dumps(report, indent=2, ensure_ascii=False)
    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as f:
            f.write(out_text + "\n")
    print(out_text)
    sys.exit(0 if report["pass"] else 1)


# archive_folders_failure (#618): the settings folder is read-only during launch 1 and the command line edits between
# the launches, so the settings file must not change at all until the permissions are restored.
AFF_SEEDED = {"PN": "archive/PN_folder", "PT": "archive/PT_folder"}
AFF_CONTROL = {"PN": "archive/PN_folder", "PT": "archive/PT_folder", "SL": "archive/SL_folder"}
AFF_REMOVED = {"PT": "archive/PT_folder", "SL": "archive/SL_folder"}


def verify_archive_failure(run_dir, label, failures):
    def load(path):
        try:
            return json.load(open(path, "r", encoding="utf-8"))
        except Exception as exc:
            failures.append(f"{label}: unreadable {os.path.basename(path)} ({exc})")
            return None

    def rc(path):
        try:
            return int(open(path, "r", encoding="utf-8").read().strip())
        except Exception as exc:
            failures.append(f"{label}: unreadable {os.path.basename(path)} ({exc})")
            return None

    seed = os.path.join(run_dir, "cli_seed")
    for name in ("set_PN", "set_PT"):
        d = load(os.path.join(seed, name + ".json"))
        if d is not None and d.get("state") != "ok":
            failures.append(f"{label}: cli {name} state={d.get('state')!r} (expected 'ok')")

    between = os.path.join(run_dir, "cli_between")
    for name in ("failed_set", "failed_remove"):
        d = load(os.path.join(between, name + ".json"))
        code = rc(os.path.join(between, name + ".rc"))
        if d is not None and (d.get("state") != "refused" or not str(d.get("refusal", "")).startswith("Could not save Library settings")):
            failures.append(f"{label}: cli {name} gave state={d.get('state')!r} refusal={d.get('refusal')!r}, expected a refused save with its reason")
        if code is not None and code != 3:
            failures.append(f"{label}: cli {name} exit {code} (expected 3)")
        if d is not None and _tail_map({f.get("prefix"): f.get("path") for f in d.get("folders", [])}) != AFF_SEEDED:
            failures.append(f"{label}: cli {name} did not keep the confirmed mapping: {d.get('folders')}")
    d = load(os.path.join(between, "list_while_read_only.json"))
    if d is not None and _tail_map({f.get("prefix"): f.get("path") for f in d.get("folders", [])}) != AFF_SEEDED:
        failures.append(f"{label}: list while read-only is not the seeded mapping: {d.get('folders')}")
    d = load(os.path.join(between, "control_set.json"))
    code = rc(os.path.join(between, "control_set.rc"))
    if d is not None and (d.get("state") != "ok" or _tail_map({f.get("prefix"): f.get("path") for f in d.get("folders", [])}) != AFF_CONTROL):
        failures.append(f"{label}: control set after restoring permissions gave {d.get('state')!r} {d.get('folders')}")
    if code not in (None, 0):
        failures.append(f"{label}: control set exit {code} (expected 0)")

    def watch(phase):
        path = os.path.join(run_dir, f"{phase}.filewatch.jsonl")
        try:
            return [_tail_map(json.loads(ln).get("archiveRootsByPrefix")) for ln in open(path, "r", encoding="utf-8") if ln.strip()]
        except Exception as exc:
            failures.append(f"{label}/{phase}: unreadable filewatch.jsonl ({exc})")
            return None

    seq1 = watch("launch1")
    if seq1 is not None and seq1 != [AFF_SEEDED]:
        failures.append(f"{label}/launch1: settings file went through {seq1}, expected it never to leave {AFF_SEEDED}")
    seq2 = watch("launch2")
    if seq2 is not None and seq2 != [AFF_CONTROL, AFF_REMOVED]:
        failures.append(f"{label}/launch2: settings file went through {seq2}, expected {[AFF_CONTROL, AFF_REMOVED]}")
    for phase, want in (("launch1", ["seeded", "remove_failed"]), ("launch2", ["reloaded", "removed"])):
        try:
            m_rows = [json.loads(ln) for ln in open(os.path.join(run_dir, f"{phase}.metrics.jsonl"), "r", encoding="utf-8") if ln.strip()]
            steps = [s.get("name") for s in ((m_rows[-1].get("flow_metrics") or {}).get("steps")) or []]
        except Exception:
            steps = []
        if steps != want:
            failures.append(f"{label}/{phase}: flow steps {steps!r} do not match {want!r}")

# Only the stray log moves to Trash. The empty run stays available for manual handling.
INBOX_DISCARDED = ["stray.log"]
EMPTY_RUN = "BATCH/PN999_run/PPMS_20260102_0304"
INBOX_KEPT = ["good/PN999_SRO110_60deg_123w.csv", "good/good.log",
              f"{EMPTY_RUN}/PN999_SRO110_0deg_123w.csv", f"{EMPTY_RUN}/details/PN999_SRO110_0deg_123w_full.csv",
              f"{EMPTY_RUN}/run.log"]


TYPED_RESULT = 0.25  # typed over α by three_omega_sample_result_flow.js


def verify_sample_result(run_dir, label, failures):
    """The stored values: β as the Workbench wrote it, α replaced by the typed number."""
    try:
        rows = json.load(open(os.path.join(run_dir, "stored_results.json"), "r", encoding="utf-8"))
    except Exception as exc:
        failures.append(f"{label}: unreadable stored_results.json ({exc})")
        return
    by_name = {r.get("name"): r for r in rows}
    if len(rows) != 2 or set(by_name) != {"alpha", "beta"}:
        failures.append(f"{label}: stored results are {[r.get('name') for r in rows]}, expected alpha and beta")
        return
    alpha, beta = by_name["alpha"], by_name["beta"]
    if alpha.get("value") != TYPED_RESULT or alpha.get("method") != {"handEntered": True} or alpha.get("sources"):
        failures.append(f"{label}: the typed alpha is stored as {alpha}")
    method = beta.get("method") or {}
    if (method.get("extraction"), method.get("signal")) != ("HFE", "3ω X") or not isinstance(method.get("algorithm"), int) \
            or "handEntered" in method or len(beta.get("sources") or []) != 6:
        failures.append(f"{label}: the computed beta is stored as {beta}")


def verify_publish_page(run_dir, label, failures):
    """The held update was released, both topics reached the synthetic remote, and no authorization is left after revoking."""
    try:
        state = json.load(open(os.path.join(run_dir, "publish_state.json"), "r", encoding="utf-8"))
    except Exception as exc:
        failures.append(f"{label}: unreadable publish_state.json ({exc})")
        return
    topics = state.get("topics") or {}
    held = topics.get("top_gui_held") or {}
    if "upd_held_1" not in (held.get("releasedUpdateIDs") or []) or held.get("heldLocalUpdateIDs"):
        failures.append(f"{label}: the held update was not released: {held}")
    for topic, update in (("top_gui_held", "upd_held_1"), ("top_gui_failed", "upd_fail_1")):
        if not any(f.startswith(f"public/research/{topic}/") and update in f for f in state.get("remote_files") or []):
            failures.append(f"{label}: {topic} did not reach the remote; recorded as {topics.get(topic)}")
        if (topics.get(topic) or {}).get("syncState") not in ("onlineDataMatches", "pageReadable"):
            failures.append(f"{label}: {topic} was not confirmed on the synthetic site: {topics.get(topic)}")
    if state.get("authorization_left") != []:
        failures.append(f"{label}: still authorized after revoking: {state.get('authorization_left')}")


def verify_inbox_discard(run_dir, label, failures):
    try:
        post = json.load(open(os.path.join(run_dir, "post_confirm.json"), "r", encoding="utf-8"))
    except Exception as exc:
        failures.append(f"{label}: unreadable post_confirm.json ({exc})")
        return
    left = post.get("drop_left") or []
    for name in INBOX_DISCARDED:
        if any(os.path.basename(p) == name for p in left):
            failures.append(f"{label}: discarded file {name} is still in the input folder")
    for rel in INBOX_KEPT:
        if rel not in left:
            failures.append(f"{label}: retained file {rel} is missing after the confirm step")
    if not any(p.endswith("PN999_SRO110_90deg_123w.csv") for p in left):
        failures.append(f"{label}: the valid run nested in the empty run's folder is missing")
    if (post.get("valid_csv_bytes") or {}).get("good/PN999_SRO110_60deg_123w.csv", 0) <= 0:
        failures.append(f"{label}: the valid CSV is missing or empty")
    if post.get("stored_for_empty_run"):
        failures.append(f"{label}: something was stored for the empty run: {post['stored_for_empty_run']}")
    trash = post.get("trash")
    if trash is None:
        failures.append(f"{label}: guest Trash unreadable ({post.get('trash_error')})")
    else:
        for name in INBOX_DISCARDED:
            if not any(t == name or t.startswith(os.path.splitext(name)[0] + " ") for t in trash):
                failures.append(f"{label}: {name} not found in the guest Trash {trash}")


if __name__ == "__main__":
    main()
