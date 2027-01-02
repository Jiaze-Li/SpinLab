import importlib.util
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("analysis", ROOT / "Analysis/analysis.py")
analysis = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(analysis)


class AnalysisShellTests(unittest.TestCase):
    """Each lock of Analysis/analysis.py with a deliberate violation. What the compiler refuses is shown by test_compiler."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = pathlib.Path(temporary.name, "Analysis")
        shutil.copytree(ROOT / "Analysis", self.root, ignore=shutil.ignore_patterns(".build"))
        self.folder = self.root / "Tools/Symmetry"

    def expect(self, *texts):
        problems = analysis.check_shells(self.root)
        for text in texts:
            self.assertTrue(any(text in problem for problem in problems), f"{text}: {problems}")
        return problems

    def test_the_analyses_of_the_repository_pass(self):
        self.assertEqual(analysis.check_shells(self.root), [])

    def test_a_new_shell_says_what_to_fill_in_and_nothing_else_is_wrong_with_it(self):
        done = subprocess.run(["python3", str(self.root / "analysis.py"), "new", "zzMadeUp"], capture_output=True, text=True)
        self.assertIn("Made Tools/ZzMadeUp", done.stdout)
        problems = self.expect("Tools/ZzMadeUp/Method.md: line 1 still says TODO", "Tools/ZzMadeUp/example.txt is missing", "needs at least one paper with its DOI")
        self.assertTrue(all("TODO" in problem or "example.txt" in problem or "DOI" in problem for problem in problems), problems)
        self.assertIn('"Symmetry", "ZzMadeUp"', (self.root / "Package.swift").read_text())
        self.assertIn('AnalysisZzMadeUp.analysis.named("zzmadeup")', (self.root / "List/List.swift").read_text())

    def test_a_calculation_reaches_nothing_past_its_table(self):
        for line, why in {
            "import Foundation": "imports AnalysisFramework and nothing else", "@testable import SpinLabApp": "nothing else", "internal import AnalysisHeating": "nothing else",
            "let a = 1; import Glibc": "nothing else", 'let a = "//"; import Darwin': "nothing else", "let a = CommandLine.arguments": "the command line", "print(1)": "past its report",
            "let a = Double.random(in: 0...1)": "chance", "let a = b.shuffled()": "chance", "Task { }": "threads", "nonisolated(unsafe) var a = 1": "round the compiler",
            '@_silgen_name("getenv") func get(_ a: Int) -> Int': "round the compiler", 'let a = "\\(readLine() ?? "")"': "past its report", "final class A: @unchecked Sendable { }": "round the compiler",
            "let a = 1.hashValue": "differ from run to run", "/*\n// */ import Foundation": "comments begin with //", 'let a = """\n// \\(Int.random(in: 0...1))\n"""': "chance",
            "let a = AsyncStream.makeStream(of: Int.self)": "next calculation", "@MainActor var a = 0": "next calculation", "func now<C: Clock>(_ c: C) -> C.Instant { c.now }": "the clock",
            "let a = Unmanaged.passRetained(b)": "next calculation", "final class Box: Error { var n = 0 }": "next calculation", "let a = (b as Any) as! any Sendable": "next calculation",
            'let a = "\u2028// "; import Foundation': "nothing else", "struct A: @`unchecked` Sendable { }": "round the compiler", "let a = #dsohandle": "round the compiler", "func a() -> String? { return`readLine`() }": "past its report", "let a = EncodingError.self": "next calculation",
            "@frozen public struct More { }": "exactly one thing is public", 'let a = fatalError("x")': "throw AnalysisRefusal",
            "public let more = 1": "exactly one thing is public",
        }.items():
            with self.subTest(line):
                (self.folder / "Sources/Bad.swift").write_text(line + "\n")
                self.expect(why)

    def test_method_page_known_answers_and_example_are_needed(self):
        shutil.rmtree(self.folder / "Tests")
        for name in ("Method.md", "example.csv", "example.txt"):
            (self.folder / name).unlink()
        self.expect("Tests is missing", "Method.md is missing", "example.csv is missing", "example.txt is missing", "write at least one @Test")

    def test_method_page_keeps_up_with_the_code(self):
        page = self.folder / "Method.md"
        page.write_text(page.read_text().replace("方法版本 4", "方法版本 3").replace("10.1198/016214507000001337", ""))
        page.write_text(page.read_text().split("## 前提")[0] + "## 前提\n")
        self.expect("the part `## 前提` is missing or empty", "the part `## 例子` is missing or empty", "has to say `方法版本 4`", "does not name doi:10.1198")
        source = self.folder / "Sources/Symmetry.swift"
        source.write_text(source.read_text().replace("version: 4", "version:4"))
        self.expect("says its version on a line of its own")

    def test_lists_are_made_from_the_folders(self):
        package = self.root / "Package.swift"
        package.write_text(package.read_text().replace('dependencies: ["AnalysisFramework"], path: "Tools', 'dependencies: ["AnalysisFramework", "Other"], path: "Tools'))
        self.expect("Package.swift is not what the folders in Tools give")

    def test_no_other_files_and_no_links(self):
        (self.folder / "Sources/data.json").write_text("{}")
        (self.folder / "notes.md").write_text("x")
        (self.folder / "Sources/Link.swift").symlink_to(self.folder / "Method.md")
        (self.root / "Tools/calibration.txt").write_text("1")
        self.expect("calibration.txt: in Tools are the folders", "data.json: an analysis has", "notes.md: an analysis has", "no links")

    def test_the_framework_does_not_change_beside_an_analysis(self):
        def git(*words):
            subprocess.run(["git", "-C", str(self.root.parent), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *words], check=True, capture_output=True)

        (self.root.parent / analysis.AROUND[0]).parent.mkdir(parents=True)
        (self.root.parent / analysis.AROUND[0]).write_text("x")
        git("init", "-q")
        git("add", ".")
        git("commit", "-qm", "base")
        git("tag", "base")
        (self.folder / "Method.md").write_text("more")
        (self.root / "Package.swift").write_text("more")
        git("commit", "-qam", "an analysis")
        self.assertEqual(analysis.protected(self.root, "base", ""), [])
        # Moving a file away is a change too, and so is one of what runs the check.
        (self.root / "Tests/FrameworkTests.swift").rename(self.folder / "Tests/FrameworkTests.swift")
        for path in (self.root / "Framework/Maths.swift", self.root / "analysis.py", self.root.parent / analysis.AROUND[0]):
            path.write_text("weaker")
        (self.root / "Tools/Other").mkdir()
        (self.root / "Tools/Other/Method.md").write_text("x")
        git("add", ".")
        git("commit", "-qam", "the framework")
        self.assertEqual(len(analysis.protected(self.root, "base", "other")), 5)
        self.assertEqual(analysis.protected(self.root, "base", "other,architecture-approved"), [])
        self.assertEqual(len(analysis.protected(self.root, "nothing", "")), 1)

    @unittest.skipUnless(shutil.which("swift"), "needs Swift")
    def test_compiler(self):
        """State that outlives a calculation, a file, and another module do not compile, even where the check by name did not look."""
        for line, why in {
            "var kept = 1": "not concurrency-safe", "enum Memory { static var kept = 1 }": "not concurrency-safe",
            "let text = FileManager.default": "cannot find 'FileManager'", "let now = Date()": "cannot find 'Date'", "let a = getenv(\"HOME\")": "cannot find 'getenv'",
            "let a = \"x\".trimmingCharacters(in: .whitespaces)": "trimmingCharacters", "let a = Outside()": "cannot find 'Outside'",
        }.items():
            with self.subTest(line):
                (self.folder / "Sources/Bad.swift").write_text(f"import AnalysisFramework\n{line}\n")
                done = subprocess.run(["swift", "build", "--package-path", str(self.root), "--target", "AnalysisSymmetry"], capture_output=True, text=True)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn(why, done.stdout + done.stderr)


if __name__ == "__main__":
    unittest.main()
