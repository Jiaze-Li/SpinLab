import Foundation
import SpinLabDomain

/// Display label of a search hit's sample, read through the sample-key grammar that Inbox owns.
extension WorkflowMeasurementSearchHit {
    var sampleBatchAndSubstrate: String {
        if let descriptor = SampleSemanticDescriptor.fromSampleKey(sampleKey),
           let batch = descriptor.batch {
            let treatment = descriptor.processingTokens.sorted().joined(separator: "+")
            let material = descriptor.material ?? ""
            let orientation = descriptor.orientation ?? ""
            let substrate = "\(material)\(orientation)"
            return [batch, treatment, substrate]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }

        if sampleSubstrate.isEmpty {
            return batchID
        }
        return "\(batchID) \(sampleSubstrate)"
    }
}
