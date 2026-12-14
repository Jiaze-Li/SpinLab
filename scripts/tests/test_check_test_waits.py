#!/usr/bin/env python3
"""Unit tests for scripts/check_test_waits.py."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "check_test_waits.py"
SPEC = importlib.util.spec_from_file_location("check_test_waits", SCRIPT_PATH)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class CheckTestWaitsTest(unittest.TestCase):
    def _scan_snippet(self, rel: str, content: str) -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
            return MODULE.scan_root(root)

    def test_rejects_wall_clock_deadlines(self) -> None:
        cases = [
            ("timeout-ms", "func waitUntil(timeoutMS: UInt64 = 5000) async {}"),
            ("dispatch-deadline", "let d = DispatchTime.now().uptimeNanoseconds + 1000"),
            ("continuous-clock-deadline", "let d = ContinuousClock.now + .seconds(5)"),
            ("date-deadline-var", "let deadline = Date().addingTimeInterval(30)"),
            ("while-wall-clock", "while Date() < end {}"),
            ("while-wall-clock", "while ContinuousClock.now < end {}"),
            ("while-elapsed", "while elapsed <= deadline {}"),
            ("wall-clock-elapsed-assert", "let elapsed = Date().timeIntervalSince(start)"),
        ]
        for rule_id, snippet in cases:
            with self.subTest(rule_id=rule_id, snippet=snippet):
                violations = self._scan_snippet("Tests/SpinLabAppTests/Sample.swift", snippet)
                self.assertEqual(len(violations), 1, f"expected 1 violation for {snippet}, got {violations}")
                self.assertIn(f"[{rule_id}]", violations[0])

    def test_allows_comments_strings_shared_helper_and_fixed_runloop(self) -> None:
        safe = """
        // timeoutMS and let deadline = Date().addingTimeInterval(5)
        /* while Date() < deadline {} */
        let note = "let deadline = ContinuousClock.now + .seconds(1)"
        let ok = await MainActorPolling.wait(polls: 50, interval: .milliseconds(20)) { true }
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        """
        self.assertEqual(self._scan_snippet("Tests/SpinLabAppTests/Safe.swift", safe), [])
        self.assertEqual(
            self._scan_snippet(
                "Tests/SpinLabAppTests/Support/MainActorPolling.swift",
                "let deadline = Date().addingTimeInterval(1)",
            ),
            [],
        )

    def test_passes_on_repository_head(self) -> None:
        repo_root = Path(__file__).resolve().parents[2]
        self.assertEqual(MODULE.scan_root(repo_root), [])


if __name__ == "__main__":
    unittest.main()
