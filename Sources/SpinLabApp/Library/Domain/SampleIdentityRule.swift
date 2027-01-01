import Foundation

/// L1: the single definition of the permanent Sample identity (`smp_…`): prefix, random generation,
/// deterministic conversion of a phone submission id, and format validation. Nothing else in the
/// code base may spell the prefix or build / validate a Sample UID.
enum SampleIdentityRule {
    static let prefix = "smp_"

    static func makeRandomUID() -> String {
        prefix + UUID().uuidString.lowercased()
    }

    /// Deterministic UID of the substrate at `index` (0 is the first) of one phone submission. The first
    /// keeps the plain submission UID, later ones get a stable "-2", "-3" suffix, so a repeated pickup
    /// finds every sample already there.
    static func uid(forSubmissionId submissionId: String, index: Int = 0) -> String {
        uid(baseUID: prefix + submissionId.lowercased(), index: index)
    }

    /// The UID of the substrate at `index` for an already-built base UID (first one unchanged).
    static func uid(baseUID: String, index: Int) -> String {
        index <= 0 ? baseUID : "\(baseUID)-\(index + 1)"
    }

    /// A UID is path-safe by construction: `smp_` + lowercase hex / dash only.
    static func isValidUID(_ value: String) -> Bool {
        guard value.hasPrefix(prefix), value.count > prefix.count else { return false }
        return value.dropFirst(prefix.count).allSatisfy { ($0.isASCII && $0.isNumber) || ("a"..."f").contains($0) || $0 == "-" }
    }
}
