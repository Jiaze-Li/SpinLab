import Foundation

/// What SpinLab makes of one evidence item before an update is stored (#692).
enum ResearchEvidenceOutcome: Equatable, Sendable {
    /// SpinLab computed the number: the item with value, unit, conditions, Dataset revision and `computed` written by SpinLab.
    case filled(ResearchEvidence)
    /// It names a number SpinLab computes, but it cannot be given or the draft says something else. Nothing is saved.
    case refused([String])
    /// Not a number SpinLab computes. It is stored as the agent entered it, and shown as not verified.
    case notComputable
}

/// Computes the evidence numbers of a research update from the Datasets the agent named. The Library only says what it needs;
/// the measurement type that has the calculation answers, and the App hands it in. `ResearchTopicService.save` takes it as a
/// required argument, so no path can store an update without it.
protocol ResearchEvidenceFilling: Sendable {
    /// One outcome for each item, in the same order. Read-only.
    func outcomes(for evidence: [ResearchEvidence], rootURL: URL, assets: LibraryAssetService) throws -> [ResearchEvidenceOutcome]

    /// The results of the analysis tools with these ids, calculated again from the values of their Datasets, and why one may not
    /// stand as SpinLab's calculation. Read-only.
    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String])
}

/// How far a number the agent wrote may be from the one SpinLab reads and still be the same (#692). A condition is often written
/// as set (30 K), and the Dataset holds what was measured (30.0012 K).
enum ResearchEvidenceTolerance {
    static let value = 1e-9
    /// The distance under which a loop figure belongs to an evidence item.
    static let temperatureK = 0.2
    /// Current and frequency.
    static let relativeCondition = 0.01

    static func sameTemperature(_ a: Double, _ b: Double) -> Bool { abs(a - b) < temperatureK }
    static func sameCondition(_ a: Double, _ b: Double) -> Bool { same(a, b, within: relativeCondition) }
    static func sameValue(_ a: Double, _ b: Double) -> Bool { same(a, b, within: value) }

    private static func same(_ a: Double, _ b: Double, within relative: Double) -> Bool {
        abs(a - b) <= relative * max(abs(a), abs(b))
    }
}
