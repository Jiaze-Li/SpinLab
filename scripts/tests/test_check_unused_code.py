"""Tests for scripts/check_unused_code.py: unused code is found and its baseline only shrinks.

The baseline tests feed recorded Periphery results and run anywhere. ``FixtureScanTests`` runs the
real build and Periphery scan on scripts/tests/unused_code_fixture (system callbacks must not be
reported); it needs macOS and Periphery. Where those are missing it is skipped, unless
``REQUIRE_PERIPHERY=1`` (set in CI), which turns the skip into a failure.
"""
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_unused_code.py"
FIXTURE = Path(__file__).resolve().parent / "unused_code_fixture"
_spec = importlib.util.spec_from_file_location("check_unused_code", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)


def item(name, kind="function.method.instance", usr=None, location="Sources/App/A.swift:3:10",
         hints=("unused",)):
    return {"name": name, "kind": kind, "ids": [usr or f"s:usr_{name}"], "hints": list(hints),
            "location": location}


OLD = item("oldHelper()")
SETTER_ONLY = item("draft", kind="var.instance", hints=("assignOnlyProperty",))
NEW = item("newHelper()", location="Sources/App/B.swift:9:10")


class GuardRun:
    def __init__(self, results, baseline=None, base=None):
        self.dir = Path(tempfile.mkdtemp())
        self.results = self.dir / "results.json"
        self.results.write_text(json.dumps(results))
        self.baseline = self.dir / "baseline.json"
        if baseline is not None:
            self.baseline.write_text(json.dumps(baseline))
        self.base = None
        if base is not None:
            self.base = self.dir / "base.json"
            self.base.write_text(json.dumps(base))

    def run(self, *extra):
        args = ["--root", str(self.dir), "--results", str(self.results),
                "--baseline", str(self.baseline), *extra]
        if self.base:
            args += ["--base-baseline", str(self.base)]
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = guard.main(args)
        return code, out.getvalue() + err.getvalue()

    def recorded(self):
        return json.loads(self.baseline.read_text())


def key(entry):
    return guard.findings_from([entry])[0].key


class BaselineTests(unittest.TestCase):
    def test_recorded_findings_pass(self):
        baseline = {key(OLD): 1, key(SETTER_ONLY): 1}
        code, out = GuardRun([OLD, SETTER_ONLY], baseline, base=baseline).run()
        self.assertEqual(code, 0, out)

    def test_new_unused_code_fails_with_how_to_fix(self):
        baseline = {key(OLD): 1}
        code, out = GuardRun([OLD, NEW], baseline, base=baseline).run()
        self.assertEqual(code, 1)
        self.assertIn("Sources/App/B.swift:9:10: unused method newHelper()", out)
        self.assertIn("Delete it", out)

    def test_set_but_never_read_property_is_reported(self):
        code, out = GuardRun([SETTER_ONLY], {}, base={}).run()
        self.assertEqual(code, 1)
        self.assertIn("property (set but never read) draft", out)

    def test_second_unused_overload_with_same_name_fails(self):
        twin = item("oldHelper()", usr="s:usr_other_overload", location="Sources/App/C.swift:1:6")
        baseline = {key(OLD): 1}
        code, out = GuardRun([OLD, twin], baseline, base=baseline).run()
        self.assertEqual(code, 1)
        self.assertIn("Sources/App/C.swift:1:6", out)

    def test_moving_a_file_keeps_its_entries(self):
        moved = dict(OLD, location="Sources/Other/Moved.swift:40:10")
        baseline = {key(OLD): 1}
        code, out = GuardRun([moved], baseline, base=baseline).run()
        self.assertEqual(code, 0, out)

    def test_private_declaration_key_does_not_depend_on_the_machine(self):
        here = item("flag", kind="var.instance", location="Sources/App/View.swift:5:17",
                    usr="s:3App4ViewV4flag33_8C5D12F1E4D550B479C24E88BE4B54FCLLSbvp")
        there = dict(here, ids=["s:3App4ViewV4flag33_0123456789ABCDEF0123456789ABCDEFLLSbvp"])
        self.assertEqual(key(here), key(there))
        self.assertIn("flag<View.swift>LLSbvp", key(here))

    def test_deleted_code_requires_tightening(self):
        baseline = {key(OLD): 1, key(SETTER_ONLY): 1}
        run = GuardRun([OLD], baseline, base=baseline)
        code, out = run.run()
        self.assertEqual(code, 1)
        self.assertIn("tighten the baseline", out)
        code, out = run.run("--update-baseline")
        self.assertEqual(code, 0, out)
        self.assertEqual(run.recorded(), {key(OLD): 1})
        code, out = run.run()
        self.assertEqual(code, 0, out)

    def test_update_refuses_to_record_new_unused_code(self):
        run = GuardRun([OLD, NEW], {key(OLD): 1})
        code, out = run.run("--update-baseline")
        self.assertEqual(code, 1)
        self.assertIn("may only shrink", out)
        self.assertEqual(run.recorded(), {key(OLD): 1})

    def test_baseline_may_not_grow_against_target_branch(self):
        grown = {key(OLD): 1, key(NEW): 1}
        code, out = GuardRun([OLD, NEW], grown, base={key(OLD): 1}).run()
        self.assertEqual(code, 1)
        self.assertIn(f"new entry `{key(NEW)}`", out)

    def test_baseline_count_may_not_rise_against_target_branch(self):
        code, out = GuardRun([OLD, OLD], {key(OLD): 2}, base={key(OLD): 1}).run()
        self.assertEqual(code, 1)
        self.assertIn("raised from 1 to 2", out)

    def test_parameters_imports_and_tests_are_not_reported(self):
        ignored = [item("sender", kind="var.parameter"), item("SpinLabCore", kind="module"),
                   item("helper()", location="Tests/AppTests/T.swift:2:6")]
        code, out = GuardRun(ignored, {}, base={}).run()
        self.assertEqual(code, 0, out)

    def test_result_without_symbol_id_is_a_tool_error(self):
        broken = dict(OLD, ids=[])
        code, out = GuardRun([broken], {}).run()
        self.assertEqual(code, 2)


class RepositoryBaselineTests(unittest.TestCase):
    def test_checked_in_baseline_is_well_formed(self):
        baseline = guard.load(SCRIPT.parent / "unused_code_baseline.json")
        self.assertTrue(all(value >= 1 for value in baseline.values()))
        self.assertTrue(all(" @ s:" in entry for entry in baseline))


class FixtureScanTests(unittest.TestCase):
    """The real scan reports only the fixture's unused code, not system-used code."""

    def test_only_unused_and_test_only_code_is_reported(self):
        available = sys.platform == "darwin" and shutil.which("swift") and (
            os.environ.get("PERIPHERY") or shutil.which("periphery"))
        if not available:
            if os.environ.get("REQUIRE_PERIPHERY") == "1":
                self.fail("REQUIRE_PERIPHERY=1 but swift or periphery is not available")
            self.skipTest("needs macOS, swift and periphery")
        work = Path(tempfile.mkdtemp())
        root = work / "fixture"
        shutil.copytree(FIXTURE, root)
        try:
            names = {i["name"] for i in guard.scan(root) if i["kind"] not in guard.SKIPPED_KINDS}
        finally:
            shutil.rmtree(work, ignore_errors=True)
        self.assertEqual(names, {"unusedHelper()", "testOnlyHelper()", "UnusedType"})


if __name__ == "__main__":
    unittest.main()
