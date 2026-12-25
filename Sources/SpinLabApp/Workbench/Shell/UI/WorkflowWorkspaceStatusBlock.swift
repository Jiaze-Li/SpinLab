import SwiftUI

/// The bottom of the right column: run trace and warnings.
struct WorkflowWorkspaceStatusBlock: View {
    let trace: WorkbenchRunTraceProjection?
    let traceDetails: [WorkbenchRunTraceDetail]
    let warningEntries: [WorkbenchWarningEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.lg) {
            WorkbenchTracePanel(trace: trace, details: traceDetails)
            WorkbenchWarningPanel(entries: warningEntries)
        }
    }
}
