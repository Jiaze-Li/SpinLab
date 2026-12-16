#!/usr/bin/env python3
"""Fail-closed objective evidence verifier for scripted SpinLab GUI replay.

Verifies manifest status, exit codes, HEAD/bundle identity, per-phase metrics,
focus-monitor zero-preemption evidence, virtual-display isolation (when used),
timeline integrity, and PNG screenshot presence/non-emptiness/dimensions.
Outputs machine-readable JSON and exits 0 only when every check passes.
"""
import argparse
import json
import os
import struct
import sys

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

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
}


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
    return True, None, {"size_bytes": size, "width": width, "height": height}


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


def main():
    parser = argparse.ArgumentParser(description="Objective evidence verifier for SpinLab scripted GUI replay")
    parser.add_argument("--manifest", required=True, help="Path to replay manifest.json")
    parser.add_argument("--out", default=None, help="Optional output path for JSON report")
    parser.add_argument("--allow-dirty", action="store_true", help="Allow -dirty CFBundleVersion (dev only)")
    args = parser.parse_args()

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
        report = verify_manifest(manifest, allow_dirty=args.allow_dirty)

    out_text = json.dumps(report, indent=2, ensure_ascii=False)
    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as f:
            f.write(out_text + "\n")
    print(out_text)
    sys.exit(0 if report["pass"] else 1)


if __name__ == "__main__":
    main()
