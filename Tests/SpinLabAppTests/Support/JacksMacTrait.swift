import Foundation
import Testing

/// Marks a test that only Jack's Mac can pass, because it needs his files or his macOS version. On a GitHub Mac
/// it is skipped by name, and scripts/run_tests_in_parallel.py records that it still waits for his Mac.
/// "Full run without a Mac" in docs/architecture/TESTING_STRATEGY.md says how the wait ends.
extension Trait where Self == ConditionTrait {
    static func onJacksMac(_ why: String) -> Self {
        .disabled(if: ProcessInfo.processInfo.environment["SPINLAB_ON_GITHUB_MAC"] == "1", "needs Jack's Mac: \(why)")
    }
}
