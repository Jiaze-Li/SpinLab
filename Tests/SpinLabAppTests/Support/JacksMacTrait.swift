import Foundation
import Testing

/// Marks a test that only Jack's Mac can pass, because it reads his real measurement files. A GitHub Mac skips
/// it by name. scripts/cloud_full_run.py accepts no GitHub run for a change to the code it checks (MAC_AREAS there).
extension Trait where Self == ConditionTrait {
    static func onJacksMac(_ why: String) -> Self {
        .disabled(if: ProcessInfo.processInfo.environment["SPINLAB_ON_GITHUB_MAC"] == "1", "needs Jack's Mac: \(why)")
    }
}
