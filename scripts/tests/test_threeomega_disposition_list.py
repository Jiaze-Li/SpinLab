"""Synthetic checks for scripts/threeomega_disposition_list.py (never a real Library)."""
from __future__ import annotations

import hashlib
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "threeomega_disposition_list.py"
spec = importlib.util.spec_from_file_location("threeomega_disposition_list", SCRIPT)
tool = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = tool
spec.loader.exec_module(tool)

HEADER = "Field 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after"


def lvm(r1: float, r2: float, rows: int = 5, first: str = "Field", seed: int = 0) -> str:
    header = HEADER.replace("Field", first, 1)
    lines = [header, "", "Tableau:"]
    for i in range(rows):
        f = 100.0 * i + seed * 1e-3
        lines.append("\t".join(str(v) for v in [f, r1, 0, r1 * (1 + 1e-4 * i), 0, r2, 0, r2 * (1 + 1e-4 * i), 0, 10.0, 7.0]))
    return "\n".join(lines) + "\n"


class Library:
    def __init__(self, base: Path):
        self.root = base / "v1"
        self.count = 0

    def add(self, text: str, workflow: str = "3w") -> None:
        self.count += 1
        folder = self.root / f"batches/PN/PN{self.count % 7}/samples/S{self.count}/measurements/3w"
        folder.mkdir(parents=True, exist_ok=True)
        path = folder / f"run{self.count}.lvm"
        path.write_text(text)
        Path(str(path) + ".spinlab.json").write_text(json.dumps({"version": 2, "workflow": workflow}))


def populate(lib: Library) -> None:
    for i in range(107):
        lib.add(lvm(1e-9 * (1 + 0.01 * i), 3e-9, seed=i))
    for i in range(6):
        lib.add(lvm(2e-4 * (1 + 0.01 * i), 2e-4 * (1 + 0.01 * i), seed=1000 + i))
    for i in range(707):  # 820 Field files in all, as in the audit
        lib.add(lvm(1e-4 * (1 + 0.001 * i), 1e-6, seed=2000 + i))
    lib.add(lvm(1e-9, 1e-9, first="Position"))  # not a field sweep
    lib.add(lvm(1e-9, 1e-9, seed=9999), workflow="iv")  # not 3ω


class DispositionListTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.lib = Library(self.base)
        self.root_snapshot = None

    def tearDown(self):
        self.tmp.cleanup()

    def snapshot(self) -> dict[str, str]:
        return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in self.lib.root.rglob("*") if p.is_file()}

    def test_diagnose_prints_aggregates_and_writes_nothing(self):
        populate(self.lib)
        before = self.snapshot()
        out = self.base / "private/list.json"
        lines = tool.diagnose(self.lib.root)
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(out), "--diagnose"]), 1)
        self.assertFalse(out.exists())
        self.assertEqual(before, self.snapshot())
        self.assertTrue(lines[0].startswith("files 820;"))
        self.assertIn("median|R1|: gap at rank 107", "\n".join(lines))
        self.assertTrue(any(line.startswith("agree R all rows: 6;") for line in lines))
        self.assertFalse(any("run" in line or "PN" in line or str(self.base) in line for line in lines), "no names or paths")

    def test_expected_counts_write_a_list_the_tool_accepts(self):
        populate(self.lib)
        before = self.snapshot()
        out = self.base / "private/list.json"
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(out)]), 0)
        self.assertEqual(before, self.snapshot(), "the Library is never written")
        body = json.loads(out.read_text())
        self.assertEqual(body["version"], 1)
        dispositions = [e["disposition"] for e in body["entries"]]
        self.assertEqual(dispositions.count("oneOmegaOnly"), 6)
        self.assertEqual(dispositions.count("declined"), 107)
        self.assertTrue(all(len(e["sha256"]) == 64 for e in body["entries"]))
        self.assertEqual(out.stat().st_mode & 0o777, 0o600)

    def test_digest_matches_the_swift_definition(self):
        entries = {"b" * 64: "declined", "a" * 64: "oneOmegaOnly"}
        text = f"{'a' * 64}=oneOmegaOnly\n{'b' * 64}=declined"
        self.assertEqual(tool.digest(entries), hashlib.sha256(text.encode()).hexdigest())

    def test_other_counts_write_nothing(self):
        populate(self.lib)
        self.lib.add(lvm(1e-9, 1e-9, seed=5555))  # one more noise file: 108
        out = self.base / "private/list.json"
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(out)]), 1)
        self.assertFalse(out.exists())

    def test_a_field_file_without_readable_rows_writes_nothing(self):
        populate(self.lib)
        self.lib.add(HEADER + "\n\nTableau:\n")  # an 821st Field file the script cannot read
        out = self.base / "private/list.json"
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(out)]), 1)
        self.assertFalse(out.exists())
        self.assertEqual(tool.classify(self.lib.root)["unreadableFieldFiles"], 1)

    def test_a_file_close_to_the_noise_level_writes_nothing(self):
        # 107 below and 6 agreeing as required, but one normal file sits just above 50 µV and one noise
        # file just below: the gap around the level is under 5x, so the level would decide files.
        for i in range(106):
            self.lib.add(lvm(1e-9 * (1 + 0.01 * i), 3e-9, seed=i))
        self.lib.add(lvm(4e-5, 3e-9, seed=500))
        for i in range(6):
            self.lib.add(lvm(2e-4 * (1 + 0.01 * i), 2e-4 * (1 + 0.01 * i), seed=1000 + i))
        self.lib.add(lvm(6e-5, 1e-6, seed=600))
        for i in range(706):
            self.lib.add(lvm(1e-4 * (1 + 0.001 * i), 1e-6, seed=2000 + i))
        out = self.base / "private/list.json"
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(out)]), 1)
        self.assertFalse(out.exists())

    def test_out_inside_library_or_repository_is_refused(self):
        populate(self.lib)
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(self.lib.root / "x.json")]), 2)
        self.assertEqual(tool.main(["--library-root", str(self.lib.root), "--out", str(SCRIPT.parent / "x.json")]), 2)


if __name__ == "__main__":
    unittest.main()
