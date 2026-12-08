import Foundation

package struct SampleWorkSummary: Hashable, Sendable, Identifiable {
    package let sampleKey: String
    package let displayTitle: String
    package let workflowRows: [WorkflowWorkSummary]
    package let unknownWorkflowIDs: [String]
    package let lastRefreshedAt: Date
    package let lastActivityAt: Date?

    package var id: String {
        sampleKey.isEmpty ? "__unknown_sample__" : sampleKey
    }

    package init(
        sampleKey: String,
        displayTitle: String,
        workflowRows: [WorkflowWorkSummary],
        unknownWorkflowIDs: [String],
        lastRefreshedAt: Date,
        lastActivityAt: Date? = nil
    ) {
        self.sampleKey = sampleKey
        self.displayTitle = displayTitle
        self.workflowRows = workflowRows
        self.unknownWorkflowIDs = unknownWorkflowIDs
        self.lastRefreshedAt = lastRefreshedAt
        self.lastActivityAt = lastActivityAt
    }
}

package struct WorkflowWorkSummary: Hashable, Sendable, Identifiable {
    package let sampleKey: String
    package let workflowID: String
    package let workflowDisplayName: String
    package let fileCount: Int
    package let chartLinkedFileCount: Int
    package let status: SampleWorkStatus

    package var id: String {
        "\(sampleKey.isEmpty ? "__unknown_sample__" : sampleKey)::\(workflowID)"
    }

    package init(
        sampleKey: String,
        workflowID: String,
        workflowDisplayName: String,
        fileCount: Int,
        chartLinkedFileCount: Int,
        status: SampleWorkStatus
    ) {
        self.sampleKey = sampleKey
        self.workflowID = workflowID
        self.workflowDisplayName = workflowDisplayName
        self.fileCount = fileCount
        self.chartLinkedFileCount = chartLinkedFileCount
        self.status = status
    }
}
