import Foundation

/// The one way a Workbench's warnings reach what it saves: a doubt the user's own choice raised is shown in the
/// Workbench and recorded with the saved Plot and its run trace, next to the inputs actually used (specs/01).
/// A warning-free run adds nothing, so identities and manifests of earlier runs are unchanged.
extension WorkbenchWarningLog {
    static let recordedParamKey = "warnings"

    /// `params` plus this log's warnings as one text entry (unchanged when the log is empty).
    func recorded(in params: [String: String]) -> [String: String] {
        guard !isEmpty else { return params }
        var out = params
        out[Self.recordedParamKey] = entries.map { "\($0.source): \($0.message)" }.joined(separator: ";;")
        return out
    }
}
