import Foundation
import SpinLabDomain

/// Chooses the result summary of a measurement: the user's draft, else the analysis module's default.
struct WorkbenchState {
    func resolvedSummary(
        for measurement: SpinLabDomain.Measurement,
        draftSummary: String,
        analysisModule: AnalysisModuleExtension
    ) -> String {
        draftSummary.isEmpty ? analysisModule.defaultResultSummary(for: measurement) : draftSummary
    }
}
