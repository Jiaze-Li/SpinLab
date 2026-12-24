import Foundation
import SpinLabDomain

/// The hits an analysis run works on, captured once when the run starts. A type of its own (not a bare
/// array) so a run can only take hits the shell resolved from the selection, never a live search list.
struct WorkbenchSelectedHitsSnapshot: Sendable {
    let selectedHits: [WorkflowMeasurementSearchHit]
}
