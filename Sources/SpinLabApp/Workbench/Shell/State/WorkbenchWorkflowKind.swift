import Foundation
import SpinLabDomain

/// Canonical typed identity for the concrete Workbench workflows (one case each).
///
/// `WorkbenchFeatureStore.workflowKind(for:)` is the single owner of the mapping from a
/// raw Rule Book workflow id string to one of these cases. Both view dispatch
/// (`WorkflowWorkspaceRegistry`) and state/business access (`WorkbenchFeatureStore`'s own
/// accessors) switch on this typed value instead of independently re-deriving the same
/// `workflowID ==` string chain.
///
/// ## Adding a new workflow
/// Add a case here, then handle it in every downstream exhaustive switch — the compiler
/// will point at each one. See `docs/architecture/workbench/ADDING_WORKFLOW.md`.
enum WorkbenchWorkflowKind: CaseIterable {
    case ahe
    case threeOmega
    case xyRotation
    case iv
    case rsm
    case rt
    case afm

    /// The Workbench page of a workflow; nil for one that has none. `WorkflowKey` owns the ids, so a new
    /// key does not compile until it is decided here.
    init?(_ key: WorkflowKey) {
        switch key {
        case .ahe:        self = .ahe
        case .threeOmega: self = .threeOmega
        case .xyRotation: self = .xyRotation
        case .iv:         self = .iv
        case .rsm:        self = .rsm
        case .rt:         self = .rt
        case .afm:        self = .afm
        case .mr:         return nil
        }
    }
}
