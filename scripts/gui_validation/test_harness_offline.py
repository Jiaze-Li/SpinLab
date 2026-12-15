#!/usr/bin/env python3
"""Offline deterministic tests for SpinLab GUI validation harness logic.

Uses a mock `cua` runtime in Node and local shell checks. NEVER launches
SpinLabGUITest, NEVER creates virtual displays, and NEVER touches the desktop.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
HELPERS_JS = os.path.join(HERE, "flow_helpers.js")
GALLERY_JS = os.path.join(HERE, "sample_gallery_flow.js")
BATCH_JS = os.path.join(HERE, "three_omega_batch_screening_flow.js")
RUN_SESSION_SH = os.path.join(HERE, "run_session.sh")
LAUNCH_SH = os.path.join(HERE, "launch.sh")


def run_node(js_code):
    proc = subprocess.run(
        ["node", "-e", js_code],
        capture_output=True,
        text=True,
        timeout=15,
    )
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
const cua = {{
  listWindows: async () => ({{ windows: {json.dumps(wins)} }}),
  sleep: async () => {{}},
}};
{helpers}
(async () => {{
  await SL.assertAllWindowsOnVD(12345, {json.dumps(vd)}, {json.dumps(name)});
  console.log("OK");
}})().catch(e => {{ console.error(e.message); process.exit(1); }});
"""
        rc, out, err = run_node(js)
        assert (rc == 0) == expect_ok, f"VD case {name}: expected ok={expect_ok}, got rc={rc}, out={out}, err={err}"


def make_gallery_mock(first_plot_text, gal_bounds=None):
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
            : "1 plot AHE_10K.dat"
        }};
      }}
      return {{
        tree_markdown: "SamplePlotsOverview.FormalPlot. Recommended: replace AHE field loop Saved a new plot to the Library."
      }};
    }},
  }}),
}};
"""


def test_gallery_phase_and_window_bounds():
    # Valid launch1 (4 plots)
    rc, out, err = run_mock_flow(GALLERY_JS, "launch1", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc == 0 and '"count":4' in out, f"gallery launch1 failed: {rc} {out} {err}"

    # Valid launch2 (5 plots)
    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("5 plots"))
    assert rc == 0 and '"count":5' in out, f"gallery launch2 failed: {rc} {out} {err}"

    # Counterexample 4->4: launch2 sees only 4 plots
    rc, out, err = run_mock_flow(GALLERY_JS, "launch2", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc != 0 and "Phase mismatch on launch2" in err, f"4->4 not rejected: {rc} {out} {err}"

    # Counterexample 5->5: launch1 sees already 5 plots
    rc, out, err = run_mock_flow(GALLERY_JS, "launch1", "-1440,0,1440,900", make_gallery_mock("5 plots"))
    assert rc != 0 and "Phase mismatch on launch1" in err, f"5->5 not rejected: {rc} {out} {err}"

    # Invalid / missing expected phase
    rc, out, err = run_mock_flow(GALLERY_JS, "unknown", "-1440,0,1440,900", make_gallery_mock("4 plots"))
    assert rc != 0 and "Invalid or missing expected phase" in err, f"invalid phase not rejected: {rc} {out} {err}"

    # Gallery window spawned outside virtual display (on physical screen)
    rc, out, err = run_mock_flow(
        GALLERY_JS,
        "launch1",
        "-1440,0,1440,900",
        make_gallery_mock("4 plots", gal_bounds={"x": 200, "y": 100, "width": 920, "height": 600}),
    )
    assert rc != 0 and "Window outside virtual display during gallery_first" in err, f"outside gallery not rejected: {rc} {out} {err}"


def make_batch_mock(inbox_text):
    return f"""
const mainWin = {{ window_id: 1, title: "SpinLabGUITest", is_on_screen: true, bounds: {{ x: -1440, y: 30, width: 1440, height: 870 }} }};
const cua = {{
  sleep: async () => {{}},
  listWindows: async () => ({{ windows: [mainWin] }}),
  getApp: async () => ({{
    query: async ({{ role, name }}) => role === "button" ? [{{ element_token: "m:" + name, label: name }}] : [],
    click: async () => {{}},
    getState: async () => ({{ tree_markdown: {json.dumps(inbox_text)} }}),
  }}),
}};
"""


def test_batch_screening_explicit_phase():
    # launch1 on empty Inbox must fail
    rc, out, err = run_mock_flow(BATCH_JS, "launch1", "-1440,0,1440,900", make_batch_mock("No pending files"))
    assert rc != 0 and "Phase mismatch on launch1" in err, f"batch empty launch1 not rejected: {rc} {out} {err}"

    # launch2 with pending files still present must fail
    rc, out, err = run_mock_flow(BATCH_JS, "launch2", "-1440,0,1440,900", make_batch_mock("PPMS_20261215_100000"))
    assert rc != 0 and "Phase mismatch on launch2" in err, f"batch pending launch2 not rejected: {rc} {out} {err}"

    # missing/invalid phase must fail
    rc, out, err = run_mock_flow(BATCH_JS, "", "-1440,0,1440,900", make_batch_mock("No pending files"))
    assert rc != 0 and "Invalid or missing expected phase" in err, f"batch invalid phase not rejected: {rc} {out} {err}"


def test_pid_identity_guard():
    script = """
kill_verified_pid() {
  local pid="$1" expected_start="$2" expected_exe="$3"
  [[ -n "$pid" && -n "$expected_start" && -n "$expected_exe" ]] || return 0
  kill -0 "$pid" 2>/dev/null || return 0
  local cur_start cur_exe
  cur_start=$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//' || true)
  cur_exe=$(ps -o comm= -p "$pid" 2>/dev/null || true)
  if [[ "$cur_start" == "$expected_start" && "$cur_exe" == "$expected_exe" ]]; then
    kill "$pid"
  else
    echo "REFUSED_MISMATCH"
  fi
}
sleep 5 &
SPID=$!
MSG=$(kill_verified_pid "$SPID" "Thu Jan  1 00:00:00 1970" "/nonexistent/SpinLabGUITest")
echo "MSG=$MSG"
kill -0 "$SPID" 2>/dev/null && echo "ALIVE=YES" || echo "ALIVE=NO"
kill "$SPID" 2>/dev/null || true
"""
    proc = subprocess.run(["zsh", "-c", script], capture_output=True, text=True, timeout=10)
    assert proc.returncode == 0, proc.stderr
    assert "MSG=REFUSED_MISMATCH" in proc.stdout and "ALIVE=YES" in proc.stdout, proc.stdout


def test_task_scoped_vd_contract():
    rs = open(RUN_SESSION_SH, "r", encoding="utf-8").read()
    assert "--vd-state)" in rs, "run_session.sh missing --vd-state"
    assert "VD_OWNED=0" in rs and "VD_OWNED -eq 1" in rs, "run_session.sh missing VD_OWNED ownership guard"
    assert "kill_verified_pid" in rs, "run_session.sh missing kill_verified_pid"
    ls = open(LAUNCH_SH, "r", encoding="utf-8").read()
    assert "kill_verified_pid" in ls, "launch.sh missing kill_verified_pid"


def main():
    tests = [
        test_assert_all_windows_on_vd,
        test_gallery_phase_and_window_bounds,
        test_batch_screening_explicit_phase,
        test_pid_identity_guard,
        test_task_scoped_vd_contract,
    ]
    for fn in tests:
        fn()
        print(f"PASS: {fn.__name__}")
    print(f"OK: {len(tests)} offline test suites passed (0 virtual displays created, 0 GUI apps launched)")


if __name__ == "__main__":
    sys.exit(main())
