// Test-only shorthands over workflow renderers and use cases. Product code asks for the manifest
// and display payloads together and resolves standard Datasets, so these single-path forms live
// with the tests that use them (unused-code rule 6a: code only tests call is not product code).
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

extension IVPlotRenderer {
    /// Manifest payload of the 1st-harmonic-vs-current plot with no series hidden.
    mutating func makeFirstHarmonicPayload(sweeps: [IVSweep], device: String) -> WorkbenchPlotPayload? {
        makeFirstHarmonicPayloads(sweeps: sweeps, device: device, hiddenSeriesKeys: [])?.manifestPayload
    }

    /// Manifest payload of the 2nd-harmonic-vs-current plot with no series hidden.
    mutating func makeSecondHarmonicPayload(sweeps: [IVSweep], device: String) -> WorkbenchPlotPayload? {
        makeSecondHarmonicPayloads(sweeps: sweeps, device: device, hiddenSeriesKeys: [])?.manifestPayload
    }
}

extension BuildAHEPlotPayloadUseCase {
    /// Manifest payload only, with the default order, visibility and gap.
    func execute(
        ingestion: AHEIngestionResult,
        workflowID: String = "AHE",
        workflowDisplayName: String = "AHE",
        title: String,
        styleParams: [String: String] = [:]
    ) -> WorkbenchPlotPayload {
        executePayloads(
            ingestion: ingestion,
            workflowID: workflowID,
            workflowDisplayName: workflowDisplayName,
            title: title,
            styleParams: styleParams
        ).manifestPayload
    }
}

extension IngestAHESelectionsUseCase {
    /// Ingestion through the path loader only (no standard-Dataset resolver).
    func execute(
        selections: [AHEPlotSelectionItem],
        numericDisplayBySample: [String: [String: String]] = [:],
        parseFile: (URL) throws -> LoadedMeasurement = { url in try PPMSDATLoader().load(fileURL: url) }
    ) throws -> AHEIngestionResult {
        try executeResolvingInputs(
            selections: selections, numericDisplayBySample: numericDisplayBySample,
            parseFile: parseFile, resolveStandardInput: nil
        ).result
    }
}
