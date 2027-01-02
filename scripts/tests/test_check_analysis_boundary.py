"""Tests for scripts/check_analysis_boundary.py: every way out of an analysis that it promises to close is tried here and must fail."""
import importlib.util
import io
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "check_analysis_boundary.py"
_spec = importlib.util.spec_from_file_location("check_analysis_boundary", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)

CLEAN = """import AnalysisCommon
import Foundation

/// Not a file, whatever this says: FileManager.default, import AppKit.
package struct Fold {
    static let limit = 3
    static var twice: Int { 2 * limit }
    var open: [Double] = []
    enum Process2 { case date }
    mutating func add(_ more: [Double], time: Double) { open.append(contentsOf: more); _ = "print(1) \\(time)" }
}
"""


class BoundaryTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.manifest = (ROOT / "Package.swift").read_text(encoding="utf-8")
        for folder in (ROOT / "Sources/Analysis").iterdir():
            self.write(f"{folder.name}/{folder.name}Start.swift", CLEAN if folder.name != "Common" else "import Foundation\n")
        (self.root / "Package.swift").write_text(self.manifest, encoding="utf-8")

    def write(self, name, text):
        path = self.root / "Sources/Analysis" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def errors(self):
        return guard.check(str(self.root))[0]

    def assert_refused(self, code, saying, folder="Symmetry"):
        self.write(f"{folder}/Trial.swift", code)
        errors = self.errors()
        self.assertTrue(any("Trial.swift" in e and saying in e for e in errors), f"{code!r} was let through: {errors}")

    def assert_manifest_refused(self, old, new):
        self.assertIn(old, self.manifest)
        (self.root / "Package.swift").write_text(self.manifest.replace(old, new, 1), encoding="utf-8")
        self.assertTrue(any(e.startswith("Package.swift") for e in self.errors()), f"{new!r} was let through")

    def test_the_repository_and_a_clean_analysis_pass(self):
        self.assertEqual(self.errors(), [])
        self.assertEqual(guard.check(str(ROOT))[0], [])

    def test_other_modules_are_refused_however_they_are_imported(self):
        for line in ("import SpinLabCore", "@testable import SpinLabApp", "import struct SpinLabDomain.WorkflowKey", "import AnalysisHeating",
                     "import Foundation; import AppKit", "@_implementationOnly import SwiftUI", "package import Darwin",
                     "#if canImport(Network)\nimport Network\n#endif", "@preconcurrency import Combine", "@_exported import Dispatch"):
            self.assert_refused(line + "\n", "imports")
        self.assert_refused("import AnalysisSymmetry\n", "imports AnalysisSymmetry", folder="Common")
        self.assert_refused("import AnalysisCommon\n", "imports AnalysisCommon", folder="Common")

    def test_files_network_processes_settings_clock_threads_and_screens_are_refused(self):
        for code, why in (
            ("let d = FileManager.default.contents(atPath: p)", "a file"), ("let d = try Data(contentsOf: where)", "a file"),
            ("let d = try String(contentsOfFile: p)", "a file"), ("try data.write(to: place)", "a file"), ("let f = fopen(p, m)", "a file"),
            ("let u: Foundation.URL? = nil", "a file"), ("let s = URLSession.shared", "the network"), ("let p = Foundation.Process()", "a process"),
            ("let e = ProcessInfo.processInfo.environment", "a process"), ("let e = getenv(n)", "a process"),
            ("let v = UserDefaults.standard.bool(forKey: k)", "settings"), ("let now = Date()", "the clock"), ("let x = Double.random(in: 0...1)", "the clock"),
            ("let order = points.shuffled()", "the clock"), ("let i = UUID()", "the clock"), ("Task { await f() }", "a thread"),
            ("DispatchQueue.main.async { }", "a thread"), ("print(1)", "somebody else"), ("NotificationCenter.default.post(n)", "somebody else"),
        ):
            self.assert_refused(f"import Foundation\nfunc f() throws {{\n    {code}\n}}\n", why)

    def test_state_that_outlives_a_calculation_is_refused(self):
        for code in ("enum A { static var count = 0 }", "enum A { static var count: Int\n}", "struct A { private static var seen: [String: Int] = [:] }",
                     "enum A { nonisolated(unsafe) static var x = 1 }", "var total = 0", "private var cache: [Int: Double] = [:]",
                     "final class Store { var x = 1 }", "actor Counter { }", "enum A { static let cache = NSCache<NSString, NSNumber>() }",
                     "enum A { static let all = NSMutableArray() }"):
            self.assert_refused("import Foundation\n" + code + "\n", "stat")

    def test_a_dependency_cannot_be_given_in_the_manifest(self):
        for old, new in (
            ('dependencies: ["AnalysisCommon"], path', 'dependencies: ["AnalysisCommon", "SpinLabCore"], path'),
            ('.target(name: "AnalysisCommon", path: "Sources/Analysis/Common")', '.target(name: "AnalysisCommon", dependencies: ["SpinLabCore"], path: "Sources/Analysis/Common")'),
            ('let analyses = ["Symmetry"', 'let analyses = ["Else", "Symmetry"'),
            ("targets: analysisTargets + [", 'targets: analysisTargets + [.target(name: "AnalysisMore", dependencies: ["SpinLabApp"], path: "Sources/Analysis/Common"),'),
            ("targets: analysisTargets + [", "targets: analysisTargets.map(widened) + ["),
        ):
            self.assert_manifest_refused(old, new)
        for more in ('package.targets[1].dependencies.append("SpinLabCore")\n', "for target in package.targets { target.dependencies += [] }\n"):
            (self.root / "Package.swift").write_text(self.manifest + more, encoding="utf-8")
            self.assertTrue(self.errors(), f"{more!r} was let through")

    def test_a_new_folder_is_covered_without_registering_it_and_needs_its_target(self):
        self.write("Contacts/Contacts.swift", "import SpinLabCore\n")
        errors = self.errors()
        self.assertTrue(any("Contacts.swift: imports SpinLabCore" in e for e in errors), errors)
        self.assertTrue(any("must name each folder" in e and "Contacts" in e for e in errors), errors)

    def test_other_files_links_and_an_empty_tree_are_refused(self):
        self.write("Symmetry/table.json", "{}")
        self.write("Loose.swift", "import Foundation\n")
        (self.root / "Sources/Analysis/Symmetry/Link.swift").symlink_to(SCRIPT)
        errors = self.errors()
        for name in ("table.json", "Loose.swift", "Link.swift"):
            self.assertTrue(any(name in e for e in errors), (name, errors))
        shutil.rmtree(self.root / "Sources/Analysis")
        self.assertTrue(self.errors())

    def test_the_command_fails_when_something_is_wrong(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(guard.main(["--root", str(self.root)]), 0)
            self.write("Symmetry/Trial.swift", "import AppKit\n")
            self.assertEqual(guard.main(["--root", str(self.root)]), 1)


if __name__ == "__main__":
    unittest.main()
