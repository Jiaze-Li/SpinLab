import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("Main-actor polling budget")
struct MainActorPollingTests {
    @Test("A slow main actor does not use up the budget before the polls are spent")
    func slowMainActorDoesNotExpireTheBudget() async {
        var checks = 0
        let start = ContinuousClock.now
        let done = await MainActorPolling.wait(polls: 5, interval: .milliseconds(1)) {
            checks += 1
            Thread.sleep(forTimeInterval: 0.05)  // each turn costs far more than the whole nominal budget
            return checks == 4
        }
        #expect(done)
        #expect(ContinuousClock.now - start > .milliseconds(5))
    }

    @Test("A condition that never holds still fails after the budgeted polls")
    func unmetConditionFails() async {
        var checks = 0
        let done = await MainActorPolling.wait(polls: 5, interval: .milliseconds(1)) {
            checks += 1
            return false
        }
        #expect(!done)
        #expect(checks == 6)
    }

    @Test("RunLoop polling fails in bounded turns when condition never holds")
    func unmetRunLoopConditionFails() {
        var checks = 0
        let done = MainActorPolling.waitRunLoop(polls: 5, interval: 0.001) {
            checks += 1
            return false
        }
        #expect(!done)
        #expect(checks == 6)
    }
}
