import Foundation
import SpinLabDomain

/// Picks the standard Datasets that the Measurements overview hands to a workflow's Workbench:
/// every Dataset of the Sample that this workflow's registration accepts (all devices).
enum WorkbenchSampleHandoff {
    static func hits(
        in catalog: MeasurementCatalog, sampleKey: String,
        registration: WorkbenchV2InputRegistration, displayName: String
    ) -> [WorkflowMeasurementSearchHit] {
        let wanted = sampleKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return catalog.datasets
            .filter { registration.accepts($0) }
            .map { SearchWorkflowMeasurementsUseCase.standardHit(entry: $0, registration: registration, displayName: displayName) }
            .filter { $0.sampleKey.trimmingCharacters(in: .whitespacesAndNewlines) == wanted }
    }
}
