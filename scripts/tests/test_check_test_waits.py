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
            ("continuous-clock-deadline", "let d = SuspendingClock.now + .seconds(5)"),
            ("date-deadline-var", "let deadline = Date().addingTimeInterval(30)"),
            ("date-deadline-var", "let deadline = Date.now.addingTimeInterval(2.0)"),
            ("wall-clock-loop-guard", "while Date() < end {}"),
            ("wall-clock-loop-guard", "while Date.now < deadline {}"),
            ("wall-clock-loop-guard", "while !done && Date() < stopAt {}"),
            ("wall-clock-loop-guard", "while end > Date() {}"),
            ("wall-clock-loop-guard", "while ContinuousClock.now < end {}"),
            ("wall-clock-loop-guard", "while SuspendingClock.now <= limit {}"),
            ("wall-clock-loop-guard", "while DispatchTime.now() < end {}"),
            ("wall-clock-loop-guard", "while DispatchTime.now().uptimeNanoseconds < end {}"),
            ("wall-clock-loop-guard", "while CFAbsoluteTimeGetCurrent() < end {}"),
            ("wall-clock-loop-guard", "while ProcessInfo.processInfo.systemUptime < end {}"),
            ("wall-clock-loop-guard", "guard Date.now < end else { return }"),
            ("wall-clock-loop-guard", "guard deadline > CFAbsoluteTimeGetCurrent() else { break }"),
            ("while-elapsed", "while elapsed <= deadline {}"),
            ("wall-clock-elapsed-assert", "let elapsed = Date().timeIntervalSince(start)"),
            ("wall-clock-elapsed-assert", "let elapsed = Date.now.timeIntervalSince(start)"),
        ]
        for rule_id, snippet in cases:
            with self.subTest(rule_id=rule_id, snippet=snippet):
                violations = self._scan_snippet("Tests/SpinLabAppTests/Sample.swift", snippet)
                self.assertGreaterEqual(len(violations), 1, f"expected violation for {snippet}, got {violations}")
                self.assertTrue(
                    any(f"[{rule_id}]" in v for v in violations),
                    f"expected [{rule_id}] in {violations}",
                )

    def test_allows_comments_strings_shared_helper_and_fixed_runloop(self) -> None:
        safe = """
        // timeoutMS and let deadline = Date().addingTimeInterval(5)
        /* while Date() < deadline {} */
        let note = "let deadline = ContinuousClock.now + .seconds(1)"
        let ok = await MainActorPolling.wait(polls: 50, interval: .milliseconds(20)) { true }
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let fixtureTime = now.addingTimeInterval(10)
        let futureDate = Date().addingTimeInterval(60)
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
