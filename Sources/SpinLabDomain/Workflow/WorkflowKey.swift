import Foundation

/// Typed application-capability identifier for workflows with concrete Workbench/dispatch support.
/// Raw values match the corresponding `id` fields in `workflow.json`, but this enum is not the
/// canonical list of Rule Book workflow membership — `workflow.json` is. A Rule Book workflow
/// with no case here is a valid, unimplemented workflow and must be handled safely, not crash.
package enum WorkflowKey: String, CaseIterable, Codable, Hashable, Sendable {
    case mr         = "MR"
    case ahe        = "ahe"
    case iv         = "IV"
    case threeOmega = "3w"
    case rt         = "RT"
    case xyRotation = "XY"
    case rsm        = "rsm"
    case afm        = "afm"

    /// Default search prefix pre-filled into the search box.
    package var searchPrefix: String {
        switch self {
        case .mr:         return "MR "
        case .ahe:        return "ahe "
        case .iv:         return "IV "
        case .threeOmega: return "3w "
        case .rt:         return "RT "
        case .xyRotation: return "xy "
        case .rsm:        return "rsm "
        case .afm:        return "afm "
        }
    }

}

// MARK: - Comparing workflow ids

extension WorkflowKey {
    /// The one spelling in which workflow ids are compared. Rules Books, sidecars, the Library and saved
    /// charts write the same id in different case (`ahe`, `AHE`), so no other code changes case itself.
    /// Also for Rules Book workflows that have no case here.
    package static func normalized(_ id: String) -> String { id.lowercased() }

    /// Whether two ids name the same workflow. A missing id names none.
    package static func isSame(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        return normalized(lhs) == normalized(rhs)
    }

    /// Whether `id` names this workflow.
    package func matches(_ id: String?) -> Bool { Self.isSame(rawValue, id) }
}

// MARK: - Domain model bridge

extension WorkflowKey {
    /// Maps to the legacy WorkflowKind stored in Codable domain model structs.
    /// Used only at the import pipeline boundary; do not use elsewhere.
    package var legacyKind: SpinLabDomain.WorkflowKind {
        switch self {
        case .ahe:        return .amrPhe
        case .threeOmega: return .threeOmegaAHE
        case .xyRotation: return .xyRotation
        case .rsm:        return .rsm
        case .afm:        return .afm
        case .mr, .iv, .rt: return .amrPhe
        }
    }
}
