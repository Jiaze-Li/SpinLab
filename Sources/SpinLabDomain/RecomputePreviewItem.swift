import Foundation

package enum RecomputeDiffStatus: Sendable {
    case willUpdate
    case migration
    case added
    case ruleRemoved
    case manualOverride
    case noChange

    package var label: String {
        switch self {
        case .willUpdate:     return "将更新"
        case .migration:      return "迁移"
        case .added:          return "新增"
        case .ruleRemoved:    return "规则未命中"
        case .manualOverride: return "手动覆盖保留"
        case .noChange:       return "无变化"
        }
    }

    package var groupIndex: Int {
        switch self {
        case .willUpdate, .migration, .added, .ruleRemoved: return 0
        case .manualOverride: return 1
        case .noChange:       return 2
        }
    }

    package var isActionable: Bool {
        switch self {
        case .willUpdate, .migration, .added, .ruleRemoved: return true
        case .manualOverride, .noChange: return false
        }
    }
}

package struct RecomputeDiffItem: Identifiable, Sendable {
    package var id: String          // "\(sidecarPath)|\(fieldKey)"
    package var sidecarPath: String
    package var sampleID: String
    package var workflow: String
    package var sourceFileName: String
    package var fieldKey: String
    package var oldValue: String?
    package var newValue: String?
    package var oldSource: String?
    package var newSource: String?
    package var status: RecomputeDiffStatus

    package init(
        id: String,
        sidecarPath: String,
        sampleID: String,
        workflow: String,
        sourceFileName: String,
        fieldKey: String,
        oldValue: String? = nil,
        newValue: String? = nil,
        oldSource: String? = nil,
        newSource: String? = nil,
        status: RecomputeDiffStatus
    ) {
        self.id = id
        self.sidecarPath = sidecarPath
        self.sampleID = sampleID
        self.workflow = workflow
        self.sourceFileName = sourceFileName
        self.fieldKey = fieldKey
        self.oldValue = oldValue
        self.newValue = newValue
        self.oldSource = oldSource
        self.newSource = newSource
        self.status = status
    }
}
