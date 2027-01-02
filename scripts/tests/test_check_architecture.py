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

    def test_a_closed_folder_takes_no_new_file_and_what_it_holds_only_shrinks(self):
        folder = f"{APP}/Core/"
        self.rules["closed_folders"] = [{"folder": folder, "instead": "Make it in Analysis/.", "files": {"Log.swift": 1}}]
        self.assert_passes()
        self.rules["closed_folders"] *= 2
        self.assert_fails("names " + folder + " twice")
        self.rules["closed_folders"].pop()
        self.write(folder + "Seebeck.swift", "struct Seebeck {}\n")
        self.assert_fails("takes no new file. Make it in Analysis/.")
        (self.root / folder / "Seebeck.swift").unlink()
        self.write(folder + "Log.swift", "struct Log {}\n\n")
        self.assert_fails("2 lines, and it may only shrink from 1")
        self.write(folder + "Log.swift", "struct Log {}\n")
        # Beside it in the same area the refusal says the same.
        self.write(f"{APP}/Core/Seebeck/Seebeck.swift", "struct Seebeck {}\n")
        self.assert_fails("Make it in Analysis/.")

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


LAYERED = {
    "governance_deadline": "2026-12-31", "governance_complete": False, "source_root": "Sources",
    "in_area_layers": ["UI", "State", "Logic", "Storage"],
    "layers": [
        {"name": "Core", "rank": 0, "roots": [f"{APP}/Core"], "subdirs": [""], "unlayered_reason": "base"},
        {"name": "Library", "rank": 1, "roots": [f"{APP}/Library"],
         "subdirs": ["UI", "State", "Logic", "Storage", "Domain"],
         "sublayers": {"UI": "UI", "State": "State", "Logic": "Logic", "Storage": "Storage"},
         "shared_dirs": {"Domain": "value types"}},
        {"name": "Workbench", "rank": 2, "roots": [f"{APP}/Workbench"], "subdirs": ["Shell/UI"],
         "workflow_subdirs": ["Logic"], "sublayers": {"Shell/UI": "UI"}, "workflow_sublayers": {"Logic": "Logic"}},
    ],
    "workflows": ["AHE"], "workflow_named_layers": ["Workbench"], "workflow_name_exempt_dirs": [],
    "forbidden_dir_names": [], "modules": [], "required_check": "Architecture", "exceptions": [],
}
LAYERED_FILES = {
    f"{APP}/Core/Log.swift": "struct Log {}\n",
    f"{APP}/Library/Domain/Sample.swift": "struct Sample {}\n",
    f"{APP}/Library/Storage/Disk.swift": "final class Disk { let s: Sample }\nstruct Record {}\nenum Format {}\n",
    f"{APP}/Library/Logic/Service.swift": "struct Service { let d: Disk; let s: Sample }\n",
    f"{APP}/Library/State/Store.swift": "final class Store { let s: Service }\n",
    f"{APP}/Library/UI/Screen.swift": "struct Screen { let s: Store; let m: Sample }\n",
    f"{APP}/Workbench/Shell/UI/Board.swift": "struct Board { let s: Service; let l: AHELoad }\n",
    f"{APP}/Workbench/Workflows/AHE/Logic/AHELoad.swift": "struct AHELoad {}\n",
}
SKIP = {"area": "Library", "from": "UI", "to": "Storage", "type": "Disk"}


class InAreaLayerTests(GuardTests):
    """Rule 3b: inside an area, dependencies go UI -> State -> Logic -> Storage without skipping or reversing."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.rules = json.loads(json.dumps(LAYERED))
        self.baseline = []
        self.layer_baseline = []
        for path, text in LAYERED_FILES.items():
            self.write(path, text)

    def run_guard(self, *args, today="2026-12-01"):
        self.write(guard.LAYER_BASELINE, json.dumps({"in_area_dependencies": self.layer_baseline}))
        return super().run_guard(*args, today=today)

    def screen(self, text):
        self.write(f"{APP}/Library/UI/Screen.swift", text)

    def test_clean_tree_passes(self):
        # Adjacent layers, shared value types used from every layer, and a downward use between areas.
        self.assert_passes()

    def test_workflow_logic_accepts_values_but_not_page_or_global_stores(self):
        path = f"{APP}/Workbench/Workflows/AHE/Logic/AHELoad.swift"
        for state in ("AHEWorkspaceStore", "SpinLabApp.WorkbenchFeatureStore", "SpinLabAppState"):
            with self.subTest(state=state):
                self.write(path, f"struct AHELoad {{ let state: {state} }}")
                self.assert_fails("workflow Logic references " + state.split(".")[-1])
        self.write(path, 'struct AHELoad { let sample: Sample; let name = "SpinLabAppState" } // AHEWorkspaceStore')
        self.assert_passes()

    def test_skipped_layer_fails_and_names_the_entry_point(self):
        self.screen("struct Screen { let d: Disk }\n")
        self.assert_fails("in Library, UI uses Disk from Storage, skipping State / Logic. Disk does work (a "
                          "class, actor or protocol, or a struct or enum named like a service), so it is not passed up "
                          "as data: call it through a State / Logic entry point")

    def test_lower_structs_and_enums_may_be_passed_up_but_behaviour_may_not(self):
        self.screen("struct Screen { let r: Record; let f: Format }\n")
        self.assert_passes()
        for decl in ("actor Disk {}\n", "protocol Disk {}\n", "final class Engine {}\ntypealias Disk = Engine\n"):
            with self.subTest(decl=decl):
                self.write(f"{APP}/Library/Storage/Disk.swift", decl + "struct Record {}\nenum Format {}\n")
                self.screen("struct Screen { let d: Disk }\n")
                self.assert_fails("in Library, UI uses Disk from Storage, skipping State / Logic")
        self.write(f"{APP}/Library/Storage/Disk.swift", "typealias Disk = Record\nstruct Record {}\nenum Format {}\n")
        self.assert_passes()

    def test_structs_and_enums_named_like_a_service_do_work(self):
        for decl, name in (("struct DiskStore {}\n", "DiskStore"), ("enum VaultParser {}\n", "VaultParser"),
                           ("struct PathResolver {}\n", "PathResolver"), ("enum CSVExporter {}\n", "CSVExporter"),
                           ("struct FileStore {}\ntypealias Files = FileStore\n", "Files"),
                           ("struct Blob {}\ntypealias BlobReader = Blob\n", "BlobReader")):
            with self.subTest(name=name):
                self.write(f"{APP}/Library/Storage/Extra.swift", decl)
                self.screen(f"struct Screen {{ let x: {name} }}\n")
                self.assert_fails(f"in Library, UI uses {name} from Storage, skipping State / Logic. {name} does work")
        # The suffix must end the name: a value type that only contains the word is still data.
        self.write(f"{APP}/Library/Storage/Extra.swift", "struct StoreRecord {}\nenum ServiceKind {}\n")
        self.screen("struct Screen { let a: StoreRecord; let b: ServiceKind }\n")
        self.assert_passes()

    def test_a_higher_struct_or_enum_is_still_a_reverse_use(self):
        self.write(f"{APP}/Library/UI/Mode.swift", "enum Mode {}\n")
        self.write(f"{APP}/Library/Logic/Service.swift", "struct Service { let d: Disk; let m: Mode }\n")
        self.assert_fails("in Library, Logic uses Mode from UI, a higher layer")

    def test_reversed_layer_fails(self):
        self.write(f"{APP}/Library/Storage/Disk.swift", "struct Disk { let s: Service }\n")
        self.assert_fails("in Library, Storage uses Service from Logic, a higher layer")

    def test_workflow_folder_is_layered_too(self):
        self.write(f"{APP}/Workbench/Workflows/AHE/Logic/AHELoad.swift", "struct AHELoad { let b: Board }\n")
        self.write(f"{APP}/Workbench/Shell/UI/Board.swift", "struct Board {}\n")
        self.assert_fails("in Workbench, Logic uses Board from UI, a higher layer")

    def test_shared_folder_may_not_use_a_layer(self):
        self.write(f"{APP}/Library/Domain/Sample.swift", "struct Sample { let s: Service }\n")
        self.assert_fails("in Library, shared uses Service from Logic; a shared folder sits below every layer")

    def test_skip_is_measured_over_the_layers_an_area_has(self):
        library = self.rules["layers"][1]
        library["subdirs"].remove("State")
        del library["sublayers"]["State"]
        (self.root / f"{APP}/Library/State/Store.swift").unlink()
        self.screen("struct Screen { let s: Service }\n")
        self.assert_passes()

    def test_new_folder_must_declare_its_layer(self):
        self.rules["layers"][1]["subdirs"].append("Cache")
        self.write(f"{APP}/Library/Cache/Memo.swift", "struct Memo {}\n")
        self.assert_fails("Library folder 'Cache' needs exactly one in-area layer")
        self.rules["layers"][1]["sublayers"]["Cache"] = "Somewhere"
        self.assert_fails("unknown layer 'Somewhere'")
        self.rules["layers"][1]["sublayers"]["Cache"] = "Storage"
        self.assert_passes()
        self.rules["layers"][1]["shared_dirs"]["Cache"] = "both"
        self.assert_fails("needs exactly one in-area layer")
        del self.rules["layers"][1]["sublayers"]["Cache"]
        self.rules["layers"][1]["shared_dirs"]["Cache"] = " "
        self.assert_fails("shared folder 'Cache' needs a reason")
        self.rules["layers"][1]["shared_dirs"]["Ghost"] = "r"
        self.assert_fails("'shared_dirs' names 'Ghost'")

    def test_every_area_declares_layers_or_a_reason(self):
        del self.rules["layers"][0]["unlayered_reason"]
        self.assert_fails("Core needs either 'sublayers'")
        self.rules["layers"][2]["workflow_subdirs"].append("State")
        self.write(f"{APP}/Workbench/Workflows/AHE/State/AHEStore.swift", "struct AHEStore {}\n")
        self.assert_fails("Workbench folder 'State' needs exactly one in-area layer: add it to 'workflow_sublayers'")

    def test_baseline_records_and_only_shrinks(self):
        self.screen("struct Screen { let d: Disk }\n")
        self.assert_fails("skipping State / Logic")
        self.layer_baseline = [SKIP]
        self.assert_passes()
        self.commit_base()
        self.assert_passes("--base-ref", "base")
        self.layer_baseline = [SKIP, {"area": "Library", "from": "Storage", "to": "Logic", "type": "Service"}]
        self.write(f"{APP}/Library/Storage/Disk.swift", "struct Disk { let s: Service }\n")
        self.assert_fails("architecture_layer_baseline.json: new entry Library Storage -> Logic: Service; "
                          "the baseline only shrinks", "--base-ref", "base")

    def test_fixed_violation_must_leave_the_baseline(self):
        self.layer_baseline = [SKIP]
        self.assert_fails("Library UI -> Storage: Disk no longer occurs; remove it")

    def test_write_baseline_tightens_but_never_adds(self):
        self.write(guard.LAYER_BASELINE, json.dumps({"in_area_dependencies": [SKIP]}))
        self.write(f"{APP}/Library/Storage/Disk.swift", "struct Disk { let s: Service }\n")
        code, out = super().run_guard("--write-baseline")
        self.assertEqual(code, 1, out)
        self.assertIn("Storage uses Service from Logic", out)
        saved = json.loads((self.root / guard.LAYER_BASELINE).read_text())
        self.assertEqual(saved["in_area_dependencies"], [])

    def test_missing_baseline_file_is_created_from_the_tree(self):
        self.screen("struct Screen { let d: Disk }\n")
        self.write(guard.RULES, json.dumps(self.rules))
        self.write(guard.BASELINE, json.dumps({"reverse_dependencies": []}))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = guard.main(["--root", str(self.root), "--today", "2026-12-01", "--write-baseline"])
        self.assertEqual(code, 0, out.getvalue())
        saved = json.loads((self.root / guard.LAYER_BASELINE).read_text())
        self.assertEqual(saved["in_area_dependencies"], [SKIP])

    def test_moving_a_folder_to_another_layer_needs_the_label(self):
        self.commit_base()
        self.rules["layers"][1]["sublayers"]["Storage"] = "Logic"
        code, out = self.run_guard("--base-ref", "base")
        self.assertIn("changing the in-area layer of Library 'Storage' needs the 'architecture-approved'", out)
        code, out = self.run_guard("--base-ref", "base", "--labels", "architecture-approved")
        self.assertNotIn("needs the", out)
        self.rules["layers"][1]["sublayers"]["Storage"] = "Storage"
        self.rules["in_area_layers"] = ["UI", "Logic", "State", "Storage"]
        self.assert_fails("changing in-area layer order", "--base-ref", "base")
        self.rules["in_area_layers"] = ["UI", "State", "Logic", "Storage"]
        library = self.rules["layers"][1]
        del library["sublayers"], library["shared_dirs"]
        library["unlayered_reason"] = "escape"
        self.assert_fails("Library (whole area)", "--base-ref", "base")

    def test_letting_more_into_a_closed_folder_needs_the_label(self):
        closed = [{"folder": "a/", "instead": "", "files": {"Old.swift": 5, "Side.swift": None}}]
        old = {"closed_folders": closed}
        for files, loosened in (({"Old.swift": 4, "Side.swift": None}, False), ({"Side.swift": None}, False), ({"Old.swift": 6}, True), ({"Old.swift": None}, True), ({"Old.swift": 5, "New.swift": 3}, True)):
            self.assertEqual(bool(guard.loosened_folders(old, {"closed_folders": [{"folder": "a/", "instead": "", "files": files}]})), loosened, files)
        self.assertTrue(guard.loosened_folders(old, {}))
        self.assertFalse(guard.loosened_folders({}, old))

    def test_a_new_folder_needs_no_label(self):
        self.commit_base()
        self.rules["layers"][1]["subdirs"].append("Cache")
        self.rules["layers"][1]["sublayers"]["Cache"] = "Storage"
        self.write(f"{APP}/Library/Cache/Memo.swift", "struct Memo {}\n")
        self.assert_passes("--base-ref", "base")

    # GuardTests cases written for the unlayered fixture do not apply here.
    test_misplaced_files = test_exception_must_be_used = test_new_reverse_dependency_and_stale_entry = None
    test_comments_strings_and_members_are_not_uses_but_interpolation_is = None
    test_top_level_names_are_unique_and_nested_or_private_ones_are_free = test_self_checks = None
    test_deadline_and_completion = test_ratchet_against_base = test_loosening_against_base = None
    test_adding_a_workflow_needs_no_label = test_unreadable_base_fails = test_write_baseline_only_removes = None


if __name__ == "__main__":
    unittest.main()
