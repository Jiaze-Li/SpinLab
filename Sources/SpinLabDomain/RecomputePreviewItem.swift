import Foundation

package enum RecomputeDiffStatus: Sendable {
    case willUpdate
    case migration
    case added
    case ruleRemoved
    case manualOverride
    case noChange
    case readFailed

    package var groupIndex: Int {
        switch self {
        case .willUpdate, .migration, .added, .ruleRemoved, .readFailed: return 0
        case .manualOverride: return 1
        case .noChange:       return 2
        }
    }

    package var isActionable: Bool {
        switch self {
        case .willUpdate, .migration, .added, .ruleRemoved: return true
        case .manualOverride, .noChange, .readFailed: return false
        }
    }
}

package struct RecomputeDiffItem: Identifiable, Sendable {
    package var id: String          // "\(sidecarPath)|\(fieldKey)"
    package var sampleID: String
    package var workflow: String
    package var sourceFileName: String
    package var fieldKey: String
    package var oldValue: String?
    package var newValue: String?
    package var status: RecomputeDiffStatus

    package init(
        id: String,
        sampleID: String,
        workflow: String,
        sourceFileName: String,
        fieldKey: String,
        oldValue: String? = nil,
        newValue: String? = nil,
        status: RecomputeDiffStatus
    ) {
        self.id = id
        self.sampleID = sampleID
        self.workflow = workflow
        self.sourceFileName = sourceFileName
        self.fieldKey = fieldKey
        self.oldValue = oldValue
        self.newValue = newValue
        self.status = status
    }
}
