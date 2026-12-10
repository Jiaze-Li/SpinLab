import Foundation
import SpinLabDomain

/// What a Workbench store gives the assignment panel: whether an offered value still describes the current
/// run, a change counter to re-evaluate that, and where the confirmation is recorded.
@MainActor
protocol SampleResultAssignmentHost: AnyObject {
    var candidateEpoch: Int { get }
    func isCurrent(_ candidate: SampleResultCandidate) -> Bool
    func noteResultAssigned(metricName: String, definitionLabel: String, value: Double)
}
