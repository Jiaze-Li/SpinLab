import contextlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import check_architecture as guard  # noqa: E402

APP = "Sources/SpinLabApp"
RULES = {
    "governance_deadline": "2026-12-31", "governance_complete": False, "source_root": "Sources",
    "layers": [
        {"name": "Core", "rank": 0, "roots": [f"{APP}/Core", "Sources/SpinLabCore"], "subdirs": [""]},
        {"name": "Library", "rank": 1, "roots": [f"{APP}/Library"], "subdirs": ["Logic"]},
        {"name": "Workbench", "rank": 2, "roots": [f"{APP}/Workbench"], "subdirs": ["Shell"],
         "workflow_subdirs": ["Logic"]},
    ],
    "workflows": ["AHE"], "workflow_named_layers": ["Workbench"], "workflow_name_exempt_dirs": [],
    "forbidden_dir_names": ["Utils"], "modules": ["SpinLabCore"], "required_check": "Architecture",
    "exceptions": [],
}
FILES = {
    f"{APP}/Core/Log.swift": "struct Log {}\n",
    f"{APP}/Library/Logic/Store.swift": "struct Store { let log: Log }\n",
    f"{APP}/Workbench/Shell/Board.swift": "struct Board { let store: Store }\n",
    f"{APP}/Workbench/Workflows/AHE/Logic/AHELoad.swift": "struct AHELoad {}\n",
}
UPWARD = {f"{APP}/Library/Logic/Peek.swift": "struct Peek { let board: Board }\n"}
ENTRY = {"from": "Library", "to": "Workbench", "type": "Board"}


class GuardTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.rules = json.loads(json.dumps(RULES))
        self.baseline = []
        for path, text in FILES.items():
            self.write(path, text)

    def tearDown(self):
        self.temp.cleanup()

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def run_guard(self, *args, today="2026-12-01"):
        self.write(guard.RULES, json.dumps(self.rules))
        self.write(guard.BASELINE, json.dumps({"reverse_dependencies": self.baseline}))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = guard.main(["--root", str(self.root), "--today", today, *args])
        return code, out.getvalue()

    def assert_fails(self, text, *args, **kwargs):
        code, out = self.run_guard(*args, **kwargs)
        self.assertEqual(code, 1, out)
        self.assertIn(text, out)

    def assert_passes(self, *args, **kwargs):
        code, out = self.run_guard(*args, **kwargs)
        self.assertEqual(code, 0, out)

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                        "-c", "commit.gpgsign=false", *args], check=True, capture_output=True)

    def commit_base(self):
        self.run_guard()
        self.git("init", "-q", "-b", "main")
        self.git("add", ".")
        self.git("commit", "-qm", "base")
        self.git("tag", "base")

    def test_clean_tree_passes(self):
        self.assert_passes()

    def test_misplaced_files(self):
        for path, text in [
            (f"{APP}/Stray.swift", "not inside any layer"),
            ("Sources/Other/Stray.swift", "not inside any layer"),
            (f"{APP}/Library/Utils/Stray.swift", "forbidden"),
            (f"{APP}/Library/New/Stray.swift", "is not allowed in Library"),
            (f"{APP}/Workbench/Workflows/Nope/Logic/Stray.swift", "is not allowed in Workbench"),
            (f"{APP}/Workbench/Shell/AHEPanel.swift", "belongs in Workflows/AHE/"),
            (f"{APP}/Library/Logic/Log.swift", "same file name"),
        ]:
            with self.subTest(path=path):
                self.write(path, "// empty\n")
                self.assert_fails(text)
                (self.root / path).unlink()

    def test_exception_must_be_used(self):
        self.rules["exceptions"] = [{"path": f"{APP}/Stray.swift", "reason": "r"}]
        self.assert_fails("no longer needed")
        self.write(f"{APP}/Stray.swift", "// empty\n")
        self.assert_passes()

    def test_new_reverse_dependency_and_stale_entry(self):
        for path, text in UPWARD.items():
            self.write(path, text)
        self.assert_fails("Library uses Board from Workbench")
        self.baseline = [ENTRY]
        self.assert_passes()
        (self.root / next(iter(UPWARD))).unlink()
        self.assert_fails("no longer exists")

    def test_comments_strings_and_members_are_not_uses_but_interpolation_is(self):
        path = f"{APP}/Library/Logic/Text.swift"
        self.write(path, '// Board\n/* Board /* Board */ */\nstruct Text1 { let a = "Board { \\" Board"\n'
                         '  let b = #"Board \\(Board)"#\n  let c = """\n  Board {\n  """\n  let d = x.Board }\n')
        self.assert_passes()
        for text in ('struct Text1 { let a = "v \\(Board.id(1))" }\n', "struct Text1 { let a: SpinLabApp.Board }\n"):
            self.write(path, text)
            self.assert_fails("uses Board")

    def test_top_level_names_are_unique_and_nested_or_private_ones_are_free(self):
        path = f"{APP}/Library/Logic/Other.swift"
        self.write(path, "struct Other { struct Board {} }\nprivate struct Log {}\n")
        self.assert_fails("uses Board")  # nesting a namesake does not hide the name
        self.write(path, "struct Other { struct Log {} }\nprivate struct Board {}\nlet b: Board? = nil\n")
        self.assert_passes()
        self.write(path, "public final class Board {}\n")
        self.assert_fails("already declared")

    def test_self_checks(self):
        self.rules["layers"][1]["subdirs"].append("Gone")
        self.assert_fails("'Gone' is allowed but empty")
        self.rules["layers"][1]["subdirs"].remove("Gone")
        self.rules["workflows"].append("RT")
        self.assert_fails("workflow RT has no files")
        self.rules["workflows"].remove("RT")
        self.rules["source_root"] = "Nowhere"
        self.assert_fails("no Swift file")
        self.rules["source_root"] = "Sources"
        self.write(f"{APP}/Core/Log.swift", "struct Log {\n")
        self.assert_fails("braces do not balance")
        (self.root / f"{APP}/Core/Log.swift").unlink()
        self.assert_fails("layer Core matched no Swift file")

    def test_deadline_and_completion(self):
        self.assert_passes(today="2026-12-31")
        self.assert_fails("deadline", today="2027-01-01")
        self.rules["governance_complete"] = True
        self.assert_fails("Package.swift has no target SpinLabCore", today="2027-01-01")
        self.write("Package.swift", '.target( name: "SpinLabCore")\n')
        (self.root / f"{APP}/Core/Log.swift").rename(self.root / "moved")
        self.write("Sources/SpinLabCore/Log.swift", "struct Log {}\n")
        code, out = self.run_guard(today="2027-01-01")
        self.assertEqual(code, 0, out)
        self.assertIn("治理完成", out)
        for path, text in UPWARD.items():
            self.write(path, text)
        self.baseline = [ENTRY]
        self.assert_fails("baseline is not empty")
        self.baseline = []
        for path in UPWARD:
            (self.root / path).unlink()
        self.write(f"{APP}/Stray.swift", "// empty\n")
        self.rules["exceptions"] = [{"path": f"{APP}/Stray.swift", "reason": "r"}]
        self.assert_fails("still list exceptions", today="2027-01-01")

    def test_ratchet_against_base(self):
        self.commit_base()
        self.assert_passes("--base-ref", "base")
        for path, text in UPWARD.items():
            self.write(path, text)
        self.baseline = [ENTRY]
        self.assert_fails("the baseline only shrinks", "--base-ref", "base")

    def test_loosening_against_base(self):
        self.commit_base()
        self.write(f"{APP}/Stray.swift", "// empty\n")
        self.rules["exceptions"] = [{"path": f"{APP}/Stray.swift", "reason": "r"}]
        self.assert_fails("exceptions only shrink", "--base-ref", "base")
        self.rules["exceptions"] = []
        (self.root / f"{APP}/Stray.swift").unlink()
        self.rules["governance_deadline"] = "2027-06-30"
        self.assert_fails("cannot be postponed", "--base-ref", "base")
        self.rules["governance_deadline"] = "2026-12-31"
        self.rules["layers"][1]["rank"] = 3
        self.baseline = []
        code, out = self.run_guard("--base-ref", "base")
        self.assertIn("needs the 'architecture-approved'", out)
        code, out = self.run_guard("--base-ref", "base", "--labels", "x,architecture-approved")
        self.assertNotIn("needs the", out)
        self.rules["layers"][1]["rank"] = 1
        self.rules["forbidden_dir_names"] = []
        self.assert_fails("forbidden_dir_names", "--base-ref", "base")

    def test_adding_a_workflow_needs_no_label(self):
        self.commit_base()
        self.rules["workflows"].append("RT")
        self.write(f"{APP}/Workbench/Workflows/RT/Logic/RTLoad.swift", "struct RTLoad {}\n")
        self.assert_passes("--base-ref", "base")

    def test_unreadable_base_fails(self):
        self.commit_base()
        self.assert_fails("cannot read base ref", "--base-ref", "origin/missing")
        (self.root / guard.BASELINE).unlink()
        self.git("commit", "-qam", "no baseline")
        self.assert_fails("cannot read the rules or baseline", "--base-ref", "HEAD")

    def test_write_baseline_only_removes(self):
        for path, text in UPWARD.items():
            self.write(path, text)
        self.assert_fails("uses Board", "--write-baseline")
        saved = json.loads((self.root / guard.BASELINE).read_text())
        self.assertEqual(saved["reverse_dependencies"], [])


if __name__ == "__main__":
    unittest.main()
