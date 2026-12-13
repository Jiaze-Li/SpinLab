"""Tests for scripts/run_tests_in_parallel.py: every test type lands in exactly one chunk, and a
run that executes fewer tests than `swift test list` lists counts as failed."""
import collections
import importlib.util
import sys
import unittest
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "run_tests_in_parallel", Path(__file__).resolve().parents[1] / "run_tests_in_parallel.py"
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class MakeChunksTests(unittest.TestCase):
    def test_every_type_once_and_gated_types_spread(self):
        per_type = collections.Counter({f"T{i}": (i % 7) + 1 for i in range(40)})
        gated = {f"T{i}" for i in range(0, 40, 5)}
        with mock.patch.object(mod, "rules_gated_types", return_value=gated):
            chunks = mod.make_chunks(per_type, 6)
        flat = [t for c in chunks for t in c]
        self.assertEqual(sorted(flat), sorted(per_type))
        gated_per_chunk = [sum(1 for t in c if t in gated) for c in chunks]
        self.assertLessEqual(max(gated_per_chunk) - min(gated_per_chunk), 1)

    def test_fewer_types_than_chunks(self):
        with mock.patch.object(mod, "rules_gated_types", return_value=set()):
            chunks = mod.make_chunks(collections.Counter({"A": 3, "B": 1}), 9)
        self.assertEqual(sorted(t for c in chunks for t in c), ["A", "B"])


class CountCheckTests(unittest.TestCase):
    def run_main(self, ran_per_chunk):
        per_type = collections.Counter({"A": 2, "B": 2})
        calls = iter(ran_per_chunk)

        def fake_run_chunk(k, types, logdir):
            log = Path(logdir) / f"chunk{k}.log"
            log.write_text("")
            return 0, next(calls), 0, 0.0, log

        with mock.patch.object(mod, "listed_tests", return_value=per_type), \
             mock.patch.object(mod, "rules_gated_types", return_value=set()), \
             mock.patch.object(mod, "run_chunk", side_effect=fake_run_chunk), \
             mock.patch.object(sys, "argv", ["x", "--workers", "1"]), \
             mock.patch("builtins.print"):
            return mod.main()

    def test_all_tests_ran_passes(self):
        self.assertEqual(self.run_main([2, 2]), 0)

    def test_missing_tests_fail_the_run(self):
        self.assertNotEqual(self.run_main([2, 1]), 0)


if __name__ == "__main__":
    unittest.main()
