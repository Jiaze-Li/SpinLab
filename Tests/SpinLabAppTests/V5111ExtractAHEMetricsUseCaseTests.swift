import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("V5.1.11 Extract AHE Metrics UseCase")
struct V5111ExtractAHEMetricsUseCaseTests {

    @Test("parseSampleKey trims the first label segment")
    func parseSampleKeyTrimsFirstSegment() {
        #expect(ExtractAHEMetricsUseCase.parseSampleKey(from: "  SK-A  | ch1") == "SK-A")
        #expect(ExtractAHEMetricsUseCase.parseSampleKey(from: "   ") == nil)
    }

    @MainActor
    @Test("updateHcCandidate normalizes raw input in the store")
    func updateHcCandidateNormalizesRawInput() {
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)

        store.updateHcCandidate(rawValue: "   ", rawReason: "ignored")
        #expect(store.pendingMetricOverride == nil)

        store.updateHcCandidate(rawValue: " 1.25 ", rawReason: "  checked ")
        #expect(store.pendingMetricOverride?.proposedValue == 1.25)
        #expect(store.pendingMetricOverride?.reason == "checked")

        store.updateHcCandidate(rawValue: "invalid", rawReason: "checked")
        #expect(store.pendingMetricOverride == nil)
    }

    @MainActor
    @Test("updateRAHECandidate normalizes raw input in the store")
    func updateRAHECandidateNormalizesRawInput() {
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)

        store.updateRAHECandidate(rawValue: " 2.5 ", rawReason: "   ")
        #expect(store.pendingRAHEOverride?.proposedValue == 2.5)
        #expect(store.pendingRAHEOverride?.reason == "visual check")

        store.updateRAHECandidate(rawValue: "invalid", rawReason: "checked")
        #expect(store.pendingRAHEOverride == nil)
    }
}
