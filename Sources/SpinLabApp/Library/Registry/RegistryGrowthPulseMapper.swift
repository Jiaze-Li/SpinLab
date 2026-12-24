import Foundation

/// Interpretation of the "预打/生长次数" (pre-ablation / growth pulse count) text — Phase 5.4.4.
/// Confirmed domain rule: an omitted pulse frequency means the confirmed default of 2 Hz. This is the
/// ONE place that owns that rule.
enum RegistryGrowthPulseMapper {
    static let defaultHz = 2

    struct Pulse: Equatable {
        var preCount: Int
        var preHz: Int
        var growthCount: Int
        var growthHz: Int
    }

    /// Parses a pulse string in either shorthand ("1000/3000") or explicit
    /// Registry notation ("1000 (2Hz) /3000 (2Hz)") form. An omitted
    /// `(NHz)` group defaults to `defaultHz`; an explicit one is preserved
    /// verbatim, never overwritten. Returns nil for anything that doesn't
    /// match this shape — never guessed past.
    ///
    /// Also reports which frequencies were omitted in the text (and so came from `defaultHz`), so the
    /// Growth normaliser can record the default's source instead of presenting it as an entered value.
    static func parseDetailed(_ raw: String) -> (pulse: Pulse, preHzOmitted: Bool, growthHzOmitted: Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(\d+)\s*(?:\(\s*(\d+)\s*Hz\s*\))?\s*/\s*(\d+)\s*(?:\(\s*(\d+)\s*Hz\s*\))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: range) else { return nil }

        func intGroup(_ index: Int) -> Int? {
            guard let groupRange = Range(match.range(at: index), in: trimmed) else { return nil }
            return Int(trimmed[groupRange])
        }

        guard let preCount = intGroup(1), let growthCount = intGroup(3) else { return nil }
        let preHz = intGroup(2) ?? defaultHz
        let growthHz = intGroup(4) ?? defaultHz
        return (
            Pulse(preCount: preCount, preHz: preHz, growthCount: growthCount, growthHz: growthHz),
            intGroup(2) == nil,
            intGroup(4) == nil
        )
    }
}
