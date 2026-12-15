#!/usr/bin/env python3
"""Offline deterministic tests for SpinLab GUI validation harness logic.

Calls the real shell/JS implementations directly using a mock `cua` runtime in
Node and a mock `cua-driver` binary on PATH in a temp directory. NEVER launches
SpinLabGUITest, NEVER creates virtual displays, and NEVER touches the desktop.
"""
import json
import os
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HELPERS_JS = os.path.join(HERE, "flow_helpers.js")
GALLERY_JS = os.path.join(HERE, "sample_gallery_flow.js")
BATCH_JS = os.path.join(HERE, "three_omega_batch_screening_flow.js")
SAFETY_SH = os.path.join(HERE, "_safety.sh")
SESSION_VD_SH = os.path.join(HERE, "session_vd.sh")
RUN_SESSION_SH = os.path.join(HERE, "run_session.sh")
RUN_FLOW_SH = os.path.join(HERE, "run_flow.sh")


def run_node(js_code):
    proc = subprocess.run(["node", "-e", js_code], capture_output=True, text=True, timeout=15)
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def run_mock_flow(flow_path, expected_phase, vd_bounds, mock_setup_js):
    helpers = open(HELPERS_JS, "r", encoding="utf-8").read()
    src = open(flow_path, "r", encoding="utf-8").read()
    if "// @use-helpers" in src:
        src = helpers + "\n" + src
    src = (
        src.replace("__PID__", "12345")
        .replace("__SHOTS_DIR__", "/tmp/mock-shots")
        .replace("__ACTION_LOG__", "/tmp/mock.action.log")
        .replace("__VD_BOUNDS__", vd_bounds)
        .replace("__EXPECTED_PHASE__", expected_phase)
    )
    wrapper = f"""
{mock_setup_js}
(async () => {{
  const res = await (async () => {{
    {src}
  }})();
  console.log("MOCK_RESULT:" + JSON.stringify(res));
}})().catch((e) => {{
  console.error("MOCK_ERROR:" + (e && e.message ? e.message : String(e)));
  process.exit(1);
}});
"""
    return run_node(wrapper)


def test_assert_all_windows_on_vd():
    helpers = open(HELPERS_JS, "r", encoding="utf-8").read()
    cases = [
        ("contained_with_menubar", "-1440,0,1440,900", [{"window_id": 1, "is_on_screen": True, "bounds": {"x": -1440, "y": 30, "width": 1440, "height": 870}}], True),
        ("background_noop", "", [{"window_id": 1, "is_on_screen": True, "bounds": {"x": 500, "y": 500, "width": 800, "height": 600}}], True),
        ("spill_right", "-1440,0,1440,900", [{"window_id": 1, "is_on_screen": True, "bounds": {"x": -100, "y": 30, "width": 200, "height": 400}}], False),
        ("spill_bottom", "-1440,0,1440,900", [{"window_id": 1, "is_on_screen": True, "bounds": {"x": -1400, "y": 600, "width": 400, "height": 400}}], False),
        ("second_window_outside", "-1440,0,1440,900", [
            {"window_id": 1, "is_on_screen": True, "bounds": {"x": -1440, "y": 30, "width": 1440, "height": 870}},
            {"window_id": 2, "is_on_screen": True, "bounds": {"x": 100, "y": 100, "width": 900, "height": 600}},
        ], False),
        ("no_visible_windows", "-1440,0,1440,900", [{"window_id": 1, "is_on_screen": False, "bounds": {"x": -1440, "y": 30, "width": 1440, "height": 870}}], False),
    ]
    for name, vd, wins, expect_ok in cases:
        js = f"""
const cua = {{ listWindows: async () => ({{ windows: {json.dumps(wins)} }}), sleep: async () => {{}} }};
{helpers}
(async () => {{
  await SL.assertAllWindowsOnVD(12345, {json.dumps(vd)}, {json.dumps(name)});
  console.log("OK");
}})().catch(e => {{ console.error(e.message); process.exit(1); }});
"""
        rc, out, err = run_node(js)
        assert (rc == 0) == expect_ok, f"VD case {name}: expected ok={expect_ok}, got rc={rc}, out={out}, err={err}"


def make_gallery_mock(first_plot_text, ahe_plot_text="1 plot AHE_10K.dat", gal_bounds=None):
    gb = gal_bounds or {"x": -1400, "y": 50, "width": 920, "height": 600}
    return f"""
let galleryOpen = false;
let currentSample = "PN501";
const mainWin = {{ window_id: 1, title: "SpinLabGUITest", is_on_screen: true, bounds: {{ x: -1440, y: 30, width: 1440, height: 870 }} }};
const galWin = {{ window_id: 2, title: "Gallery", is_on_screen: true, bounds: {json.dumps(gb)} }};
const cua = {{
  sleep: async () => {{}},
  listWindows: async () => ({{ windows: galleryOpen ? [mainWin, galWin] : [mainWin] }}),
  getApp: async ({{ windowId }}) => ({{
    query: async ({{ role, name }}) => {{
      if (role !== "button") return [];
      if (windowId === 2) {{
        return ["Continue in Workbench", "Delete Plot", "Export PDF", "Done"]
          .filter(l => !name || l === name)
          .map(l => ({{ element_token: "g:" + l, label: l }}));
      }}
      return ["Library", "PN", "PN501", "PN502", "View All", "New Plot"]
        .filter(l => !name || l === name || l.startsWith(name))
        .map(l => ({{ element_token: "m:" + l, label: l }}));
    }},
    click: async (tok) => {{
      if (tok === "m:PN501") currentSample = "PN501";
      if (tok === "m:PN502") currentSample = "PN502";
      if (tok === "m:View All") galleryOpen = true;
      if (tok === "g:Done") galleryOpen = false;
    }},
    getState: async (opts = {{}}) => {{
      if (opts.include_screenshot) return {{ screenshot_file_path: opts.screenshot_out_file }};
      if (windowId === 2) {{
        return {{
          tree_markdown: currentSample === "PN501"
            ? {json.dumps(first_plot_text)} + " file.lvm"
            : {json.dumps(ahe_plot_text)}
        }};
      }}
      return {{
        tree_markdown: "SamplePlotsOverview.FormalPlot. Recommended: replace AHE field loop Saved a new plot to the Library."
      }};
    }},
  }}),
}};
"""


def test_gallery_phase_exact_counts_and_window_bounds():
    rc, out, err = run_mock_flow(GALLERY_JS, "launch1", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc == 0 and '"count":4' in out, f"gallery launch1 failed: {rc} {out} {err}"

    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("5 plots"))
    assert rc == 0 and '"count":5' in out, f"gallery launch2 failed: {rc} {out} {err}"

    # 4->4 and 5->5
    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc != 0 and "Phase mismatch on launch2" in err, f"4->4 not rejected: {rc} {out} {err}"
    rc, out, err = run_mock_flow(GALLERY_JS, "launch1", "-1440,0,1440,900", make_gallery_mock("5 plots"))
    assert rc != 0 and "Phase mismatch on launch1" in err, f"5->5 not rejected: {rc} {out} {err}"

    # Exact digit counterexamples: 14 plots, 15 plots, 11 plot
    rc, out, err = run_mock_flow(GALLERY_JS, "launch1", "-1440,0,1440,900", make_gallery_mock("14 plots"))
    assert rc != 0 and "Phase mismatch on launch1" in err, f"14 plots wrongly passed launch1: {rc} {out} {err}"
    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("15 plots"))
    assert rc != 0 and "Phase mismatch on launch2" in err, f"15 plots wrongly passed launch2: {rc} {out} {err}"
    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("5 plots", ahe_plot_text="11 plot AHE_10K.dat"))
    assert rc != 0 and "Wrong AHE provenance" in err, f"11 plot wrongly passed AHE check: {rc} {out} {err}"

    # Invalid / missing phase
    rc, out, err = run_mock_flow(GALLERY_JS, "unknown", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc != 0 and "Invalid or missing expected phase" in err, f"invalid phase not rejected: {rc} {out} {err}"

    # Gallery window outside VD
    rc, out, err = run_mock_flow(
        GALLERY_JS,
        "launch1",
        "-1440,0,1440,900",
        make_gallery_mock("4 plots", gal_bounds={"x": 200, "y": 100, "width": 920, "height": 600}),
    )
    assert rc != 0 and "Window outside virtual display during gallery_first" in err, f"outside gallery not rejected: {rc} {out} {err}"


def test_batch_screening_explicit_phase_and_confirm_sheet_vd():
    def make_batch_mock(inbox_text, sheet_outside=False):
        sheet_block = ""
        if sheet_outside:
            sheet_block = """
  if (sheetOpen) {
    ws.push({ window_id: 9, title: "Confirm", is_on_screen: true, bounds: { x: 300, y: 200, width: 420, height: 220 } });
  }
"""
        return f"""
let sheetOpen = false;
let sheetClicked = false;
const mainWin = {{ window_id: 1, title: "SpinLabGUITest", is_on_screen: true, bounds: {{ x: -1440, y: 30, width: 1440, height: 870 }} }};
const cua = {{
  sleep: async () => {{}},
  listWindows: async () => {{
    const ws = [mainWin];
    {sheet_block}
    return {{ windows: ws }};
  }},
  getApp: async ({{ windowId }}) => ({{
    query: async ({{ role, name }}) => {{
      if (windowId === 9) {{
        return [{{ element_token: "sheet:Confirm", label: "Confirm" }}];
      }}
      if (role === "popupbutton") {{
        return [{{ element_token: "p:add", label: "Add target sample", value: "Add target sample" }}];
      }}
      if (role === "menuitem") {{
        return [{{ element_token: "mi:PN901", label: "PN901 / STO" }}];
      }}
      return [{{ element_token: "b:" + name, label: name }}];
    }},
    click: async (tok) => {{
      if (tok === "b:Apply") sheetOpen = true;
      if (tok === "sheet:Confirm") {{
        sheetClicked = true;
        console.log("SHEET_CLICKED_BEFORE_VD_CHECK");
      }}
    }},
    getState: async (opts = {{}}) => {{
      if (opts.include_screenshot) return {{ screenshot_file_path: opts.screenshot_out_file }};
      return {{ tree_markdown: {json.dumps(inbox_text)} }};
    }},
  }}),
}};
"""

    rc, out, err = run_mock_flow(BATCH_JS, "launch1", "-1440,0,1440,900", make_batch_mock("No pending files"))
    assert rc != 0 and "Phase mismatch on launch1" in err, f"batch empty launch1 not rejected: {rc} {out} {err}"

    rc, out, err = run_mock_flow(BATCH_JS, "launch2", "-1440,0,1440,900", make_batch_mock("PPMS_20261215_100000"))
    assert rc != 0 and "Phase mismatch on launch2" in err, f"batch pending launch2 not rejected: {rc} {out} {err}"

    rc, out, err = run_mock_flow(BATCH_JS, "", "-1440,0,1440,900", make_batch_mock("No pending files"))
    assert rc != 0 and "Invalid or missing expected phase" in err, f"batch invalid phase not rejected: {rc} {out} {err}"

    # Inbox Apply confirmation sheet spawned outside VD must fail immediately BEFORE clicking it
    rc, out, err = run_mock_flow(BATCH_JS, "launch1", "-1440,0,1440,900", make_batch_mock("PPMS_20261215_100000", sheet_outside=True))
    assert rc != 0 and "Window outside virtual display during inbox_confirm_sheet_0" in err, f"outside confirm sheet not rejected: {rc} {out} {err}"
    assert "SHEET_CLICKED_BEFORE_VD_CHECK" not in out, "confirm sheet was clicked before VD verification!"


def test_real_kill_verified_pid_from_safety_sh():
    # Source the REAL _safety.sh and invoke kill_verified_pid directly.
    script = f"""
. "{SAFETY_SH}"
sleep 5 &
SPID=$!
kill_verified_pid "$SPID" "Thu Jan  1 00:00:00 1970" "/nonexistent/SpinLabGUITest" && echo "BAD_KILL=1" || echo "REFUSED_MISMATCH=1"
kill -0 "$SPID" 2>/dev/null && echo "ALIVE_AFTER_MISMATCH=YES" || echo "ALIVE_AFTER_MISMATCH=NO"
REAL_START=$(ps -o lstart= -p "$SPID" | sed 's/^ *//')
REAL_EXE=$(ps -o comm= -p "$SPID")
kill_verified_pid "$SPID" "$REAL_START" "$REAL_EXE"
sleep 0.1
kill -0 "$SPID" 2>/dev/null && echo "ALIVE_AFTER_MATCH=YES" || echo "ALIVE_AFTER_MATCH=NO"
"""
    proc = subprocess.run(["zsh", "-c", script], capture_output=True, text=True, timeout=10)
    assert proc.returncode == 0, proc.stderr
    assert "REFUSED_MISMATCH=1" in proc.stdout, proc.stdout
    assert "ALIVE_AFTER_MISMATCH=YES" in proc.stdout, proc.stdout
    assert "ALIVE_AFTER_MATCH=NO" in proc.stdout, proc.stdout


def test_real_watchdog_rejects_bad_focus_json():
    # Extract the real `check_fault` block from run_flow.sh and run it directly.
    src = open(RUN_FLOW_SH, "r", encoding="utf-8").read()
    start = src.index("def read_mon_pid():")
    end = src.index("def terminate_pg(proc):")
    fn_block = src[start:end]

    with tempfile.TemporaryDirectory() as td:
        abort_file = os.path.join(td, "a.abort")
        mon_pid_file = os.path.join(td, "a.pid")
        open(mon_pid_file, "w").write(str(os.getpid()))
        focus_json = os.path.join(td, "a.focus.json")

        def eval_case(setup_fn):
            if os.path.exists(focus_json):
                os.remove(focus_json)
            if os.path.exists(abort_file):
                os.remove(abort_file)
            setup_fn()
            code = f"""
import json, os, time
abort_file = {json.dumps(abort_file)}
mon_pid_file = {json.dumps(mon_pid_file)}
focus_json = {json.dumps(focus_json)}
{fn_block}
print(check_fault() or "OK")
"""
            p = subprocess.run(["python3", "-I", "-c", code], capture_output=True, text=True, timeout=10)
            assert p.returncode == 0, p.stderr
            return p.stdout.strip()

        assert eval_case(lambda: None) == "focus_json_missing"
        assert eval_case(lambda: open(focus_json, "w").write("{corrupt")) == "focus_json_unparseable:JSONDecodeError"
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "preemption_count": 0}))).startswith("focus_json_missing_heartbeat_mono")
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "heartbeat_mono": 999999999.0}))).startswith("focus_json_missing_preemption_count")
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "heartbeat_mono": 1.0, "preemption_count": 0}))).startswith("focus_monitor_heartbeat_stale")


def test_real_task_vd_creator_cleanup_and_shared_reuse():
    # Use a mock cua-driver binary on PATH (zero real virtual displays!).
    with tempfile.TemporaryDirectory() as td:
        bin_dir = os.path.join(td, "bin")
        os.makedirs(bin_dir)
        log_file = os.path.join(td, "cua_calls.log")
        mock_cua = os.path.join(bin_dir, "cua-driver")
        with open(mock_cua, "w", encoding="utf-8") as f:
            f.write(f"""#!/usr/bin/env python3
import json, sys
with open({json.dumps(log_file)}, "a", encoding="utf-8") as lf:
    lf.write(" ".join(sys.argv[1:]) + "\\n")
if len(sys.argv) >= 3 and sys.argv[1] == "call" and sys.argv[2] == "agent_display":
    args = json.loads(sys.argv[3])
    act = args.get("action")
    if act == "create":
        print(json.dumps({{"display_id": 99, "x": -1440, "y": 0, "width": 1440, "height": 900}}))
    elif act == "list":
        print(json.dumps({{"displays": [{{"display_id": 99, "x": -1440, "y": 0, "width": 1440, "height": 900}}]}}))
    elif act == "remove":
        print(json.dumps({{"display_id": args.get("display_id")}}))
elif len(sys.argv) >= 3 and sys.argv[1] == "permissions":
    print(json.dumps({{"accessibility": True, "screen_recording": True}}))
else:
    print(json.dumps({{"ok": True}}))
""")
        os.chmod(mock_cua, os.stat(mock_cua).st_mode | stat.S_IXUSR)
        env = os.environ.copy()
        env["PATH"] = bin_dir + ":" + env["PATH"]

        # 1. Creator (`session_vd.sh run`) MUST remove VD even when inner command fails (exit 7)
        vd_state = os.path.join(td, "task_vd.json")
        p1 = subprocess.run(
            [SESSION_VD_SH, "run", vd_state, "--session", "mock-task", "--", "zsh", "-c", "exit 7"],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        assert p1.returncode == 7, f"expected exit 7, got {p1.returncode}: {p1.stdout} {p1.stderr}"
        assert json.load(open(vd_state)).get("removed") is True, "creator did not mark VD removed on failure"
        calls = open(log_file).read()
        assert '"action": "create"' in calls and '"action": "remove"' in calls, calls

        # 2. Consumer (`run_session.sh --vd-state`) MUST NOT remove a shared task VD even on failure
        open(log_file, "w").close()
        vd_shared = os.path.join(td, "shared_vd.json")
        subprocess.run([SESSION_VD_SH, "create", vd_shared, "--session", "mock-shared"], env=env, check=True, capture_output=True)
        run_dir = os.path.join(td, "run1")
        fake_app = os.path.join(td, "Fake.app")
        fake_fx = os.path.join(td, "fx")
        os.makedirs(run_dir)
        os.makedirs(fake_app)
        os.makedirs(fake_fx)
        fake_flow = os.path.join(td, "f.js")
        open(fake_flow, "w").write("return {pass: true};")
        p2 = subprocess.run(
            [RUN_SESSION_SH, "--app", fake_app, "--fixture", fake_fx, "--run-dir", run_dir, "--flow", fake_flow, "--vd-state", vd_shared, "--skip-preflight"],
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert p2.returncode != 0, "expected fake app launch failure"
        assert json.load(open(vd_shared)).get("removed") is False, "run_session.sh wrongly removed shared task VD!"
        calls2 = open(log_file).read()
        assert '"action": "remove"' not in calls2, f"run_session.sh wrongly called remove: {calls2}"


def test_real_task_vd_remove_failure_exits_nonzero():
    # Mock cua-driver where agent_display remove FAILS; inner command succeeds (exit 0).
    # session_vd.sh run MUST exit non-zero and NOT mark removed=True.
    with tempfile.TemporaryDirectory() as td:
        bin_dir = os.path.join(td, "bin")
        os.makedirs(bin_dir)
        mock_cua = os.path.join(bin_dir, "cua-driver")
        with open(mock_cua, "w", encoding="utf-8") as f:
            f.write("""#!/usr/bin/env python3
import json, sys
if len(sys.argv) >= 3 and sys.argv[1] == "call" and sys.argv[2] == "agent_display":
    args = json.loads(sys.argv[3])
    if args.get("action") == "create":
        print(json.dumps({"display_id": 77, "x": -1440, "y": 0, "width": 1440, "height": 900}))
        sys.exit(0)
    if args.get("action") == "remove":
        sys.stderr.write("mock remove failure\\n")
        sys.exit(2)
sys.exit(0)
""")
        os.chmod(mock_cua, os.stat(mock_cua).st_mode | stat.S_IXUSR)
        env = os.environ.copy()
        env["PATH"] = bin_dir + ":" + env["PATH"]
        vd_state = os.path.join(td, "vd_fail_rm.json")
        p = subprocess.run(
            [SESSION_VD_SH, "run", vd_state, "--session", "mock-rm-fail", "--", "zsh", "-c", "exit 0"],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        assert p.returncode != 0, f"remove failure wrongly returned 0: {p.stdout} {p.stderr}"
        assert "virtual display removal failed" in p.stderr, p.stderr
        assert json.load(open(vd_state)).get("removed") is False, "VD wrongly marked removed on failure"


def main():
    tests = [
        test_assert_all_windows_on_vd,
        test_gallery_phase_exact_counts_and_window_bounds,
        test_batch_screening_explicit_phase_and_confirm_sheet_vd,
        test_real_kill_verified_pid_from_safety_sh,
        test_real_watchdog_rejects_bad_focus_json,
        test_real_task_vd_creator_cleanup_and_shared_reuse,
        test_real_task_vd_remove_failure_exits_nonzero,
    ]
    for fn in tests:
        fn()
        print(f"PASS: {fn.__name__}")
    print(f"OK: {len(tests)} offline test suites passed (0 virtual displays created, 0 GUI apps launched)")


if __name__ == "__main__":
    sys.exit(main())
