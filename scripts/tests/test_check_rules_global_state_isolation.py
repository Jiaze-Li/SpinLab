"""Unit tests for scripts/check_rules_global_state_isolation.py."""
import importlib.util
import io
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_rules_global_state_isolation.py"
_spec = importlib.util.spec_from_file_location("check_rules_global_state_isolation", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)


class RulesGlobalStateIsolationTests(unittest.TestCase):
    def test_untagged_suite_with_withTempRulesBook_fails(self):
        src = (
            '@Suite("Demo")\n'
            'struct DemoTests {\n'
            '    @Test func t() throws {\n'
            '        try withTempRulesBook { _, _ in }\n'
            '    }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/DemoTests.swift", src)
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].mutator, "withTempRulesBook")
        self.assertIn("DemoTests", findings[0].scope)

    def test_tagged_suite_passes(self):
        src = (
            '@Suite("Demo", .serialized, .rulesGlobalState)\n'
            'struct DemoTests {\n'
            '    @Test func t() throws {\n'
            '        try withTempRulesBook { _, _ in }\n'
            '        let _ = SpinLabAppState()\n'
            '        RuleLoader.configure(bookPaths: nil, internalPaths: AppInternalPaths())\n'
            '    }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/DemoTests.swift", src)
        self.assertEqual(findings, [])

    def test_multi_suite_file_catches_untagged_sibling(self):
        src = (
            '@Suite("Safe", .rulesGlobalState)\n'
            'struct SafeTests {\n'
            '    @Test func a() { _ = SpinLabAppState() }\n'
            '}\n'
            '@Suite("Unsafe")\n'
            'struct UnsafeTests {\n'
            '    @Test func b() { _ = SpinLabAppState() }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/MultiTests.swift", src)
        self.assertEqual(len(findings), 1)
        self.assertIn("UnsafeTests", findings[0].scope)

    def test_xctest_without_gate_fails(self):
        src = (
            'final class MyXCTests: XCTestCase {\n'
            '    func testAppState() {\n'
            '        let _ = SpinLabAppState()\n'
            '    }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/MyXCTests.swift", src)
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].mutator, "SpinLabAppState")

    def test_xctest_with_withRulesGlobalState_passes(self):
        src = (
            'final class MyXCTests: XCTestCase {\n'
            '    func testAppState() async {\n'
            '        await withRulesGlobalState {\n'
            '            let _ = SpinLabAppState()\n'
            '        }\n'
            '    }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/MyXCTests.swift", src)
        self.assertEqual(findings, [])

    def test_xctest_with_direct_acquire_passes(self):
        src = (
            'final class MyXCTests: XCTestCase {\n'
            '    func testAppState() async {\n'
            '        await RulesGlobalStateGate.shared.acquire()\n'
            '        let _ = SpinLabAppState()\n'
            '    }\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/MyXCTests.swift", src)
        self.assertEqual(findings, [])

    def test_comments_and_strings_are_ignored(self):
        src = (
            '@Suite("Docs")\n'
            'struct DocsTests {\n'
            '    // RuleLoader.configure(bookPaths: nil, internalPaths: x)\n'
            '    let s = "SpinLabAppState() withTempRulesBook { _, _ in }"\n'
            '}\n'
        )
        findings = guard.scan_file("Tests/SpinLabAppTests/DocsTests.swift", src)
        self.assertEqual(findings, [])

    def scan_body(self, body, suite='@Suite("Demo")'):
        src = f"{suite}\nstruct DemoTests {{\n    @Test func t() throws {{\n{body}\n    }}\n}}\n"
        return [f.mutator for f in guard.scan_file("Tests/SpinLabAppTests/DemoTests.swift", src)]

    def test_untagged_default_readers_fail(self):
        for body, name in (
            ("_ = NativeSampleCreationService()", "NativeSampleCreationService"),
            ("_ = LibraryDiffEngine.init( )", "LibraryDiffEngine"),
            ("_ = RegistrySampleCreator(libraryStore: s, settings: x)", "RegistrySampleCreator"),
            ("_ = NativeSampleSubstrateChoices.current()", "NativeSampleSubstrateChoices.current"),
            ("_ = SpinLabRuleProvider.shared.ruleSet()", "SpinLabRuleProvider.shared"),
            ("_ = RuleLoader.shared.loadCached()", "RuleLoader.shared"),
        ):
            with self.subTest(body=body):
                self.assertEqual(self.scan_body(body), [f"{name} reads global rules"])
                self.assertEqual(self.scan_body(body, '@Suite("Demo", .rulesGlobalState)'), [])

    def test_readers_with_fixed_rules_pass(self):
        self.assertEqual(self.scan_body(
            "_ = NativeSampleCreationService(ruleProvider: FixedRules.bundled)\n"
            "_ = LibraryDiffEngine(\n    ruleProvider: try provider(name: \"o\")\n)\n"
            "_ = RegistrySampleCreator(libraryStore: s, settings: x, service: service)\n"
            "_ = NativeSampleSubstrateChoices.current(provider: rules)"
        ), [])

    def test_fixed_rules_of_a_nested_call_do_not_count(self):
        self.assertEqual(
            self.scan_body("_ = ImportPipeline(workflowExtension: make(1, ruleProvider: rules))"),
            ["ImportPipeline reads global rules"],
        )

    def test_allowed_support_files_pass(self):
        src = 'func withTempRulesBook() { RuleLoader.configure(bookPaths: nil, internalPaths: x) }\n'
        self.assertEqual(guard.scan_file("Tests/SpinLabAppTests/Support/RulesTestHarness.swift", src), [])
        self.assertEqual(guard.scan_file("Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift", src), [])

    def test_cli_fails_on_violation_and_passes_when_clean(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            test_file = root / "Tests/SampleTests.swift"
            test_file.parent.mkdir(parents=True)
            test_file.write_text('@Suite("Bad")\nstruct Bad { @Test func x() { _ = SpinLabAppState() } }\n')
            buf = io.StringIO()
            with redirect_stdout(buf):
                self.assertEqual(guard.main(["--root", str(root)]), 1)
            self.assertIn("Bad", buf.getvalue())

            test_file.write_text('@Suite("Good", .rulesGlobalState)\nstruct Good { @Test func x() { _ = SpinLabAppState() } }\n')
            buf = io.StringIO()
            with redirect_stdout(buf):
                self.assertEqual(guard.main(["--root", str(root)]), 0)


if __name__ == "__main__":
    unittest.main()
