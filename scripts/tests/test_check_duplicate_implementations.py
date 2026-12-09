"""Tests for scripts/check_duplicate_implementations.py: shared behaviour is not copied per store."""
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_duplicate_implementations.py"
_spec = importlib.util.spec_from_file_location("check_duplicate_implementations", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)

TITLE_A = """
extension AStore {
    /// Sets the title.
    func updatePlotTitle(_ title: String) {
        tabs.updateTitleOverride(title)
        _rerenderActiveTab()
    }
    var showPlotGrid: Bool {
        get { tabs.showPlotGrid }
        set { tabs.showPlotGrid = newValue }
    }
}
"""
# The same members, written differently only in whitespace, comments, `self.` and `_` names.
TITLE_B = """
final class BStore {
    func updatePlotTitle(_ title: String) {
        self.tabs.updateTitleOverride(title)   // keep in sync
        _rerenderCurrentTab()
    }
    var showPlotGrid: Bool { get { tabs.showPlotGrid } set { tabs.showPlotGrid = newValue } }
}
"""
TITLE_DIFFERENT = """
final class CStore {
    func updatePlotTitle(_ title: String) {
        tabs.updateTitleOverride(title)
        tabs.legendAnchor = ""
        _rerenderActiveTab()
    }
}
"""


class ScanTests(unittest.TestCase):
    def keys(self, source):
        return [(m.key, m.body) for m in guard.members_in("W", "p.swift", source)]

    def test_functions_and_computed_properties_are_found(self):
        keys = [k for k, _ in self.keys(TITLE_A)]
        self.assertEqual(keys, ["func updatePlotTitle(_ title: String)", "var showPlotGrid: Bool"])

    def test_normalisation_ignores_whitespace_comments_self_and_private_names(self):
        self.assertEqual(self.keys(TITLE_A), self.keys(TITLE_B))

    def test_a_different_body_is_not_a_copy(self):
        self.assertNotEqual(self.keys(TITLE_A)[0], self.keys(TITLE_DIFFERENT)[0])

    def test_requirements_and_stored_properties_have_no_body(self):
        src = ("protocol P {\n func f(_ x: Int)\n var y: Int { get }\n}\n"
               "final class S {\n var z: Int = 0\n var w: Int = 1 { didSet { print(w) } }\n}\n")
        self.assertEqual(self.keys(src), [])

    def test_strings_are_kept_so_different_literals_differ(self):
        a = self.keys('func f() { print("AHE") }\n')
        b = self.keys('func f() { print("IV") }\n')
        self.assertNotEqual(a, b)


class GuardTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        (self.root / guard.WORKFLOWS).mkdir(parents=True)
        self.baseline = self.root / "baseline.json"
        self.write_baseline({})

    def tearDown(self):
        self._tmp.cleanup()

    def store(self, workflow, source, name="Store.swift"):
        path = self.root / guard.WORKFLOWS / workflow / "State" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source, encoding="utf-8")

    def write_baseline(self, data, path=None):
        (path or self.baseline).write_text(json.dumps(data), encoding="utf-8")

    def run_guard(self, *extra):
        out = io.StringIO()
        with redirect_stdout(out):
            code = guard.main(["--root", str(self.root), "--baseline", str(self.baseline), *extra])
        return code, out.getvalue()

    def test_distinct_stores_pass(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_DIFFERENT)
        self.assertEqual(self.run_guard()[0], 0)

    def test_a_new_copy_fails_with_the_fix(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_B)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("func updatePlotTitle(_ title: String)", out)
        self.assertIn("shared protocol's default implementation", out)
        self.assertIn("AHE/State/Store.swift", out)

    def test_copies_in_one_workflow_and_outside_state_are_not_counted(self):
        self.store("AHE", TITLE_A)
        self.store("AHE", TITLE_B, name="Store+Other.swift")
        path = self.root / guard.WORKFLOWS / "IV" / "UI" / "View.swift"
        path.parent.mkdir(parents=True)
        path.write_text(TITLE_B, encoding="utf-8")
        self.assertEqual(self.run_guard()[0], 0)

    def test_recorded_copies_pass_and_a_further_copy_fails(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_B)
        self.write_baseline({"func updatePlotTitle(_ title: String)": 1, "var showPlotGrid: Bool": 1})
        self.assertEqual(self.run_guard()[0], 0)
        self.store("RT", TITLE_A)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("2 extra time(s)", out)

    def test_fewer_copies_must_tighten_the_baseline(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_B)
        self.write_baseline({"func updatePlotTitle(_ title: String)": 2, "var showPlotGrid: Bool": 1})
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("tighten the baseline", out)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text()),
                         {"func updatePlotTitle(_ title: String)": 1, "var showPlotGrid: Bool": 1})
        self.assertEqual(self.run_guard()[0], 0)

    def test_update_refuses_to_record_a_new_copy(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_B)
        code, out = self.run_guard("--update-baseline")
        self.assertEqual(code, 1)
        self.assertIn("Refusing", out)
        self.assertEqual(json.loads(self.baseline.read_text()), {})

    def test_baseline_may_not_be_raised_or_extended_against_the_target_branch(self):
        self.store("AHE", TITLE_A)
        self.store("IV", TITLE_B)
        self.store("RT", TITLE_B)
        self.write_baseline({"func updatePlotTitle(_ title: String)": 2, "var showPlotGrid: Bool": 2})
        base = self.root / "base.json"
        self.write_baseline({"func updatePlotTitle(_ title: String)": 1}, path=base)
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("raised from 1 to 2", out)
        self.assertIn("new entry `var showPlotGrid: Bool`", out)

    def test_missing_workflow_folder_is_a_tool_error(self):
        empty = tempfile.TemporaryDirectory()
        self.addCleanup(empty.cleanup)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(guard.main(["--root", empty.name]), 2)


class RepositoryTests(unittest.TestCase):
    def test_the_repository_passes_with_its_baseline(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(guard.main([]), 0)

    def test_the_plot_style_edits_are_written_once(self):
        """Issue #337: the style edits live in WorkbenchTabRenderedPlotStore, not in each store."""
        baseline = guard.load(guard.ROOT / guard.BASELINE)
        for member in ("func updatePlotTitle(_ title: String)", "func updateXAxisLabel(_ label: String)",
                       "func updateYAxisLabel(_ label: String)", "var showPlotGrid: Bool",
                       "func updateAxisBound(_ bound: AxisRangeBound, value: Double?)"):
            self.assertNotIn(member, baseline)


if __name__ == "__main__":
    unittest.main()
