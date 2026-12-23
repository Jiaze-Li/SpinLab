"""Tests for scripts/check_sample_edit_entry.py: sample metadata is written only through its entry."""
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_sample_edit_entry.py"
_spec = importlib.util.spec_from_file_location("check_sample_edit_entry", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = guard
_spec.loader.exec_module(guard)

ENTRY = "Sources/SpinLabApp/Library/Logic/LibrarySampleEditService.swift"
REGISTRY_PATH = "Sources/SpinLabApp/Library/Logic/LibraryRegistrySyncService.swift"
OTHER = "Sources/SpinLabApp/Library/State/SomeStore.swift"


def kinds(source, path=OTHER):
    return [f.kind for f in guard.scan_file(path, source)]


class ScanTests(unittest.TestCase):
    def test_typed_parameter_write_is_found(self):
        src = "func f(sample: LibrarySample) {\n var s: LibrarySample = sample\n s.metadata[\"k\"] = \"v\"\n}\n"
        self.assertEqual(kinds(src), ["field"])

    def test_alias_and_mutating_call_and_inout_are_found(self):
        src = ("func f(_ base: LibrarySample) {\n var copy = base\n copy.numericTags.removeValue(forKey: \"x\")\n"
               " copy.substrateTags.append(\"a\")\n g(&copy.orderedMetadata)\n copy.numericDisplay += [:]\n}\n")
        self.assertEqual(kinds(src), ["field", "field", "field", "field"])

    def test_writes_on_other_types_with_the_same_field_names_pass(self):
        src = ("func f(batch: LibraryBatch) {\n var b = batch\n b.metadata = [:]\n"
               " var d = CreateNativeSampleDraft(batchId: \"x\")\n d.numericTags = [:]\n}\n"
               "struct Other { var metadata: [String: String]\n init(m: [String: String]) { self.metadata = m } }\n")
        self.assertEqual(kinds(src), [])

    def test_reads_comments_and_strings_are_not_writes(self):
        src = ("func f(s: LibrarySample) -> Bool {\n // s.metadata = [:]\n let t = \"s.metadata = x\"\n"
               " return s.metadata == [:] && s.metadata[\"a\"] == nil\n}\n")
        self.assertEqual(kinds(src), [])

    def test_record_located_or_decoded_outside_its_owner_is_found(self):
        self.assertEqual(kinds('let u = dir.appending(path: "sample.json")\n'), ["record"])
        self.assertEqual(kinds('let u = root.appending(path: "records/samples/x/sample.json")\n'), ["record"])
        self.assertEqual(kinds("let s = try d.decode(LibrarySample.self, from: data)\n"), ["record"])
        self.assertEqual(kinds("let s = try d.decode(\n  LibrarySample.self, from: data)\n"), ["record"])
        self.assertEqual(kinds('let u = dir.appending(path: "batch.json")\n'), ["record"])
        self.assertEqual(kinds("let b = try d.decode(LibraryBatch.self, from: data)\n"), ["record"])
        self.assertEqual(kinds("try batchRecords.change(in: u) { $0 = old }\n"), ["record"])

    def test_whole_record_replacement_is_found(self):
        self.assertEqual(kinds("try sampleRecords.change(in: u) { $0 = old }\n"), ["record"])
        self.assertEqual(kinds("try store.sampleRecords.change(in: u) { disk in\n  disk = old\n}\n"), ["record"])
        self.assertEqual(kinds("try sampleRecords.change(in: u) { disk in\n  before = disk\n  disk = old\n}\n"), ["record"])

    def test_record_used_through_its_owner_passes(self):
        src = ("// sample.json is described here\nlet t = \"sample.json is missing\"\n"
               "try sampleRecords.change(in: u) { disk in\n  previous = disk\n  disk.notes = \"x\"\n}\n"
               "try sampleRecords.change(in: u) { $0.notes = nil }\nlet n = try d.decode(LibrarySampleNote.self, from: x)\n")
        self.assertEqual(kinds(src), [])
        owner = guard.RECORDS["LibrarySample"][1]
        self.assertEqual(kinds('let u = dir.appending(path: "sample.json")\n', owner), [])
        self.assertEqual(kinds('let u = dir.appending(path: "sample.json")\n', guard.RECORDS_NOT_CHECKED_IN + "A.swift"), [])

    def test_unknown_receiver_fails_closed(self):
        src = "func f(index: LibraryIndex) {\n var s = index.samples[0]\n s.metadata = [:]\n}\n"
        self.assertEqual(kinds(src), ["unknown"])

    def test_call_label_is_not_taken_for_a_declaration(self):
        src = ("func f(s: LibrarySample, other: LibraryBatch) {\n var x: LibrarySample = s\n"
               " use(x: other)\n x.metadata = [:]\n}\n")
        self.assertEqual(kinds(src), ["field"])

    def test_extension_body_and_construction_and_keypath_are_found(self):
        src = ("extension LibrarySample {\n mutating func wipe() { metadata = [:] }\n}\n"
               "let s = LibrarySample(id: \"a\")\nlet k = \\LibrarySample.metadata\n")
        self.assertEqual(sorted(kinds(src)), ["construct", "field", "keypath"])

    def test_registry_cell_write_outside_the_registry_path_is_found(self):
        src = "let w = LibraryXLSXSyncService.MetadataWrite(key: \"k\", oldValue: nil, newValue: \"v\")\n"
        self.assertEqual(kinds(src), ["registry"])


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

    def detour(self, n=1):
        body = "".join(f" s.metadata[\"k{i}\"] = \"v\"\n" for i in range(n))
        return f"func f(sample: LibrarySample) {{\n var s: LibrarySample = sample\n{body}}}\n"

    def test_write_through_the_entry_passes(self):
        self.write(ENTRY, "func apply(to base: LibrarySample) {\n var updated = base\n updated.metadata = [:]\n}\n")
        self.write(REGISTRY_PATH, "let w = MetadataWrite(key: \"k\", oldValue: nil, newValue: nil)\n")
        self.assertEqual(self.run_guard()[0], 0)

    def test_new_detour_fails_with_location_and_how_to_fix(self):
        self.write(OTHER, self.detour())
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn(f"{OTHER}:3", out)
        self.assertIn("LibrarySampleEditService", out)

    def test_update_baseline_refuses_to_record_a_new_detour(self):
        self.write(OTHER, self.detour())
        self.assertEqual(self.run_guard("--update-baseline")[0], 1)
        self.assertEqual(json.loads(self.baseline.read_text()), {})

    def test_recorded_detour_may_not_grow(self):
        self.write(OTHER, self.detour(2))
        self.baseline.write_text(json.dumps({OTHER: 2}), encoding="utf-8")
        self.assertEqual(self.run_guard()[0], 0)
        self.write(OTHER, self.detour(3))
        self.assertEqual(self.run_guard()[0], 1)

    def test_converged_detour_requires_tightening_and_update_lowers_it(self):
        self.write(OTHER, self.detour(1))
        self.baseline.write_text(json.dumps({OTHER: 2}), encoding="utf-8")
        code, out = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn("tighten the baseline", out)
        self.assertEqual(self.run_guard("--update-baseline")[0], 0)
        self.assertEqual(json.loads(self.baseline.read_text()), {OTHER: 1})

    def test_baseline_may_not_gain_or_raise_entries_against_main(self):
        self.write(OTHER, self.detour(2))
        self.baseline.write_text(json.dumps({OTHER: 2}), encoding="utf-8")
        base = self.root / "base.json"
        base.write_text(json.dumps({OTHER: 1}), encoding="utf-8")
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("raised from 1 to 2", out)
        base.write_text("{}", encoding="utf-8")
        code, out = self.run_guard("--base-baseline", str(base))
        self.assertEqual(code, 1)
        self.assertIn("new entry", out)

    def test_repository_tree_passes(self):
        out = io.StringIO()
        with redirect_stdout(out):
            code = guard.main([])
        self.assertEqual(code, 0, out.getvalue())


if __name__ == "__main__":
    unittest.main()
