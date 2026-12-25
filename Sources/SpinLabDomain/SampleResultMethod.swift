import Foundation

/// How a Sample Result's current value came about (K8): typed by hand, or computed and by what. Stored in `sample.json`
/// with the value, so the key names are part of the file format. A part that is not known is absent, never guessed.
package struct SampleResultMethod: Codable, Hashable, Sendable {
    /// true for a value the user typed (Library panel or phone); absent for a computed one.
    package var handEntered: Bool?
    /// "HFE" or "WA".
    package var extraction: String?
    /// The lock-in signal the value was read from, e.g. "3ω X" or "2ω Y".
    package var signal: String?
    /// Version of the workflow's algorithm that computed every number behind the value.
    package var algorithm: Int?

    package init(handEntered: Bool? = nil, extraction: String? = nil, signal: String? = nil, algorithm: Int? = nil) {
        self.handEntered = handEntered
        self.extraction = extraction
        self.signal = signal
        self.algorithm = algorithm
    }

    package static let typedByHand = SampleResultMethod(handEntered: true)

    /// One line shown next to the value; nil (nothing recorded) reads as unknown.
    package static func text(_ method: SampleResultMethod?) -> String {
        guard let method else { return "Method unknown (not recorded)" }
        if method.handEntered == true { return "Entered by hand" }
        return [
            method.extraction ?? "extraction unknown", method.signal ?? "signal unknown", algorithmText(method.algorithm.map(String.init)),
        ].joined(separator: ", ")
    }

    package static func algorithmText(_ version: String?) -> String { "algorithm \(version ?? "unknown")" }
}
