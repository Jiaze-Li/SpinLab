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


def test_prepare_fixture_3w_batch_recipe():
    # #540: verify --preset 3w-batch --export-dir builds isolated fixture and rewrites pending_imports.json paths.
    with tempfile.TemporaryDirectory() as td:
        real_td = os.path.realpath(td)
        exp = os.path.join(real_td, "export")
        os.makedirs(os.path.join(exp, "library", "batches", "PN", "PN901"))
        open(os.path.join(exp, "library", "batches", "PN", "PN901", "batch.json"), "w").write("{}")
        inc_file = os.path.join(exp, "incoming_batch", "PN901_SUB", "run1.csv")
        os.makedirs(os.path.dirname(inc_file))
        open(inc_file, "w").write("a,b\n1,2\n")
        pending = [{"id": "1", "sourceFilePath": inc_file}]
        open(os.path.join(exp, "pending_imports.json"), "w").write(json.dumps(pending))

        fx = os.path.join(real_td, "fx_3w_batch")
        p = subprocess.run(
            [PREPARE_FIXTURE_SH, "--preset", "3w-batch", "--export-dir", exp, fx],
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert p.returncode == 0, f"prepare_fixture failed: {p.stdout} {p.stderr}"
        assert os.path.isfile(os.path.join(fx, "config", "rules_book", "measurement_mappings.json"))
        assert os.path.isfile(os.path.join(fx, "library", ".spinlab-isolated-test-root"))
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


def main():
    tests = [
        test_assert_all_windows_on_vd,
        test_gallery_phase_exact_counts_and_window_bounds,
        test_batch_screening_explicit_phase_and_confirm_sheet_vd,
        test_real_kill_verified_pid_from_safety_sh,
        test_real_watchdog_rejects_bad_focus_json,
        test_cross_process_clock_shared_between_pythons,
        test_real_task_vd_creator_cleanup_and_shared_reuse,
        test_real_task_vd_remove_failure_exits_nonzero,
        test_preflight_lock_screen_detection,
        test_prepare_fixture_3w_batch_recipe,
        test_failure_injection_matrix,
        test_replay_rejects_empty_or_none_flows_and_enforces_area_smoke_shots,
        test_verify_report_sha256_and_evidence_formatting,
    ]
    for fn in tests:
        fn()
        print(f"PASS: {fn.__name__}")
    print(f"OK: {len(tests)} offline test suites passed (0 virtual displays created, 0 GUI apps launched)")


if __name__ == "__main__":
    sys.exit(main())
