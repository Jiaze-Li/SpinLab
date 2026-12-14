import Foundation

/// Waiting for work that has to come back to the main actor.
///
/// In a full parallel run the main actor serves thousands of tests in turn, and one turn can take
/// many seconds. A wall-clock deadline then expires after only a handful of turns and measures that
/// queue rather than the operation under test. The budget here is the number of polls instead:
/// every poll is one more main-actor turn the operation also had. Each poll sleeps `interval`, so
/// on an idle main actor the budget is never shorter than `polls * interval` of wall time.
@MainActor
enum MainActorPolling {
    static func wait(polls: Int, interval: Duration, until condition: () -> Bool) async -> Bool {
        for _ in 0..<polls {
            if condition() { return true }
            try? await Task.sleep(for: interval)
            if Task.isCancelled { break }
        }
        return condition()
    }

    /// Synchronous counterpart for tests that pump `RunLoop.current` while waiting for SwiftUI/AppKit
    /// callbacks on the main actor. Counts loop turns instead of a wall-clock deadline.
    @discardableResult
    static func waitRunLoop(polls: Int, interval: TimeInterval, until condition: () -> Bool) -> Bool {
        for _ in 0..<polls {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(interval))
        }
        return condition()
    }
}
