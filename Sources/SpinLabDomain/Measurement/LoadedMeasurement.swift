import Foundation

/// The runtime object a format loader produces from one raw measurement file, per the
/// 2026-08-08 MeasurementData/Signal architecture audit §6. Named `LoadedMeasurement`, not
/// `MeasurementData` — that name is already in use by
/// `WorkbenchMeasurementDataStore`/`WorkbenchMetricRecord` (Workbench/Modules/PlotSystem/
/// Contracts/WorkbenchResultContracts.swift), a persisted scalar analysis-metric store. Reusing
/// "MeasurementData" for this raw-loaded-signal type would collide, in name, with that unrelated,
/// already-shipping type at the opposite end of the pipeline.
///
/// Never persisted verbatim: every workflow keeps its own interpreted/derived result type
/// (e.g. `IVSweep`) for that purpose. `LoadedMeasurement` exists only to cross the
/// loader -> workflow boundary in memory.
///
/// No `hints` field: the audit (§7) found the existing filename-hint type
/// (`SpinLabDomain.ParsedFilenameHints`, resolved via Sidecar) already owns filename-derived
/// experimental conditions, and recommended loaders stop re-deriving them independently rather
/// than growing a second, competing hints type. IV's vertical slice has no loader-owned filename
/// evidence that isn't already covered by that path (temperature-from-stem stays IV workflow
/// interpretation, unchanged, in `IVLVMParser`), so no hints field is introduced here. Add one
/// only when a later migration finds a genuine, loader-owned need (see report for Phase 3c).
/// Optional raw container metadata preserved by format loaders without scientific interpretation.
/// Used to retain original header text, declared column names, and detected row width across
/// loader -> codec -> diagnostic boundaries.
package struct MeasurementRawMetadata: Sendable, Codable, Equatable {
    package var rawHeaderText: String?
    package var firstColumnHeaderName: String?
    package var declaredColumnNames: [String]
    package var detectedDataColumnCount: Int?
    package var hasTableauMarker: Bool?
    package var extra: [String: String]

    package init(
        rawHeaderText: String? = nil,
        firstColumnHeaderName: String? = nil,
        declaredColumnNames: [String] = [],
        detectedDataColumnCount: Int? = nil,
        hasTableauMarker: Bool? = nil,
        extra: [String: String] = [:]
    ) {
        self.rawHeaderText = rawHeaderText
        self.firstColumnHeaderName = firstColumnHeaderName
        self.declaredColumnNames = declaredColumnNames
        self.detectedDataColumnCount = detectedDataColumnCount
        self.hasTableauMarker = hasTableauMarker
        self.extra = extra
    }
}

package struct LoadedMeasurement: Sendable {
    package let sourceFilePath: String
    package let format: MeasurementFileFormat
    package var signals: [MeasurementColumn]
    package let rowCount: Int
    package let diagnostics: [MeasurementDiagnostic]
    package let rawMetadata: MeasurementRawMetadata?
    /// The original cell text of each column (keyed by `stableSourceKey`), kept only by loaders whose
    /// cells are text (delimited files), so a split can name its segments by what the file says
    /// instead of by a re-formatted float. Empty for every other loader.
    package let cellTexts: [String: [String]]

    package init(sourceFilePath: String,
         format: MeasurementFileFormat,
         signals: [MeasurementColumn],
         rowCount: Int,
         diagnostics: [MeasurementDiagnostic] = [],
         rawMetadata: MeasurementRawMetadata? = nil,
         cellTexts: [String: [String]] = [:]) {
        self.cellTexts = cellTexts
        self.sourceFilePath = sourceFilePath
        self.format = format
        self.signals = signals
        self.rowCount = rowCount
        self.diagnostics = diagnostics
        self.rawMetadata = rawMetadata
    }
}
