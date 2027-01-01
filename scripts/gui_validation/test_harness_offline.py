#!/usr/bin/env python3
"""Offline deterministic tests for SpinLab GUI validation harness logic.

Calls the real shell/JS implementations directly using a mock `cua` runtime in
Node and a mock `cua-driver` binary on PATH in a temp directory. NEVER launches
SpinLabGUITest, NEVER creates virtual displays, and NEVER touches the desktop.
"""
import json
import os
import plistlib
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
HELPERS_JS = os.path.join(HERE, "flow_helpers.js")
GALLERY_JS = os.path.join(HERE, "sample_gallery_flow.js")
BATCH_JS = os.path.join(HERE, "three_omega_batch_screening_flow.js")
SAFETY_SH = os.path.join(HERE, "_safety.sh")
SESSION_VD_SH = os.path.join(HERE, "session_vd.sh")
RUN_SESSION_SH = os.path.join(HERE, "run_session.sh")
RUN_FLOW_SH = os.path.join(HERE, "run_flow.sh")
PREFLIGHT_SH = os.path.join(HERE, "preflight.sh")
PREPARE_FIXTURE_SH = os.path.join(HERE, "prepare_fixture.sh")
VERIFY_REPLAY_PY = os.path.join(HERE, "verify_replay.py")
REPLAY_SH = os.path.join(HERE, "replay.sh")
LAUNCH_SH = os.path.join(HERE, "launch.sh")
GUI_QUEUE_PY = os.path.join(HERE, "gui_queue.py")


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
            p = subprocess.run([sys.executable, "-I", "-c", code], capture_output=True, text=True, timeout=10)
            assert p.returncode == 0, p.stderr
            return p.stdout.strip()

        now_clk = time.clock_gettime(time.CLOCK_MONOTONIC)
        assert eval_case(lambda: None) == "focus_json_missing"
        assert eval_case(lambda: open(focus_json, "w").write("{corrupt")) == "focus_json_unparseable:JSONDecodeError"
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "preemption_count": 0}))).startswith("focus_json_missing_heartbeat_mono")
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "heartbeat_mono": now_clk}))).startswith("focus_json_missing_preemption_count")
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "heartbeat_mono": now_clk - 20.0, "preemption_count": 0}))).startswith("focus_monitor_heartbeat_stale")
        assert eval_case(lambda: open(focus_json, "w").write(json.dumps({"status": "running", "heartbeat_mono": now_clk, "preemption_count": 0}))) == "OK"


def test_cross_process_clock_shared_between_pythons():
    # #539: verify heartbeat_mono written by one Python process is comparable in another
    # (including /usr/bin/python3 CLT 3.9 if present) and that stale age is caught.
    pythons = [sys.executable]
    if os.path.exists("/usr/bin/python3") and os.path.realpath("/usr/bin/python3") != os.path.realpath(sys.executable):
        pythons.append("/usr/bin/python3")
    values = []
    for py in pythons:
        p = subprocess.run(
            [py, "-c", "import time; print(time.clock_gettime(time.CLOCK_MONOTONIC))"],
            capture_output=True,
            text=True,
            timeout=10,
            check=True,
        )
        values.append(float(p.stdout.strip()))
    for a, b in zip(values, values[1:]):
        assert -1.0 <= (b - a) < 5.0, f"cross-process clock mismatch: {values}"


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


def test_preflight_lock_screen_detection():
    # #537: mock ioreg on PATH to verify lock-screen / inactive-console fail-closed behavior.
    with tempfile.TemporaryDirectory() as td:
        bin_dir = os.path.join(td, "bin")
        os.makedirs(bin_dir)
        plist_file = os.path.join(td, "ioreg.plist")
        mock_ioreg = os.path.join(bin_dir, "ioreg")
        with open(mock_ioreg, "w", encoding="utf-8") as f:
            f.write(f"""#!/usr/bin/env python3
import sys
sys.stdout.buffer.write(open({json.dumps(plist_file)}, "rb").read())
""")
        os.chmod(mock_ioreg, os.stat(mock_ioreg).st_mode | stat.S_IXUSR)
        env = os.environ.copy()
        env["PATH"] = bin_dir + ":" + env["PATH"]

        cases = [
            ({"IOConsoleUsers": [{"kCGSSessionOnConsoleKey": True, "kCGSSessionLoginDoneKey": True, "CGSSessionScreenIsLocked": True}]}, False, "screen is locked"),
            ({"IOConsoleUsers": [{"kCGSSessionOnConsoleKey": True, "kCGSSessionLoginDoneKey": False}]}, False, "login not complete"),
            ({"IOConsoleUsers": [{"kCGSSessionOnConsoleKey": False, "kCGSSessionLoginDoneKey": True}]}, False, "console session not active"),
            ({"IOConsoleUsers": []}, False, "no active console session"),
            ({"IOConsoleUsers": [{"kCGSSessionOnConsoleKey": True, "kCGSSessionLoginDoneKey": True}]}, True, "PASS: environment ready"),
        ]
        for payload, expect_ok, needle in cases:
            with open(plist_file, "wb") as pf:
                plistlib.dump(payload, pf)
            p = subprocess.run([PREFLIGHT_SH, "--check-screen-unlocked"], env=env, capture_output=True, text=True, timeout=10)
            assert (p.returncode == 0) == expect_ok, f"case {needle}: rc={p.returncode} out={p.stdout} err={p.stderr}"
            combined = p.stdout + p.stderr
            assert needle in combined, f"expected {needle!r} in {combined!r}"


def test_prepare_fixture_v2_roots():
    with tempfile.TemporaryDirectory() as td:
        home = os.path.realpath(td)
        def prepare(name, *args):
            return subprocess.run(
                [PREPARE_FIXTURE_SH, *args, os.path.join(home, name)], env=dict(os.environ, HOME=home),
                capture_output=True, text=True, timeout=15,
            )

        for preset in ("empty", "library"):
            result = prepare(preset, "--preset", preset)
            assert result.returncode == 0, result.stderr
            lib = os.path.join(home, preset, "library")
            assert json.load(open(os.path.join(lib, "_spinlab", "layout_version.json"))) == {"version": 2}
            assert not os.path.exists(os.path.join(lib, "batches"))
            samples = os.path.join(lib, "records", "samples")
            batches = os.path.join(lib, "records", "batches")
            if preset == "empty":
                assert not os.listdir(samples) and not os.listdir(batches)
            else:
                uid, = os.listdir(samples)
                record = json.load(open(os.path.join(samples, uid, "sample.json")))
                assert uid == record["id"] == record["sampleUID"]
                assert record["batchId"] == "PN99"
                assert os.listdir(batches) == ["PN99"]

        # A supplied export replaces all synthetic records. A legacy or symlinked export is refused.
        export = os.path.join(home, "empty", "library")
        result = prepare("copied", "--preset", "library", "--export-dir", export)
        assert result.returncode == 0, result.stderr
        for folder in ("samples", "batches"):
            assert not os.listdir(os.path.join(home, "copied", "library", "records", folder))
        os.mkdir(os.path.join(export, "batches"))
        assert prepare("mixed", "--preset", "library", "--export-dir", export).returncode != 0
        os.rmdir(os.path.join(export, "batches"))
        os.symlink(home, os.path.join(export, "external"))
        assert prepare("unsafe", "--preset", "library", "--export-dir", export).returncode != 0


def test_prepare_fixture_3w_batch_recipe():
    # #540: verify --preset 3w-batch --export-dir builds isolated fixture and rewrites pending_imports.json paths.
    with tempfile.TemporaryDirectory() as td:
        real_td = os.path.realpath(td)
        exp = os.path.join(real_td, "export")
        os.makedirs(os.path.join(exp, "library", "_spinlab"))
        open(os.path.join(exp, "library", "_spinlab", "layout_version.json"), "w").write('{"version": 2}')
        os.makedirs(os.path.join(exp, "library", "records", "samples"))
        os.makedirs(os.path.join(exp, "library", "records", "batches", "PN901"))
        open(os.path.join(exp, "library", "records", "batches", "PN901", "batch.json"), "w").write("{}")
        inc_file = os.path.join(exp, "incoming_batch", "PN901_SUB", "run1.csv")
        os.makedirs(os.path.dirname(inc_file))
        open(inc_file, "w").write("a,b\n1,2\n")
        pending = [{"id": "1", "sourceFilePath": inc_file}]
        open(os.path.join(exp, "pending_imports.json"), "w").write(json.dumps(pending))

        fx = os.path.join(real_td, "fx_3w_batch")
        p = subprocess.run(
            [PREPARE_FIXTURE_SH, "--preset", "3w-batch", "--export-dir", exp, fx], env=dict(os.environ, HOME=real_td),
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert p.returncode == 0, f"prepare_fixture failed: {p.stdout} {p.stderr}"
        assert os.path.isfile(os.path.join(fx, "config", "rules_book", "measurement_mappings.json"))
        assert os.path.isfile(os.path.join(fx, "library", ".spinlab-isolated-test-root"))
        assert os.listdir(os.path.join(fx, "library", "records", "batches")) == ["PN901"]
        assert not os.listdir(os.path.join(fx, "library", "records", "samples"))
        rewritten = json.load(open(os.path.join(fx, "config", "pending_imports.json")))
        new_src = rewritten[0]["sourceFilePath"]
        assert new_src == os.path.join(fx, "incoming_batch", "PN901_SUB", "run1.csv"), new_src
        assert os.path.isfile(new_src)


def _write_minimal_png(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sig = b"\x89PNG\r\n\x1a\n"
    ihdr_data = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    ihdr = struct.pack(">I", len(ihdr_data)) + b"IHDR" + ihdr_data + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr_data) & 0xFFFFFFFF)
    idat_data = zlib.compress(b"\x00\x00\x00\x00")
    idat = struct.pack(">I", len(idat_data)) + b"IDAT" + idat_data + struct.pack(">I", zlib.crc32(b"IDAT" + idat_data) & 0xFFFFFFFF)
    iend = struct.pack(">I", 0) + b"IEND" + struct.pack(">I", zlib.crc32(b"IEND") & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(sig + ihdr + idat + iend)


def _build_valid_replay_fixture(td):
    run_dir = os.path.join(td, "runs", "sample_gallery")
    shots_l1 = os.path.join(td, "screenshots", "sample_gallery", "launch1")
    shots_l2 = os.path.join(td, "screenshots", "sample_gallery", "launch2")
    os.makedirs(run_dir)
    for p, sdir in [("launch1", shots_l1), ("launch2", shots_l2)]:
        open(os.path.join(run_dir, f"{p}.focus.json"), "w").write(json.dumps({
            "status": "ok",
            "stopped_cleanly": True,
            "preemption_count": 0,
            "total_foreground_ms": 0.0,
        }))
        open(os.path.join(run_dir, f"{p}.metrics.jsonl"), "w").write(json.dumps({
            "flow": "sample_gallery_flow.js",
            "duration_ms": 1500,
            "ok": True,
            "cua_exit_code": 0,
            "focus_ok_after_flow": True,
            "virtual_display": {"requested": True, "verified": True, "error": None},
            "failure_reason": None,
        }) + "\n")
    open(os.path.join(run_dir, "timeline.jsonl"), "w").write(
        json.dumps({"event": "session_start", "ok": True}) + "\n"
        + json.dumps({"event": "session_passed", "ok": True}) + "\n"
    )
    for name in ("sample.png", "gallery.png", "threeOmegaWorkbench.png"):
        _write_minimal_png(os.path.join(shots_l1, name))
    for name in ("sample.png", "gallery.png", "ahe.png", "aheWorkbench.png"):
        _write_minimal_png(os.path.join(shots_l2, name))

    manifest = {
        "status": "ok",
        "aborted": False,
        "signal": None,
        "exit_code": 0,
        "head_sha": "abc1234",
        "bundle_version": "7.13.2-abc1234",
        "mode": "virtual-display",
        "requested_flows": ["sample_gallery"],
        "flows": {
            "sample_gallery": {
                "run_dir": run_dir,
                "shots_dirs": {"launch1": shots_l1, "launch2": shots_l2},
                "exit_code": 0,
                "timed_out": False,
                "aborted": False,
            }
        },
    }
    manifest_path = os.path.join(td, "manifest.json")
    open(manifest_path, "w").write(json.dumps(manifest))
    return manifest_path, manifest, run_dir, shots_l1


def test_failure_injection_matrix():
    # Positive baseline
    with tempfile.TemporaryDirectory() as td:
        mpath, _, _, _ = _build_valid_replay_fixture(td)
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p.returncode == 0, f"valid replay failed: {p.stdout} {p.stderr}"
        assert json.loads(p.stdout)["pass"] is True

    # 1. Step failure
    with tempfile.TemporaryDirectory() as td:
        mpath, m, _, _ = _build_valid_replay_fixture(td)
        m["status"] = "failed"
        m["exit_code"] = 1
        m["flows"]["sample_gallery"]["exit_code"] = 1
        open(mpath, "w").write(json.dumps(m))
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p.returncode != 0 and json.loads(p.stdout)["pass"] is False

    # 2. Assertion failure (metrics ok=False)
    with tempfile.TemporaryDirectory() as td:
        mpath, _, run_dir, _ = _build_valid_replay_fixture(td)
        open(os.path.join(run_dir, "launch1.metrics.jsonl"), "w").write(json.dumps({
            "ok": False, "cua_exit_code": 0, "focus_ok_after_flow": True, "duration_ms": 1000,
            "virtual_display": {"requested": True, "verified": True, "error": None},
            "failure_reason": "Phase mismatch on launch1",
        }) + "\n")
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p.returncode != 0 and json.loads(p.stdout)["pass"] is False

    # 3. Screenshot / evidence missing
    with tempfile.TemporaryDirectory() as td:
        mpath, _, _, shots_l1 = _build_valid_replay_fixture(td)
        os.remove(os.path.join(shots_l1, "gallery.png"))
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p.returncode != 0 and json.loads(p.stdout)["pass"] is False

    # 4. App crash / focus unclean / session_aborted in timeline
    with tempfile.TemporaryDirectory() as td:
        mpath, _, run_dir, _ = _build_valid_replay_fixture(td)
        open(os.path.join(run_dir, "launch1.focus.json"), "w").write(json.dumps({
            "status": "running", "stopped_cleanly": False, "preemption_count": 0, "total_foreground_ms": 0.0,
        }))
        open(os.path.join(run_dir, "timeline.jsonl"), "w").write(
            json.dumps({"event": "session_aborted", "ok": False}) + "\n"
        )
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p.returncode != 0 and json.loads(p.stdout)["pass"] is False

    # 5 & 6. Timeout and SIGTERM interruption in replay.sh using a mock run_session.sh
    with tempfile.TemporaryDirectory() as td:
        real_td = os.path.realpath(td)
        mock_rs = os.path.join(real_td, "mock_run_session.sh")
        open(mock_rs, "w").write("#!/bin/zsh\nsleep 10\n")
        os.chmod(mock_rs, 0o755)
        fake_app = os.path.join(real_td, "SpinLabGUITest.app")
        os.makedirs(os.path.join(fake_app, "Contents"))
        open(os.path.join(fake_app, "Contents", "Info.plist"), "w").write(
            '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleVersion</key><string>7.13.2-test</string></dict></plist>'
        )
        env = os.environ.copy()
        env["SPINLAB_GUI_RUN_SESSION_SH"] = mock_rs

        # 5. Timeout injection
        work_to = os.path.join(real_td, "work_timeout")
        p_to = subprocess.run(
            [REPLAY_SH, "--app", fake_app, "--work-dir", work_to,
             "--mode", "background", "--flows", "area_smoke", "--timeout-sec", "1", "--skip-preflight"],
            env=env, capture_output=True, text=True, timeout=15,
        )
        assert p_to.returncode != 0, f"timeout wrongly passed: {p_to.stdout} {p_to.stderr}"
        m_to = json.load(open(os.path.join(work_to, "manifest.json")))
        assert m_to["flows"]["area_smoke"]["timed_out"] is True, m_to
        assert json.load(open(os.path.join(work_to, "report.json")))["pass"] is False

        # 6. Signal interruption (SIGTERM)
        work_sig = os.path.join(real_td, "work_sig")
        proc = subprocess.Popen(
            [REPLAY_SH, "--app", fake_app, "--work-dir", work_sig,
             "--mode", "background", "--flows", "area_smoke", "--timeout-sec", "30", "--skip-preflight"],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        time.sleep(1.0)
        proc.terminate()
        proc.communicate(timeout=10)
        assert proc.returncode != 0, f"SIGTERM wrongly returned 0: {proc.returncode}"
        m_sig = json.load(open(os.path.join(work_sig, "manifest.json")))
        assert m_sig["aborted"] is True and m_sig["signal"] == "TERM", m_sig
        assert json.load(open(os.path.join(work_sig, "report.json")))["pass"] is False


def test_replay_rejects_empty_or_none_flows_and_enforces_area_smoke_shots():
    # P2: replay.sh rejects --flows none, empty --flows, trailing comma, or unknown flow.
    with tempfile.TemporaryDirectory() as td:
        real_td = os.path.realpath(td)
        fake_app = os.path.join(real_td, "SpinLabGUITest.app")
        os.makedirs(os.path.join(fake_app, "Contents"))
        for bad_flows in ("none", "", "area_smoke,", "unknown_flow"):
            work_dir = os.path.join(real_td, f"work_{bad_flows or 'empty'}")
            p = subprocess.run(
                [REPLAY_SH, "--app", fake_app, "--work-dir", work_dir, "--mode", "background", "--flows", bad_flows],
                capture_output=True, text=True, timeout=10,
            )
            assert p.returncode == 2, f"--flows {bad_flows!r} should exit 2, got {p.returncode}: {p.stdout} {p.stderr}"
            assert "refuse: unknown flow" in p.stderr or "refuse: no flows selected" in p.stderr, p.stderr

        # verify_replay.py also rejects requested_flows=['none'] or []
        for req_flows in (["none"], []):
            mpath, m, _, _ = _build_valid_replay_fixture(os.path.join(real_td, f"vr_{len(req_flows)}"))
            m["requested_flows"] = req_flows
            open(mpath, "w").write(json.dumps(m))
            p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
            assert p.returncode != 0 and json.loads(p.stdout)["pass"] is False, f"requested_flows={req_flows} wrongly passed"

    # P3: area_smoke requires launch1 screenshot directory and area_smoke.png
    with tempfile.TemporaryDirectory() as td:
        run_dir = os.path.join(td, "runs", "area_smoke")
        shots_l1 = os.path.join(td, "screenshots", "area_smoke", "launch1")
        os.makedirs(run_dir)
        open(os.path.join(run_dir, "launch1.focus.json"), "w").write(json.dumps({
            "status": "ok", "stopped_cleanly": True, "preemption_count": 0, "total_foreground_ms": 0.0,
        }))
        open(os.path.join(run_dir, "launch1.metrics.jsonl"), "w").write(json.dumps({
            "flow": "area_smoke_flow.js", "duration_ms": 1200, "ok": True,
            "cua_exit_code": 0, "focus_ok_after_flow": True,
            "virtual_display": {"requested": True, "verified": True, "error": None},
            "failure_reason": None,
        }) + "\n")
        open(os.path.join(run_dir, "timeline.jsonl"), "w").write(
            json.dumps({"event": "session_start", "ok": True}) + "\n"
            + json.dumps({"event": "session_passed", "ok": True}) + "\n"
        )
        mpath = os.path.join(td, "manifest.json")
        manifest = {
            "status": "ok", "aborted": False, "signal": None, "exit_code": 0,
            "head_sha": "abc1234", "bundle_version": "7.13.2-abc1234",
            "mode": "virtual-display", "requested_flows": ["area_smoke"],
            "flows": {
                "area_smoke": {
                    "run_dir": run_dir,
                    "shots_dirs": {},
                    "exit_code": 0, "timed_out": False, "aborted": False,
                }
            },
        }
        open(mpath, "w").write(json.dumps(manifest))

        # Missing shots_dirs -> must fail
        p_miss_dir = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p_miss_dir.returncode != 0 and json.loads(p_miss_dir.stdout)["pass"] is False

        # Empty shots_dirs -> must fail
        os.makedirs(shots_l1)
        manifest["flows"]["area_smoke"]["shots_dirs"] = {"launch1": shots_l1}
        open(mpath, "w").write(json.dumps(manifest))
        p_miss_png = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p_miss_png.returncode != 0 and json.loads(p_miss_png.stdout)["pass"] is False

        # Valid area_smoke.png -> must pass
        _write_minimal_png(os.path.join(shots_l1, "area_smoke.png"))
        p_ok = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath], capture_output=True, text=True, timeout=10)
        assert p_ok.returncode == 0 and json.loads(p_ok.stdout)["pass"] is True, f"area_smoke valid failed: {p_ok.stdout}"


def test_verify_report_sha256_and_evidence_formatting():
    import hashlib
    with tempfile.TemporaryDirectory() as td:
        mpath, _, _, shots_l1 = _build_valid_replay_fixture(td)
        rpath = os.path.join(td, "report.json")
        p = subprocess.run(
            [sys.executable, VERIFY_REPLAY_PY, "--manifest", mpath, "--out", rpath],
            capture_output=True, text=True, timeout=10,
        )
        assert p.returncode == 0, f"manifest verification failed: {p.stdout} {p.stderr}"
        report = json.load(open(rpath, "r", encoding="utf-8"))
        shot_meta = report["screenshots"]["sample_gallery"]["launch1"]["gallery.png"]
        actual_sha = hashlib.sha256(open(os.path.join(shots_l1, "gallery.png"), "rb").read()).hexdigest()
        assert shot_meta["sha256"] == actual_sha and len(shot_meta["sha256"]) == 64, shot_meta
        assert shot_meta["size_bytes"] > 0 and shot_meta["width"] == 1 and shot_meta["height"] == 1, shot_meta

        # Positive: --verify-report and --format-evidence succeed
        p_vr = subprocess.run(
            [sys.executable, VERIFY_REPLAY_PY, "--verify-report", rpath],
            capture_output=True, text=True, timeout=10,
        )
        assert p_vr.returncode == 0 and json.loads(p_vr.stdout)["pass"] is True, p_vr.stdout

        p_fmt = subprocess.run(
            [sys.executable, VERIFY_REPLAY_PY, "--format-evidence", rpath],
            capture_output=True, text=True, timeout=10,
        )
        assert p_fmt.returncode == 0, p_fmt.stderr
        assert actual_sha in p_fmt.stdout and "`7` verified" in p_fmt.stdout, p_fmt.stdout

        # Negative 1: missing sha256
        bad_missing = os.path.join(td, "report_missing_sha.json")
        r_missing = json.loads(json.dumps(report))
        del r_missing["screenshots"]["sample_gallery"]["launch1"]["gallery.png"]["sha256"]
        open(bad_missing, "w", encoding="utf-8").write(json.dumps(r_missing))
        for flag in ("--verify-report", "--format-evidence"):
            pf = subprocess.run([sys.executable, VERIFY_REPLAY_PY, flag, bad_missing], capture_output=True, text=True, timeout=10)
            assert pf.returncode != 0, f"{flag} wrongly passed with missing sha256"

        # Negative 2: wrong sha256 length (e.g. 49 chars)
        bad_len = os.path.join(td, "report_bad_len.json")
        r_len = json.loads(json.dumps(report))
        r_len["screenshots"]["sample_gallery"]["launch1"]["gallery.png"]["sha256"] = actual_sha[:49]
        open(bad_len, "w", encoding="utf-8").write(json.dumps(r_len))
        for flag in ("--verify-report", "--format-evidence"):
            pf = subprocess.run([sys.executable, VERIFY_REPLAY_PY, flag, bad_len], capture_output=True, text=True, timeout=10)
            assert pf.returncode != 0, f"{flag} wrongly passed with 49-char sha256"

        # Negative 3: sha256 mismatch (64 hex chars, wrong digest)
        bad_mismatch = os.path.join(td, "report_mismatch.json")
        r_mis = json.loads(json.dumps(report))
        flipped = ("0" if actual_sha[0] != "0" else "1") + actual_sha[1:]
        r_mis["screenshots"]["sample_gallery"]["launch1"]["gallery.png"]["sha256"] = flipped
        open(bad_mismatch, "w", encoding="utf-8").write(json.dumps(r_mis))
        for flag in ("--verify-report", "--format-evidence"):
            pf = subprocess.run([sys.executable, VERIFY_REPLAY_PY, flag, bad_mismatch], capture_output=True, text=True, timeout=10)
            assert pf.returncode != 0, f"{flag} wrongly passed with mismatched sha256"

        # Negative 4: PNG file on disk modified after report.json was generated
        with open(os.path.join(shots_l1, "gallery.png"), "ab") as gf:
            gf.write(b"\x00")
        for flag in ("--verify-report", "--format-evidence"):
            pf = subprocess.run([sys.executable, VERIFY_REPLAY_PY, flag, rpath], capture_output=True, text=True, timeout=10)
            assert pf.returncode != 0, f"{flag} wrongly passed after PNG file modification"

# ---------------------------------------------------------------- host execution guard (#535 PR 2)

def _env_without_host_auth():
    env = os.environ.copy()
    env.pop("SPINLAB_HOST_GUI_AUTH_FILE", None)
    return env


def _mock_cua_bin(td):
    """A cua-driver that only logs. If any guarded entry point reached it, the log would be non-empty."""
    bin_dir = os.path.join(td, "bin")
    os.makedirs(bin_dir)
    log = os.path.join(td, "cua_calls.log")
    path = os.path.join(bin_dir, "cua-driver")
    with open(path, "w") as f:
        f.write("#!/bin/sh\necho \"$@\" >> %s\necho '{\"display_id\": 5, \"x\": 0, \"y\": 0, \"width\": 1, \"height\": 1, \"accessibility\": true, \"screen_recording\": true}'\n" % log)
    os.chmod(path, 0o755)
    return bin_dir, log


def test_host_execution_refused_without_authorization_on_every_entry_point():
    with tempfile.TemporaryDirectory() as td:
        bin_dir, cua_log = _mock_cua_bin(td)
        env = _env_without_host_auth()
        env["PATH"] = bin_dir + ":" + env["PATH"]
        fake_app = os.path.join(td, "SpinLabGUITest.app")
        os.makedirs(os.path.join(fake_app, "Contents"))
        flow = os.path.join(td, "flow.js")
        open(flow, "w").write("return {}")
        vd_state = os.path.join(td, "vd.json")
        attempts = {
            "replay virtual-display": [REPLAY_SH, "--app", fake_app, "--work-dir", os.path.join(td, "w1"), "--mode", "virtual-display", "--flows", "area_smoke"],
            "replay background (host desktop)": [REPLAY_SH, "--app", fake_app, "--work-dir", os.path.join(td, "w2"), "--mode", "background", "--flows", "area_smoke"],
            "replay rework retry": [REPLAY_SH, "--app", fake_app, "--work-dir", os.path.join(td, "w2"), "--mode", "background", "--flows", "area_smoke", "--skip-preflight"],
            "run_session virtual-display": [RUN_SESSION_SH, "--app", fake_app, "--fixture", td, "--run-dir", os.path.join(td, "r1"), "--flow", flow],
            "run_session background": [RUN_SESSION_SH, "--app", fake_app, "--fixture", td, "--run-dir", os.path.join(td, "r2"), "--flow", flow, "--mode", "background"],
            "launch": [LAUNCH_SH, fake_app, td, os.path.join(td, "run.json")],
            "session_vd create": [SESSION_VD_SH, "create", vd_state],
        }
        for label, cmd in attempts.items():
            p = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=20)
            assert p.returncode == 77, f"{label}: expected refusal 77, got {p.returncode}: {p.stdout} {p.stderr}"
            assert "authorization" in p.stderr, f"{label}: {p.stderr}"
        assert not os.path.exists(vd_state), "a virtual display state file was created without authorization"
        assert not os.path.exists(cua_log), f"cua-driver was reached without authorization: {open(cua_log).read()}"

        # An empty, non-Jack, untrusted-path, symlink, or loose-permission record is not an authorization either.
        trusted_dir = os.path.join(td, "fake_home", ".config", "spinlab")
        os.makedirs(trusted_dir, mode=0o700, exist_ok=True)
        env["HOME"] = os.path.join(td, "fake_home")

        bad = os.path.join(trusted_dir, "bad_auth.json")
        open(bad, "w").write(json.dumps({"authorized_by": "", "reason": "x", "granted_at": "2026-12-16"}))
        os.chmod(bad, 0o600)
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = bad
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 77 and not os.path.exists(cua_log), p.stderr

        non_jack = os.path.join(trusted_dir, "non_jack.json")
        open(non_jack, "w").write(json.dumps({"authorized_by": "offline-mock-tests", "reason": "x", "granted_at": "2026-12-16"}))
        os.chmod(non_jack, 0o600)
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = non_jack
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 77 and not os.path.exists(cua_log), p.stderr

        outside = os.path.join(td, "outside_auth.json")
        open(outside, "w").write(json.dumps({"authorized_by": "Jack", "reason": "x", "granted_at": "2026-12-16"}))
        os.chmod(outside, 0o600)
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = outside
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 77 and not os.path.exists(cua_log), p.stderr

        loose = os.path.join(trusted_dir, "loose_auth.json")
        open(loose, "w").write(json.dumps({"authorized_by": "Jack", "reason": "x", "granted_at": "2026-12-16"}))
        os.chmod(loose, 0o644)
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = loose
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 77 and not os.path.exists(cua_log), p.stderr

        good = os.path.join(trusted_dir, "good_auth.json")
        open(good, "w").write(json.dumps({"authorized_by": "Jack", "reason": "mock test", "granted_at": "2026-12-16"}))
        os.chmod(good, 0o600)
        sym = os.path.join(trusted_dir, "sym_auth.json")
        os.symlink(good, sym)
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = sym
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 77 and not os.path.exists(cua_log), p.stderr

        # A valid record in the trusted location with 0600 permissions and authorized_by=="Jack" lets the mock through.
        env["SPINLAB_HOST_GUI_AUTH_FILE"] = good
        p = subprocess.run([SESSION_VD_SH, "create", vd_state], env=env, capture_output=True, text=True, timeout=20)
        assert p.returncode == 0, p.stderr
        assert "session_vd" in open(good + ".uses.log").read() or "virtual display" in open(good + ".uses.log").read()


# ---------------------------------------------------------------- local acceptance queue

def _git(repo, *args):
    subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True)


def _commit(repo, rel, text, msg):
    path = os.path.join(repo, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(text)
    _git(repo, "add", rel)
    _git(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", msg)
    return subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()


MOCK_EXECUTOR = r"""#!/usr/bin/env python3
import json, os, subprocess, sys, struct, zlib
cmd = sys.argv[1]
q = os.environ["SPINLAB_GUI_QUEUE_DIR"]
if cmd == "preflight":
    if os.environ.get("MOCK_PREFLIGHT_UNAVAILABLE") == "1":
        sys.stderr.write("master VM 'spinlab-master' not found\n")
        sys.exit(76)
    sys.exit(0)
batch, ids = sys.argv[2], sys.argv[3:]
with open(os.path.join(q, "executor_calls.log"), "a") as f:
    f.write(json.dumps([cmd, batch] + ids) + "\n")
if cmd == "cleanup":
    sys.exit(0)
if os.environ.get("MOCK_RUN_UNAVAILABLE") == "1":
    sys.stderr.write("guest did not become ready\n")
    sys.exit(76)

def png(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(b"\x00\x00\x00\x00")) + chunk(b"IEND", b""))

import importlib.util
_spec = importlib.util.spec_from_file_location("vr", os.path.join(os.path.dirname(os.environ["SPINLAB_GUI_QUEUE_PY"]), "verify_replay.py"))
vr = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(vr)
# MOCK_FAIL={"flow": ..., "phase": ..., "reason": ..., "steps": [...]}: that phase of that flow fails as a flow would
fail = json.loads(os.environ.get("MOCK_FAIL") or "null")

finalized = 0
for tid in ids:
    info = json.loads(subprocess.check_output([sys.executable, os.environ["SPINLAB_GUI_QUEUE_PY"], "task-info", "--id", tid]))
    if subprocess.check_output([sys.executable, os.environ["SPINLAB_GUI_QUEUE_PY"], "task-status", "--id", tid]).decode().strip() != "running":
        continue
    with open(os.path.join(q, "executor_tasks.log"), "a") as f:
        f.write(tid + "\n")
    rd = os.path.join(q, "evidence", f"{tid}-{batch}")
    guest = "/guest/work"
    work = os.path.join(rd, "work")
    rel = lambda p: p.replace(work, guest)
    flows_rec, any_failed = {}, False
    for flow in info["flows"]:
        if any_failed and os.environ.get("MOCK_STOP_AFTER_FAIL") == "1":
            break  # later flows never start after a failed one
        spec = vr.FLOW_SPECS[flow]
        run_dir = os.path.join(work, "runs", flow)
        os.makedirs(run_dir, exist_ok=True)
        sdirs, failed = {}, False
        for ph in spec["phases"]:
            if failed:
                break  # a later phase never runs after a failed one
            bad = bool(fail) and fail["flow"] == flow and fail["phase"] == ph
            json.dump({"status": "ok", "stopped_cleanly": True, "preemption_count": 0, "total_foreground_ms": 0.0}, open(os.path.join(run_dir, f"{ph}.focus.json"), "w"))
            fm = {"steps": [{"name": n, "t_ms": 1} for n in fail.get("steps", [])]} if bad else None
            open(os.path.join(run_dir, f"{ph}.metrics.jsonl"), "w").write(json.dumps({"flow": "x", "duration_ms": 1, "ok": not bad, "cua_exit_code": 0, "focus_ok_after_flow": True, "virtual_display": {"requested": False, "verified": False, "error": None}, "failure_reason": fail["reason"] if bad else None, "flow_metrics": fm}) + "\n")
            d = os.path.join(work, "screenshots", flow, ph)
            for n in ([] if bad else spec["screenshots"][ph]):
                png(os.path.join(d, n))
                # make every screenshot of a run distinct, like real ones
                with open(os.path.join(d, n), "ab") as f:
                    f.write(tid.encode())
            sdirs[ph] = rel(d)
            failed = bad
        any_failed = any_failed or failed
        open(os.path.join(run_dir, "timeline.jsonl"), "w").write(json.dumps({"event": "session_start", "ok": True}) + "\n" + json.dumps({"event": "session_passed" if not failed else "session_failed", "ok": not failed}) + "\n")
        flows_rec[flow] = {"run_dir": rel(run_dir), "shots_dirs": sdirs, "exit_code": 1 if failed else 0, "timed_out": False, "aborted": False}
    manifest = {"status": "failed" if any_failed else "ok", "aborted": False, "signal": None, "exit_code": 1 if any_failed else 0, "head_sha": info["sha"],
                "bundle_version": info["sha"][:12], "mode": "background", "requested_flows": info["flows"],
                "flows": flows_rec}
    json.dump(manifest, open(os.path.join(work, "manifest.json"), "w"))
    json.dump({"hv_vmm_present": 1, "guest_prefix": guest}, open(os.path.join(rd, "guest_meta.json"), "w"))
    env = json.loads(subprocess.check_output([sys.executable, os.environ["SPINLAB_GUI_QUEUE_PY"], "env"]))
    vmm = 0 if os.environ.get("MOCK_NOT_IN_VM") == "1" else 1
    json.dump({"guest_hv_vmm_present": vmm, "bundle_fp": "b" * 64, "env": env}, open(os.path.join(rd, "meta.json"), "w"))
    subprocess.run([sys.executable, os.environ["SPINLAB_GUI_QUEUE_PY"], "finalize", "--id", tid, "--result-dir", rd, "--guest-prefix", guest], check=False)
    finalized += 1
    if os.environ.get("MOCK_CRASH_AFTER") and finalized >= int(os.environ["MOCK_CRASH_AFTER"]):
        os.kill(int(os.environ["SPINLAB_GUI_QUEUE_RUNNER_PID"]), 9)
        os.kill(os.getpid(), 9)
"""


class _QueueEnv:
    def __init__(self, td, storage_online=True):
        self.q = os.path.join(td, "queue")
        os.makedirs(self.q)
        self.repo = os.path.join(td, "repo")
        os.makedirs(self.repo)
        _git(self.repo, "init", "-q")
        self.sha1 = _commit(self.repo, "Sources/App.swift", "v1", "one")
        _commit(self.repo, "scripts/gui_validation/flow.js", "f1", "flow")
        self.sha1 = _commit(self.repo, "docs/x.md", "d1", "docs")
        self.marker = os.path.join(td, "storage_marker")
        if storage_online:
            open(self.marker, "w").write("x")
        json.dump({"storage_marker": self.marker, "home": os.path.join(td, "home")}, open(os.path.join(self.q, "config.json"), "w"))
        self.exe = os.path.join(td, "mock_executor.py")
        open(self.exe, "w").write(MOCK_EXECUTOR)
        os.chmod(self.exe, 0o755)
        self.env = os.environ.copy()
        self.env.update({"SPINLAB_GUI_QUEUE_DIR": self.q, "SPINLAB_GUI_QUEUE_EXECUTOR": self.exe,
                         "SPINLAB_GUI_QUEUE_CUA_VERSION": "cua-1", "SPINLAB_GUI_QUEUE_TART_VERSION": "tart-1",
                         "SPINLAB_GUI_QUEUE_HEAVY_REGEX": r"heavy-job-marker"})
        json.dump({"guest_image": "img-1"}, open(os.path.join(self.q, "env_current.json"), "w"))

    def q_run(self, *args, env=None, timeout=60):
        return subprocess.run([sys.executable, GUI_QUEUE_PY, *args, "--repo", self.repo] if args[0] in ("enqueue", "check") else [sys.executable, GUI_QUEUE_PY, *args],
                              env=env or self.env, capture_output=True, text=True, timeout=timeout)

    def calls(self):
        p = os.path.join(self.q, "executor_calls.log")
        return [json.loads(l) for l in open(p)] if os.path.exists(p) else []

    def statuses(self):
        return {t["id"]: t["status"] for t in json.loads(self.q_run("status").stdout)}


def test_queue_offline_pending_supersede_batch_and_delivery_check():
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td, storage_online=False)
        # SSD offline: queued, explicitly "pending acceptance", delivery check fails.
        p = qe.q_run("enqueue", "--pr", "7", "--sha", qe.sha1, "--flows", "sample_gallery")
        assert p.returncode == 3 and "PENDING_ACCEPTANCE" in p.stdout, p.stdout + p.stderr
        assert qe.q_run("check", "--pr", "7", "--sha", qe.sha1, "--flows", "sample_gallery").returncode == 1
        p = qe.q_run("run")
        assert p.returncode == 3 and "offline" in p.stdout and qe.calls() == [], p.stdout
        assert list(qe.statuses().values()) == ["pending"]

        # A new commit of the same PR voids the old task; it is never executed.
        sha2 = _commit(qe.repo, "Sources/App.swift", "v2", "two")
        p = qe.q_run("enqueue", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery")
        assert p.returncode == 3, p.stdout
        sts = sorted(qe.statuses().values())
        assert sts == ["pending", "superseded"], sts
        # A second PR at another commit joins the same batch.
        sha3 = _commit(qe.repo, "Sources/Other.swift", "v3", "three")
        assert qe.q_run("enqueue", "--pr", "8", "--sha", sha3, "--flows", "sample_gallery").returncode == 3

        # Disk comes online: one executor call for both tasks, both accepted, delivery check passes.
        open(qe.marker, "w").write("x")
        p = qe.q_run("run")
        assert p.returncode == 0, p.stdout + p.stderr
        runs = [c for c in qe.calls() if c[0] == "run"]
        assert len(runs) == 1 and len(runs[0]) == 4, f"expected one VM batch with 2 tasks: {qe.calls()}"
        assert sorted(qe.statuses().values()) == ["passed", "passed", "superseded"]
        c = qe.q_run("check", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery")
        assert c.returncode == 0 and "ACCEPTED" in c.stdout and "report_sha256=" in c.stdout, c.stdout + c.stderr
        # the superseded commit never gets accepted
        assert qe.q_run("check", "--pr", "7", "--sha", qe.sha1, "--flows", "sample_gallery").returncode == 1

        # Evidence is bound to inputs: docs-only change keeps it valid, source / fixture / environment changes do not.
        docs = _commit(qe.repo, "docs/y.md", "d2", "docs only")
        assert qe.q_run("check", "--pr", "8", "--sha", docs, "--flows", "sample_gallery").returncode == 0
        fx = _commit(qe.repo, "scripts/gui_validation/flow.js", "f2", "fixture/flow change")
        r = qe.q_run("check", "--pr", "8", "--sha", fx, "--flows", "sample_gallery")
        assert r.returncode == 1 and "fixture/flow/harness fingerprint changed" in r.stdout, r.stdout
        src = _commit(qe.repo, "Sources/Other.swift", "v9", "source change")
        r = qe.q_run("check", "--pr", "8", "--sha", src, "--flows", "sample_gallery")
        assert r.returncode == 1 and "sources changed" in r.stdout, r.stdout
        # environment fingerprint changed (guest image rebuilt)
        back = qe.q_run("check", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery")
        assert back.returncode == 0
        json.dump({"guest_image": "img-2"}, open(os.path.join(qe.q, "env_current.json"), "w"))
        r = qe.q_run("check", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery")
        assert r.returncode == 1 and "environment changed" in r.stdout, r.stdout
        json.dump({"guest_image": "img-1"}, open(os.path.join(qe.q, "env_current.json"), "w"))
        env2 = dict(qe.env, SPINLAB_GUI_QUEUE_CUA_VERSION="cua-2")
        r = qe.q_run("check", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery", env=env2)
        assert r.returncode == 1 and "environment changed" in r.stdout, r.stdout
        # tampered screenshot
        t = [x for x in json.loads(qe.q_run("status", "--pr", "7").stdout) if x["status"] == "passed"][0]
        shot = os.path.join(qe.q, "evidence", f"{t['id']}-{[d for d in os.listdir(os.path.join(qe.q, 'evidence')) if d.startswith(t['id'])][0].split('-')[-1]}",
                            "work", "screenshots", "sample_gallery", "launch1", "sample.png")
        with open(shot, "ab") as f:
            f.write(b"x")
        r = qe.q_run("check", "--pr", "7", "--sha", sha2, "--flows", "sample_gallery")
        assert r.returncode == 1 and "changed" in r.stdout, r.stdout


def _shot_path(qe, pr):
    t = [x for x in json.loads(qe.q_run("status", "--pr", str(pr)).stdout) if x["status"] == "passed"][-1]
    rd = [d for d in os.listdir(os.path.join(qe.q, "evidence")) if d.startswith(t["id"])][0]
    return os.path.join(qe.q, "evidence", rd, "work", "screenshots", "sample_gallery", "launch1", "sample.png")


def test_queue_stale_evidence_is_reenqueued_and_reaccepted():
    args = ("--pr", "9", "--flows", "sample_gallery")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        sha = qe.sha1
        assert qe.q_run("enqueue", *args, "--sha", sha).returncode == 3
        assert qe.q_run("run").returncode == 0
        assert qe.q_run("check", *args, "--sha", sha).returncode == 0
        p = qe.q_run("enqueue", *args, "--sha", sha)
        assert p.returncode == 0 and "ACCEPTED" in p.stdout, p.stdout  # valid evidence: no new task
        assert list(qe.statuses().values()) == ["passed"]

        # 1) guest image fingerprint changes -> STALE -> enqueue re-queues -> run -> accepted again
        json.dump({"guest_image": "img-2"}, open(os.path.join(qe.q, "env_current.json"), "w"))
        r = qe.q_run("check", *args, "--sha", sha)
        assert r.returncode == 1 and "STALE" in r.stdout, r.stdout
        p = qe.q_run("enqueue", *args, "--sha", sha)
        assert p.returncode == 3 and "PENDING_ACCEPTANCE" in p.stdout, p.stdout
        assert sorted(qe.statuses().values()) == ["passed", "pending"]
        assert qe.q_run("run").returncode == 0
        c = qe.q_run("check", *args, "--sha", sha)
        assert c.returncode == 0 and "ACCEPTED" in c.stdout, c.stdout + c.stderr
        assert sorted(qe.statuses().values()) == ["passed", "passed"]

        # 2) an original screenshot goes missing from the newest evidence -> STALE -> re-queue -> accepted
        os.remove(_shot_path(qe, 9))
        r = qe.q_run("check", *args, "--sha", sha)
        assert r.returncode == 1 and "STALE" in r.stdout, r.stdout
        p = qe.q_run("enqueue", *args, "--sha", sha)
        assert p.returncode == 3 and "PENDING_ACCEPTANCE" in p.stdout, p.stdout
        assert qe.q_run("run").returncode == 0
        c = qe.q_run("check", *args, "--sha", sha)
        assert c.returncode == 0 and "ACCEPTED" in c.stdout, c.stdout + c.stderr
        assert sorted(qe.statuses().values()) == ["passed", "passed", "passed"]


def test_queue_interruption_recovery_and_host_load():
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        shas = []
        for i in range(3):
            shas.append(_commit(qe.repo, f"Sources/F{i}.swift", f"x{i}", f"c{i}"))
            assert qe.q_run("enqueue", "--pr", str(20 + i), "--sha", shas[-1], "--flows", "sample_gallery").returncode == 3

        # A heavy host job (full test run) is running: no batch is started.
        heavy = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)", "heavy-job-marker"])
        try:
            time.sleep(0.3)
            p = qe.q_run("run")
            assert p.returncode == 75 and "BUSY" in p.stdout and qe.calls() == [], p.stdout + p.stderr
        finally:
            heavy.kill()
            heavy.wait()

        # Host dies after the first task: the runner is killed hard, nothing is cleaned.
        env = dict(qe.env, MOCK_CRASH_AFTER="1")
        p = qe.q_run("run", env=env)
        assert p.returncode != 0
        before = qe.statuses()
        assert sorted(before.values()) == ["passed", "running", "running"], before
        passed_id = [k for k, v in before.items() if v == "passed"][0]
        assert os.path.exists(os.path.join(qe.q, "batch.json")), "crash should leave the batch record for recovery"

        # Re-run: leftover cleaned, finished task is not repeated, unfinished tasks rerun, evidence kept.
        p = qe.q_run("run")
        assert p.returncode == 0, p.stdout + p.stderr
        assert "recover" in p.stdout
        calls = qe.calls()
        assert [c[0] for c in calls] == ["run", "cleanup", "run"], calls
        assert passed_id not in calls[-1], "a finished task must not run again"
        assert len(calls[-1]) == 4
        after = qe.statuses()
        assert sorted(after.values()) == ["passed", "passed", "passed"]
        tasks = {t["id"]: t for t in json.loads(qe.q_run("status").stdout)}
        assert tasks[passed_id]["attempts"] == 1
        assert sorted(t["attempts"] for t in tasks.values()) == [1, 2, 2]
        for sha, pr in zip(shas, (20, 21, 22)):
            assert qe.q_run("check", "--pr", str(pr), "--sha", sha, "--flows", "sample_gallery").returncode == 0


def test_verify_replay_path_map_for_guest_evidence():
    with tempfile.TemporaryDirectory() as td:
        mpath, m, run_dir, shots = _build_valid_replay_fixture(td)
        guest = "/guest/work"
        text = open(mpath).read().replace(td, guest)
        gm = os.path.join(td, "guest_manifest.json")
        open(gm, "w").write(text)
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", gm], capture_output=True, text=True, timeout=10)
        assert p.returncode != 0, "guest paths must not verify on the host without a mapping"
        p = subprocess.run([sys.executable, VERIFY_REPLAY_PY, "--manifest", gm, "--path-map", f"{guest}={td}"], capture_output=True, text=True, timeout=10)
        assert p.returncode == 0, p.stdout + p.stderr



def test_queue_tart_unavailable_does_not_burn_attempts():
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        sha = _commit(qe.repo, "Sources/T.swift", "t1", "tart unavail")
        assert qe.q_run("enqueue", "--pr", "30", "--sha", sha, "--flows", "sample_gallery").returncode == 3

        # 4 consecutive runs with preflight reporting Tart unavailable: must stay pending with 0 attempts.
        env_pre = dict(qe.env, MOCK_PREFLIGHT_UNAVAILABLE="1")
        for _ in range(4):
            p = qe.q_run("run", env=env_pre)
            assert p.returncode == 3 and "Tart unavailable" in p.stdout, p.stdout + p.stderr
        assert qe.calls() == [], f"executor run must not be invoked when preflight fails: {qe.calls()}"
        t = json.loads(qe.q_run("status", "--pr", "30").stdout)[0]
        assert t["status"] == "pending" and t["attempts"] == 0, t

        # 4 consecutive runs where preflight passes but VM clone/boot exits 76: attempts must roll back to 0.
        env_run = dict(qe.env, MOCK_RUN_UNAVAILABLE="1")
        for _ in range(4):
            p = qe.q_run("run", env=env_run)
            assert p.returncode == 3, p.stdout + p.stderr
        t = json.loads(qe.q_run("status", "--pr", "30").stdout)[0]
        assert t["status"] == "pending" and t["attempts"] == 0, t


def test_queue_reused_evidence_supersedes_intermediate_commit():
    """#549: A passes, B (other sources) waits, C goes back to A's sources: C reuses A and B never runs."""
    args = ("--pr", "10", "--flows", "sample_gallery")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        sha_a = qe.sha1
        assert qe.q_run("enqueue", *args, "--sha", sha_a).returncode == 3
        assert qe.q_run("run").returncode == 0
        sha_b = _commit(qe.repo, "Sources/App.swift", "v2", "B")
        assert qe.q_run("enqueue", *args, "--sha", sha_b).returncode == 3
        # another PR's waiting task (here at B's commit) must be left alone
        sha_o = sha_b
        assert qe.q_run("enqueue", "--pr", "11", "--sha", sha_o, "--flows", "sample_gallery").returncode == 3
        sha_c = _commit(qe.repo, "Sources/App.swift", "v1", "C reverts B")
        assert sha_c != sha_a
        p = qe.q_run("enqueue", *args, "--sha", sha_c)
        assert p.returncode == 0 and "ACCEPTED" in p.stdout, p.stdout + p.stderr
        rows = {(t["pr"], t["sha"]): t for t in json.loads(qe.q_run("status").stdout)}
        b, a, o = rows[(10, sha_b)], rows[(10, sha_a)], rows[(11, sha_o)]
        assert b["status"] == "superseded" and b["superseded_by"] == sha_c, b
        assert a["status"] == "passed" and o["status"] == "pending"
        before = len(qe.calls())
        assert qe.q_run("run").returncode == 0
        ran = open(os.path.join(qe.q, "executor_tasks.log")).read().split()
        assert b["id"] not in ran, "a superseded intermediate commit must never reach the executor"
        assert o["id"] in ran and len(qe.calls()) == before + 1
        c = qe.q_run("check", *args, "--sha", sha_c)
        assert c.returncode == 0 and f"id={a['id']}" in c.stdout, c.stdout  # C needs no run of its own
        assert qe.q_run("check", *args, "--sha", sha_a).returncode == 0  # A's evidence kept
        assert qe.q_run("check", "--pr", "11", "--sha", sha_o, "--flows", "sample_gallery").returncode == 0


PICKER_FAIL = {"flow": "archive_folders_settings", "phase": "launch1",
               "reason": "Error: timeout waiting for folder picker go-to sheet: no element", "steps": ["seeded"]}


def test_queue_stops_a_flow_after_the_same_step_fails_twice():
    """#605, the #600 scenario: the folder picker step keeps failing while the flow script is rewritten."""
    af = ("--flows", "archive_folders_settings")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        fail_env = dict(qe.env, MOCK_FAIL=json.dumps(PICKER_FAIL))
        # first failure
        c1 = _commit(qe.repo, "scripts/gui_validation/flow.js", "picker try 1", "drive the picker")
        assert qe.q_run("enqueue", "--pr", "40", "--sha", c1, *af).returncode == 3
        assert qe.q_run("run", env=fail_env).returncode == 1
        first = json.loads(qe.q_run("status", "--pr", "40").stdout)[0]
        assert first["failed_steps"] == {"archive_folders_settings": "launch1: waiting for folder picker go-to sheet"}, first
        # a new commit with a rewritten flow is still allowed once
        c2 = _commit(qe.repo, "scripts/gui_validation/flow.js", "picker try 2 (Cmd+Shift+G)", "drive it differently")
        assert qe.q_run("enqueue", "--pr", "40", "--sha", c2, *af).returncode == 3
        assert qe.q_run("run", env=fail_env).returncode == 1
        second = [t for t in json.loads(qe.q_run("status", "--pr", "40").stdout) if t["sha"] == c2][0]
        # same step twice in a row: no retry of that commit ...
        r = qe.q_run("retry", "--id", second["id"])
        assert r.returncode == 4 and "换验证方式或上报" in r.stdout, r.stdout
        # ... and no third commit of the same flow
        runs_before = len(qe.calls())
        c3 = _commit(qe.repo, "scripts/gui_validation/flow.js", "picker try 3", "yet another way")
        p = qe.q_run("enqueue", "--pr", "40", "--sha", c3, *af)
        assert p.returncode == 4 and "STOPPED" in p.stdout and "换验证方式或上报" in p.stdout, p.stdout
        assert first["id"] in p.stdout and second["id"] in p.stdout and "waiting for folder picker go-to sheet" in p.stdout
        assert "unverified" in p.stdout
        assert qe.q_run("run").returncode == 0 and len(qe.calls()) == runs_before, "nothing may be replayed"
        ck = qe.q_run("check", "--pr", "40", "--sha", c3, *af)
        assert ck.returncode == 1 and "STOPPED" in ck.stdout, ck.stdout
        # diagnostics kept: both failed runs still name their failures and evidence
        for t in json.loads(qe.q_run("status", "--pr", "40").stdout):
            assert t["failures"] and t["evidence_dir"] and os.path.isdir(t["evidence_dir"]), t
            assert t["failed_steps"]["archive_folders_settings"].endswith("folder picker go-to sheet")

        # another route still goes through: the same PR verifies other flows (CLI and offline tests cover the data)
        p = qe.q_run("enqueue", "--pr", "40", "--sha", c3, "--flows", "sample_gallery")
        assert p.returncode == 3, p.stdout
        assert qe.q_run("run").returncode == 0
        assert qe.q_run("check", "--pr", "40", "--sha", c3, "--flows", "sample_gallery").returncode == 0
        # other PRs are not affected
        o = _commit(qe.repo, "Sources/O.swift", "o", "other")
        assert qe.q_run("enqueue", "--pr", "41", "--sha", o, *af).returncode == 3

        # only an unblock with a reason lifts the stop, and the count starts again after it
        assert qe.q_run("unblock", "--pr", "40", *af).returncode == 77
        u = qe.q_run("unblock", "--pr", "40", *af, "--reason", "picker step removed; mapping checked through the CLI")
        assert u.returncode == 0 and "UNBLOCKED" in u.stdout, u.stdout
        assert qe.q_run("enqueue", "--pr", "40", "--sha", c3, *af).returncode == 3


def test_queue_stop_counts_only_consecutive_failures_at_one_step():
    """Progress is not stopped: another step, a pass in between, or an interrupted run resets nothing wrongly."""
    af = ("--flows", "archive_folders_settings")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)

        def once(pr, tag, fail=None, expect=3):
            sha = _commit(qe.repo, "Sources/S.swift", f"{pr}-{tag}", tag)
            p = qe.q_run("enqueue", "--pr", str(pr), "--sha", sha, *af)
            assert p.returncode == expect, p.stdout
            if expect == 3:
                qe.q_run("run", env=dict(qe.env, MOCK_FAIL=json.dumps(fail)) if fail else None)
            return sha

        step_a = dict(PICKER_FAIL)
        step_b = dict(PICKER_FAIL, phase="launch2", reason="Error: timeout waiting for changed PT row", steps=[])
        # fails at A, then at B (the first step was fixed): moving on, not stuck
        once(50, "a", step_a)
        once(50, "b", step_b)
        once(50, "c")  # allowed
        # A, a run where the flow passed the step (fails later only in evidence), A again: not consecutive
        once(51, "a", step_a)
        once(51, "pass")  # archive_folders_settings has extra checks the mock does not satisfy: fails at evidence
        once(51, "a2", step_a)
        once(51, "next")  # still allowed: the last two differ
        # a step known only by its last recorded step name is matched as well
        anon = dict(PICKER_FAIL, reason="Error: picker did not open", steps=["seeded"])
        once(52, "1", anon)
        once(52, "2", anon)
        once(52, "3", expect=4)


def test_queue_stop_ignores_failures_that_say_nothing_about_a_flow():
    """A flow that never started (another flow failed first) or a run that failed outside the flows is not stopped."""
    both = ("--flows", "archive_folders_settings,sample_gallery")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        env = dict(qe.env, MOCK_FAIL=json.dumps(PICKER_FAIL), MOCK_STOP_AFTER_FAIL="1")
        for tag in ("1", "2"):
            sha = _commit(qe.repo, "Sources/S.swift", tag, tag)
            assert qe.q_run("enqueue", "--pr", "70", "--sha", sha, *both).returncode == 3
            qe.q_run("run", env=env)
        t = json.loads(qe.q_run("status", "--pr", "70").stdout)[-1]
        assert t["not_counted"] == {"sample_gallery": "-: flow did not start"}, t
        sha = _commit(qe.repo, "Sources/S.swift", "3", "3")
        p = qe.q_run("enqueue", "--pr", "70", "--sha", sha, *both)
        assert p.returncode == 4 and "flow archive_folders_settings" in p.stdout and "flow sample_gallery" not in p.stdout, p.stdout
        p = qe.q_run("enqueue", "--pr", "70", "--sha", sha, "--flows", "sample_gallery")
        assert p.returncode == 3, p.stdout  # the flow that never got its turn can still be verified

        # twice outside any flow (run not proven to be in a VM): not a repeated step, nothing stopped
        vm_env = dict(qe.env, MOCK_NOT_IN_VM="1")
        for tag in ("4", "5"):
            sha = _commit(qe.repo, "Sources/S.swift", tag, tag)
            assert qe.q_run("enqueue", "--pr", "71", "--sha", sha, "--flows", "sample_gallery").returncode == 3
            assert qe.q_run("run", env=vm_env).returncode == 1
        t = json.loads(qe.q_run("status", "--pr", "71").stdout)[-1]
        assert t["failed_steps"] == {} and "(run)" in t["not_counted"], t
        sha = _commit(qe.repo, "Sources/S.swift", "6", "6")
        assert qe.q_run("enqueue", "--pr", "71", "--sha", sha, "--flows", "sample_gallery").returncode == 3


def test_queue_run_never_replays_a_stopped_flow():
    """A task queued before the stop (for example by an older queue version) is not replayed."""
    af = ("--flows", "archive_folders_settings")
    with tempfile.TemporaryDirectory() as td:
        qe = _QueueEnv(td)
        fail_env = dict(qe.env, MOCK_FAIL=json.dumps(PICKER_FAIL))
        for tag in ("1", "2"):
            sha = _commit(qe.repo, "Sources/S.swift", tag, tag)
            assert qe.q_run("enqueue", "--pr", "60", "--sha", sha, *af).returncode == 3
            qe.q_run("run", env=fail_env)
        sha3 = _commit(qe.repo, "Sources/S.swift", "3", "3")
        tid = f"pr60-{sha3[:12]}-1"
        json.dump({"id": tid, "pr": 60, "sha": sha3, "flows": ["archive_folders_settings"], "status": "pending",
                   "attempts": 0, "source_fp": "x", "fixture_fp": "y", "created_at": "9999", "history": []},
                  open(os.path.join(qe.q, "tasks", f"{tid}.json"), "w"))
        before = len(qe.calls())
        p = qe.q_run("run")
        assert "not run" in p.stdout and len(qe.calls()) == before, p.stdout
        assert qe.statuses()[tid] == "stopped"


def test_every_queue_flow_has_a_verifier_spec():
    """A flow the queue accepts but verify_replay.py does not know can only ever fail as "unknown flow"."""
    import importlib.util
    mods = {}
    for name in ("gui_queue", "verify_replay"):
        spec = importlib.util.spec_from_file_location(f"spinlab_{name}_specs", os.path.join(HERE, f"{name}.py"))
        mods[name] = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mods[name])
    missing = [f for f in mods["gui_queue"].KNOWN_FLOWS if f not in mods["verify_replay"].FLOW_SPECS]
    assert not missing, f"flows without a FLOW_SPECS entry in verify_replay.py: {missing}"


def test_flows_every_means_the_whole_list_and_all_stays_the_default_three():
    """The checkup replays "every" flow; a new flow must not be left out, and "all" must keep its meaning."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("spinlab_gui_queue_every", GUI_QUEUE_PY)
    q = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(q)
    assert q.parse_flows("every") == q.KNOWN_FLOWS and set(q.ALL_FLOWS) < set(q.KNOWN_FLOWS)
    assert q.parse_flows("all") == q.ALL_FLOWS


def test_guest_task_evidence_is_final_when_the_task_ends():
    """The driver daemon keeps writing after the task (it logs the guest's shutdown); the evidence must not change with it."""
    with tempfile.TemporaryDirectory() as td:
        home, out = os.path.join(td, "home"), os.path.join(td, "out")
        bindir, kit = os.path.join(home, ".local", "bin"), os.path.join(td, "kit")
        gv = os.path.join(kit, "repo", "scripts", "gui_validation")
        os.makedirs(bindir)
        os.makedirs(gv)
        late = os.path.join(td, "late")
        fake = os.path.join(bindir, "cua-driver")
        with open(fake, "w") as f:
            f.write("#!/bin/sh\ncase \"$1\" in\n  status) exit 1 ;;\n"
                    f"  serve) echo started; while [ ! -e '{late}' ]; do sleep 0.1; done; echo shutdown; touch '{late}.done' ;;\n"
                    "  *) echo '{}' ;;\nesac\n")
        replay = os.path.join(gv, "replay.sh")
        with open(replay, "w") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(fake, 0o755)
        os.chmod(replay, 0o755)
        tgz = os.path.join(td, "kit.tgz")
        subprocess.run(["tar", "czf", tgz, "-C", td, "kit"], check=True)
        try:
            subprocess.run(["/bin/zsh", os.path.join(HERE, "tart_guest_task.sh"), tgz, out, "area_smoke", "0" * 40],
                           env=dict(os.environ, HOME=home), check=True, timeout=60)
            log = os.path.join(out, "cua-serve.log")
            before = open(log).read()
        finally:
            open(late, "w").close()
        deadline = time.time() + 30
        while not os.path.exists(late + ".done") and time.time() < deadline:
            time.sleep(0.1)
        assert os.path.exists(late + ".done"), "the fake daemon never wrote its late line"
        assert "started" in before and open(log).read() == before, "the daemon still writes into the evidence folder"


def main():
    tests = [
        test_guest_task_evidence_is_final_when_the_task_ends,
        test_every_queue_flow_has_a_verifier_spec,
        test_flows_every_means_the_whole_list_and_all_stays_the_default_three,
        test_assert_all_windows_on_vd,
        test_gallery_phase_exact_counts_and_window_bounds,
        test_batch_screening_explicit_phase_and_confirm_sheet_vd,
        test_real_kill_verified_pid_from_safety_sh,
        test_real_watchdog_rejects_bad_focus_json,
        test_cross_process_clock_shared_between_pythons,
        test_real_task_vd_creator_cleanup_and_shared_reuse,
        test_real_task_vd_remove_failure_exits_nonzero,
        test_preflight_lock_screen_detection,
        test_prepare_fixture_v2_roots,
        test_prepare_fixture_3w_batch_recipe,
        test_failure_injection_matrix,
        test_replay_rejects_empty_or_none_flows_and_enforces_area_smoke_shots,
        test_verify_report_sha256_and_evidence_formatting,
        test_host_execution_refused_without_authorization_on_every_entry_point,
        test_verify_replay_path_map_for_guest_evidence,
        test_queue_offline_pending_supersede_batch_and_delivery_check,
        test_queue_stale_evidence_is_reenqueued_and_reaccepted,
        test_queue_interruption_recovery_and_host_load,
        test_queue_tart_unavailable_does_not_burn_attempts,
        test_queue_reused_evidence_supersedes_intermediate_commit,
        test_queue_stops_a_flow_after_the_same_step_fails_twice,
        test_queue_stop_counts_only_consecutive_failures_at_one_step,
        test_queue_stop_ignores_failures_that_say_nothing_about_a_flow,
        test_queue_run_never_replays_a_stopped_flow,
    ]
    # The mock-driven suites above run the real scripts against a logging fake cua-driver (no display, no app).
    # They need the host guard satisfied in an isolated fake HOME; the guard tests above remove/break this record.
    with tempfile.TemporaryDirectory() as auth_td:
        trusted_dir = os.path.join(auth_td, ".config", "spinlab")
        os.makedirs(trusted_dir, mode=0o700, exist_ok=True)
        auth = os.path.join(trusted_dir, "mock_only_auth.json")
        json.dump({"authorized_by": "Jack", "reason": "mock cua-driver only", "granted_at": "2026-12-16"}, open(auth, "w"))
        os.chmod(auth, 0o600)
        os.environ["HOME"] = auth_td
        os.environ["SPINLAB_HOST_GUI_AUTH_FILE"] = auth
        _run_all(tests)


def _run_all(tests):
    for fn in tests:
        fn()
        print(f"PASS: {fn.__name__}")
    print(f"OK: {len(tests)} offline test suites passed (0 virtual displays created, 0 GUI apps launched)")


if __name__ == "__main__":
    sys.exit(main())
