"""Tests for scripts/check_file_size.py: large files and large types may only shrink."""
import importlib.util
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_file_size.py"
_spec = importlib.util.spec_from_file_location("check_file_size", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(guard)

LIMIT = guard.FILE_LIMIT


class GuardTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.baseline = self.root / "baseline.json"

    def tearDown(self):
        self._tmp.cleanup()

    def write(self, rel, lines):
        path = self.root / "Sources" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("\n".join(["// x"] * lines) + "\n", encoding="utf-8")

    def run_guard(self, *extra):
        out = io.StringIO()
        with redirect_stdout(out):
            code = guard.main(["--root", str(self.root), "--baseline", str(self.baseline), *extra])
        return code, out.getvalue()

    def seed(self):
        """Record the current tree as the first baseline."""
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)

    def test_small_tree_passes_without_baseline(self):
        self.write("A/Small.swift", 10)
        self.assertEqual(self.run_guard()[0], 0)

    def test_new_file_over_the_limit_fails_with_how_to_fix(self):
        self.write("A/Big.swift", 10)
        self.seed()
        self.write("A/New.swift", LIMIT + 1)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("A/New.swift", out)
        self.assertIn("new file or a new module", out)

    def test_previously_small_file_growing_over_the_limit_fails(self):
        self.write("A/Grow.swift", LIMIT)
        self.seed()
        self.write("A/Grow.swift", LIMIT + 1)
        self.assertEqual(self.run_guard()[0], 1)

    def test_baselined_file_that_grows_fails(self):
        self.write("A/Big.swift", LIMIT + 50)
        self.seed()
        self.assertEqual(self.run_guard()[0], 0)
        self.write("A/Big.swift", LIMIT + 51)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("grew to", out)

    def test_type_growing_through_a_new_extension_file_fails(self):
        self.write("A/Store.swift", 600)
        self.write("A/Store+Old.swift", 300)
        self.seed()
        self.write("B/Store+Feature.swift", 10)  # every file stays small, the type grows
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("type Store grew to 910", out)

    def test_new_type_over_the_limit_across_extensions_fails(self):
        self.write("A/Other.swift", 10)
        self.seed()
        self.write("A/Store.swift", 500)
        self.write("A/Store+Feature.swift", 400)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("type Store has 900 lines", out)

    def test_shrinking_requires_and_allows_tightening(self):
        self.write("A/Big.swift", LIMIT + 50)
        self.seed()
        self.write("A/Big.swift", LIMIT + 10)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("--update-baseline", out)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text())["files"]["Sources/A/Big.swift"], LIMIT + 10)
        self.assertEqual(self.run_guard()[0], 0)
        # Once under the limit the entry is dropped.
        self.write("A/Big.swift", 100)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text()), {"files": {}, "types": {}})

    def test_update_refuses_to_record_growth(self):
        self.write("A/Big.swift", LIMIT + 50)
        self.seed()
        before = self.baseline.read_text()
        self.write("A/Big.swift", LIMIT + 60)
        code, out = self.run_guard("--update-baseline")
        self.assertEqual(code, 1)
        self.assertIn("Refusing", out)
        self.assertEqual(self.baseline.read_text(), before)

    def test_baseline_may_not_be_raised_or_extended_against_the_target_branch(self):
        base = self.root / "base.json"
        base.write_text(json.dumps({"files": {"Sources/A/Big.swift": 900}, "types": {"Big": 900}}))
        self.write("A/Big.swift", 950)
        self.baseline.write_text(json.dumps({"files": {"Sources/A/Big.swift": 950}, "types": {"Big": 950}}))
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("raised from 900 to 950", out)

        self.write("A/Big.swift", 900)
        self.write("A/Huge.swift", 1000)
        self.baseline.write_text(json.dumps({
            "files": {"Sources/A/Big.swift": 900, "Sources/A/Huge.swift": 1000},
            "types": {"Big": 900, "Huge": 1000}}))
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("new files entry Sources/A/Huge.swift", out)

    def test_moving_a_file_to_another_folder_is_not_a_raise(self):
        base = self.root / "base.json"
        base.write_text(json.dumps({"files": {"Sources/App/Big.swift": 900}, "types": {"Big": 900}}))
        self.write("Library/Big.swift", 900)
        self.baseline.write_text(json.dumps({"files": {"Sources/Library/Big.swift": 900}, "types": {"Big": 900}}))
        self.assertEqual(self.run_guard("--base-baseline", str(base))[0], 0)

    def test_moving_a_baselined_file_can_be_recorded_and_checked(self):
        self.write("App/Big.swift", LIMIT + 50)
        self.seed()
        base = self.root / "base.json"
        base.write_text(self.baseline.read_text())
        (self.root / "Sources/App/Big.swift").unlink()
        self.write("Library/Big.swift", LIMIT + 50)
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("moved to Sources/Library/Big.swift", out)
        self.assertNotIn("over the", out)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertIn("Sources/Library/Big.swift", json.loads(self.baseline.read_text())["files"])
        self.assertEqual(self.run_guard("--base-baseline", str(base))[0], 0)
        # A moved file still may not grow.
        self.write("Library/Big.swift", LIMIT + 51)
        self.assertEqual(self.run_guard()[0], 1)

    def test_one_moved_entry_cannot_vouch_for_a_second_new_file_of_the_same_name(self):
        base = self.root / "base.json"
        base.write_text(json.dumps({"files": {"Sources/App/Big.swift": 900}, "types": {"Big": 1800}}))
        self.write("A/Big.swift", 900)
        self.write("B/Big.swift", 900)
        self.baseline.write_text(json.dumps({
            "files": {"Sources/A/Big.swift": 900, "Sources/B/Big.swift": 900}, "types": {"Big": 1800}}))
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("new files entry Sources/B/Big.swift", out)
        # Without the base baseline, the tree check also refuses the second file.
        self.baseline.write_text(json.dumps({"files": {"Sources/App/Big.swift": 900}, "types": {"Big": 1800}}))
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("file Sources/B/Big.swift has 900 lines", out)

    def test_real_repository_matches_its_baseline(self):
        repo = SCRIPT.parents[1]
        out = io.StringIO()
        with redirect_stdout(out):
            code = guard.main(["--root", str(repo)])
        self.assertEqual(code, 0, out.getvalue())


if __name__ == "__main__":
    unittest.main()
