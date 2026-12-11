import Foundation

/// Declares one source entry for an input a workflow consumes (#407).
/// Multiple entries for the same `id` are ordered by priority; the first matching entry wins.
package struct WorkflowDeclaredInput: Codable, Hashable, Sendable, Identifiable {
    package enum SourceKind: String, Codable, Hashable, Sendable {
        /// Number + suffix token in filename (e.g. `N deg`, `N shift`).
        case filenameToken
        /// Exact word token in filename (e.g. `wafer`).
        case filenameWord
        /// Instrument-labelled value in filename (e.g. `T_… K`, `H_… Oe`).
        case instrumentLabel
        /// Quantity read from the measurement file content itself.
        case fileContent
    }

    package enum ValueKind: String, Codable, Hashable, Sendable {
        /// Original text preserved verbatim (e.g. device `"30deg"`, `"wafer"`).
        case text
        /// Numeric physical quantity converted to `unit` via `UnitBook`.
        case quantity
    }

    /// Canonical input key: e.g. "device", "phiOffset", "temperature", "field".
    package var id: String
    /// Human-readable label shown in Rules -> Workflow (e.g. "Device", "φ offset").
    package var displayName: String?
    package var source: SourceKind
    package var valueKind: ValueKind
    /// For `filenameToken`: accepted suffixes (e.g. ["deg"], ["shift"]).
    /// For `filenameWord`: accepted exact words (e.g. ["wafer"]).
    /// For `instrumentLabel`: label prefixes before `_` (e.g. ["T"], ["H"]).
    package var matchers: [String]
    /// Target unit for `quantity` values (e.g. "deg", "K", "T"). Nil for `text`.
    package var unit: String?
    /// Optional expected unit on `instrumentLabel` (e.g. "K" for `T_… K`, "Oe" for `H_… Oe`).
    package var sourceUnit: String?

    package init(
        id: String,
        displayName: String? = nil,
        source: SourceKind,
        valueKind: ValueKind,
        matchers: [String] = [],
        unit: String? = nil,
        sourceUnit: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.source = source
        self.valueKind = valueKind
        self.matchers = matchers
        self.unit = unit
        self.sourceUnit = sourceUnit
    }
}
