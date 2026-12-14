import Foundation
@testable import SpinLabApp

extension AutoPlotRunner {
    /// Returns once everything queued so far has finished (test-side; product code never waits for idle).
    func waitUntilIdle() async {
        while let current = chain {
            await current.value
            if chain == current { break }
        }
    }
}
