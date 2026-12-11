"""Tests for scripts/check_library_failures_reported.py: Library read/write failures are reported."""
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_library_failures_reported.py"
_spec = importlib.util.spec_from_file_location("check_library_failures_reported", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)

FILE = "Sources/SpinLabApp/Library/Storage/SomeWriter.swift"
RULES_FILE = "Sources/SpinLabApp/Rules/Logic/SomeRuleLoader.swift"
OUTSIDE = "Sources/SpinLabApp/Workbench/Shell/Logic/Other.swift"


def kinds(source):
    return [f.kind for f in guard.scan_file(FILE, source)]


def wrap(body):
    return f"func f() -> Bool {{\n do {{\n  try data.write(to: url)\n }} catch {{\n{body}\n }}\n return true\n}}\n"


class ScanTests(unittest.TestCase):
    def test_catch_that_only_returns_false_is_found(self):
        self.assertEqual(kinds(wrap("  return false")), ["catch"])

    def test_catch_that_only_prints_to_stderr_is_found(self):
        src = wrap('  fputs("write failed: \\(error)\\n", stderr)\n  print(error)\n  return false')
        self.assertEqual(kinds(src), ["catch"])

    def test_catch_that_reports_passes(self):
        for body in ("  throw error",
                     '  AppLogger.shared.error("write failed")',
                     "  LibraryLogger.log(x)",
                     "  return .failure(.corrupted)",
                     '  return .failure(message: "Stopped: \\(error.localizedDescription)")',
                     "  lastError = error",
                     "  restoreFailed = true",
                     "  summary.markFailures += 1",
                     '  return .unreadable(reason: "corrupt")'):
            self.assertEqual(kinds(wrap(body)), [], body)

    def test_named_binding_counts_as_handed_on(self):
        src = "do { try a() } catch let problem {\n errors.append(problem)\n}\n"
        self.assertEqual(kinds(src), [])
        src = "do { try a() } catch let problem {\n return nil\n}\n"
        self.assertEqual(kinds(src), ["catch"])

    def test_typed_catch_without_a_condition_is_checked(self):
        src = "do { try a() } catch let e as LibraryIndexSyncError {\n return nil\n}\n"
        self.assertEqual(kinds(src), ["catch"])
        for cast in ("LibraryIndexSyncError?", "Wrapped<Failure>", "any LocalizedError & Sendable"):
            src = f"do {{ try a() }} catch let e as {cast} {{\n return nil\n}}\n"
            self.assertEqual(kinds(src), ["catch"], cast)
        src = "do { try a() } catch let e as LibraryIndexSyncError {\n lastIssue = e\n}\n"
        self.assertEqual(kinds(src), [])

    def test_catch_with_a_pattern_is_a_deliberate_decision(self):
        src = ("do { try a() } catch let e as NSError where e.code == NSFileReadNoSuchFileError {\n"
               " return nil\n} catch CocoaError.fileNoSuchFile {\n return nil\n}\n")
        self.assertEqual(kinds(src), [])

    def test_failure_handled_marker_needs_a_reason(self):
        self.assertEqual(kinds(wrap("  // failure-handled: fails closed\n  return true")), [])
        self.assertEqual(kinds(wrap("  // failure-handled:\n  return true")), ["catch"])

    def test_try_question_on_io_is_found(self):
        src = ("let d = try? Data(contentsOf: url)\n"
               "try? fileManager.moveItem(at: a, to: b)\n"
               "guard let s = try? reader.loadSidecar(at: url).get() else { return false }\n"
               "let v = try? JSONDecoder().decode(T.self, from: d)\n")
        self.assertEqual(kinds(src), ["try?", "try?", "try?", "try?"])

    def test_try_question_exemptions(self):
        src = ("defer { try? fileManager.removeItem(at: tmp) }\n"
               "if let v = try? c.decode(String.self) { x = v }\n"
               "let n = try? Int(parse: s)\n"
               "// try? Data(contentsOf: url)\n"
               'let t = "try? Data(contentsOf: url)"\n')
        self.assertEqual(kinds(src), [])


class GuardTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.baseline = self.root / "baseline.json"
        self.baseline.write_text("{}\n", encoding="utf-8")

    def tearDown(self):
        self._tmp.cleanup()

    def write(self, rel, source):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source, encoding="utf-8")

    def run_guard(self, *extra):
        out = io.StringIO()
        with redirect_stdout(out):
            code = guard.main(["--root", str(self.root), "--baseline", str(self.baseline), *extra])
        return code, out.getvalue()

    def silent(self, n=1):
        return "".join(f"let d{i} = try? Data(contentsOf: url)\n" for i in range(n))

    def test_code_outside_library_is_not_scanned(self):
        self.write(OUTSIDE, self.silent())
        self.assertEqual(self.run_guard()[0], 0)

    def test_new_silent_failure_fails_with_location_and_how_to_fix(self):
        self.write(FILE, self.silent())
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn(f"{FILE}:1", out)
        self.assertIn("AppLogger", out)

    def test_update_baseline_refuses_to_record_a_new_finding(self):
        self.write(FILE, self.silent())
        self.assertEqual(self.run_guard("--update-baseline")[0], 1)
        self.assertEqual(json.loads(self.baseline.read_text()), {})

    def test_recorded_findings_may_not_grow_and_fixed_ones_tighten(self):
        self.write(FILE, self.silent(2))
        self.baseline.write_text(json.dumps({FILE: 2}), encoding="utf-8")
        self.assertEqual(self.run_guard()[0], 0)
        self.write(FILE, self.silent(3))
        self.assertEqual(self.run_guard()[0], 1)
        self.write(FILE, self.silent(1))
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("tighten the baseline", out)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text()), {FILE: 1})

    def test_baseline_may_not_gain_or_raise_entries_against_main(self):
        self.write(FILE, self.silent(2))
        self.baseline.write_text(json.dumps({FILE: 2}), encoding="utf-8")
        base = self.root / "base.json"
        base.write_text(json.dumps({FILE: 1}), encoding="utf-8")
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("raised from 1 to 2", out)
        base.write_text("{}", encoding="utf-8")
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("new entry", out)

    def test_repository_tree_passes(self):
        for area in ("library", "rules"):
            out = io.StringIO()
            with redirect_stdout(out):
                code = guard.main(["--area", area])
            self.assertEqual(code, 0, out.getvalue())

    def test_rules_area_catches_silent_try_and_empty_catch(self):
        self.write(RULES_FILE, self.silent())
        code, out = self.run_guard("--area", "rules")
        self.assertEqual(code, 1)
        self.assertIn(f"{RULES_FILE}:1", out)
        self.assertIn("area rule R1", out)
        self.assertIn("docs/architecture/rules/INDEX.md", out)

        self.write(RULES_FILE, wrap("  return false"))
        code, out = self.run_guard("--area", "rules")
        self.assertEqual(code, 1)
        self.assertIn("catch", out)

        self.write(RULES_FILE, wrap('  AppLogger.shared.error("read failed")'))
        self.assertEqual(self.run_guard("--area", "rules")[0], 0)

        # LibraryLogger is not a Rules logger and does not satisfy R1 on its own.
        self.write(RULES_FILE, wrap("  LibraryLogger.log(x)"))
        self.assertEqual(self.run_guard("--area", "rules")[0], 1)

    def test_rules_area_ignores_files_outside_rules(self):
        self.write(FILE, self.silent())
        self.write(OUTSIDE, self.silent())
        self.assertEqual(self.run_guard("--area", "rules")[0], 0)

    def test_rules_area_baseline_shrink_only(self):
        self.write(RULES_FILE, self.silent(2))
        self.baseline.write_text(json.dumps({RULES_FILE: 2}), encoding="utf-8")
        self.assertEqual(self.run_guard("--area", "rules")[0], 0)
        self.write(RULES_FILE, self.silent(1))
        code, out = self.run_guard("--area", "rules")
        self.assertEqual(code, 1)
        self.assertIn("--area rules --update-baseline", out)
        self.assertEqual(self.run_guard("--area", "rules", "--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text()), {RULES_FILE: 1})


if __name__ == "__main__":
    unittest.main()
