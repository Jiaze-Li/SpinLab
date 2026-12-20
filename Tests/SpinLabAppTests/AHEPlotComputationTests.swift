import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// The AHE computation gives the same numbers as the use-case chain the Workbench ran before (#455).
@Suite("AHE plot computation")
struct AHEPlotComputationTests {

    private static let colHeader = "Comment,Time Stamp (sec),Status (code),Temperature (K),Magnetic Field (Oe),Sample Position (deg),Bridge 1 Resistivity (Ohm),Bridge 1 Excitation (uA),Bridge 2 Resistivity (Ohm),Bridge 2 Excitation (uA),Bridge 3 Resistivity (Ohm),Bridge 3 Excitation (uA),Bridge 4 Resistivity (Ohm),Bridge 4 Excitation (uA),Bridge 1 Std. Dev. (Ohm),Bridge 2 Std. Dev. (Ohm),Bridge 3 Std. Dev. (Ohm),Bridge 4 Std. Dev. (Ohm),Number of Readings,Bridge 1 Resistance (Ohms),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms),Bridge 4 Resistance (Ohms)"

    private static let ch1ch2 = """
    [Header]
    TITLE, test
    [Data]
    \(colHeader)
    ,0,4449,80.0,10000.0,0,1.0,500,2.0,500,,,,,,,,,25,1.0,2.0,,
    ,1,4449,80.0,5000.0,0,0.9,500,1.9,500,,,,,,,,,25,0.9,1.9,,
    ,2,4449,80.0,-5000.0,0,0.8,500,1.8,500,,,,,,,,,25,0.8,1.8,,
    ,3,4449,80.0,-10000.0,0,0.7,500,1.7,500,,,,,,,,,25,0.7,1.7,,
    """

    private func withFile<T>(_ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "spinlab-ahe-computation-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "ahe.dat")
        try Self.ch1ch2.write(to: url, atomically: true, encoding: .utf8)
        return try body(url)
    }

    private func selections(_ url: URL) -> [AHEPlotSelectionItem] {
        [
            .init(sampleKey: "PN31|o|STO|111", sourceFilePath: url.path, channel: .ch1, conditions: ["temperature": "80K"]),
            .init(sampleKey: "PN31|b|STO|111", sourceFilePath: url.path, channel: .ch2)
        ]
    }

    @Test("Analyze matches ingestion, correction, metric extraction and verdicts")
    func analyzeMatchesUseCases() throws {
        try withFile { url in
            let items = selections(url)
            let labels = ["PN31|o|STO|111": "PN31-o", "PN31|b|STO|111": "PN31-b"]
            let analysis = try AHEPlotComputation.analyze(selections: items, sampleLabelsBySampleKey: labels)

            let (ingestion, resolved) = try IngestAHESelectionsUseCase().executeResolvingInputs(
                selections: items, resolveStandardInput: nil
            )
            let corrected = AHEBackgroundCorrectionUseCase().correctedSeries(ingestion.series)
            let metrics = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: corrected).metrics
            let verdicts = BuildAHEResultCandidatesUseCase().execute(
                selections: items, correctedSeries: corrected, metrics: metrics, resolvedInputs: resolved
            )

            #expect(analysis.ingestion == ingestion)
            #expect(analysis.resolvedInputs == resolved)
            #expect(analysis.metrics == metrics)
            #expect(analysis.candidateVerdicts == verdicts)
            #expect(analysis.sampleKeys == ingestion.series.compactMap(\.sampleID))
            #expect(Set(analysis.sampleKeys) == ["PN31|o|STO|111", "PN31|b|STO|111"])
            #expect(analysis.sampleLabelsBySampleKey == labels)
            #expect(analysis.conditionsBySampleKey["PN31|o|STO|111"] == ["temperature": "80K"])
        }
    }

    @Test("Payloads match the payload use case")
    func payloadsMatchUseCase() throws {
        try withFile { url in
            let ingestion = try IngestAHESelectionsUseCase().execute(selections: selections(url))
            let order = Array(WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: ingestion.series).map(\.identityKey).reversed())
            let hidden = [order[0]]
            let actual = AHEPlotComputation.payloads(
                ingestion: ingestion, title: "AHE 80K", seriesOrder: order, hiddenSeriesKeys: hidden, minGapFraction: 0.2
            )
            let expected = BuildAHEPlotPayloadUseCase().executePayloads(
                ingestion: ingestion, title: "AHE 80K", styleParams: [:],
                seriesOrder: order, hiddenSeriesKeys: hidden, minGapFraction: 0.2
            )
            #expect(actual.manifestPayload == expected.manifestPayload)
            #expect(actual.displayPayload == expected.displayPayload)
            #expect(actual.warnings == expected.warnings)
        }
    }

    @Test("Title uses the first sample by key and the override wins")
    func title() {
        let tokens = AHEPlotComputation.titleTokens(
            sampleKeys: ["S2", "S1"],
            sampleLabelsByKey: ["S1": "PN1-a", "S2": "PN2-b"],
            numericDisplayByKey: ["S1": ["厚度": "5nm"]],
            conditionsByKey: ["S1": ["temperature": "80K"]]
        )
        #expect(tokens == ["sample": "PN1-a", "厚度": "5nm", "测试温度": "80K"])
        #expect(AHEPlotComputation.titleTokens(sampleKeys: [], sampleLabelsByKey: [:], numericDisplayByKey: [:], conditionsByKey: [:]).isEmpty)
        let resolved = AHEPlotComputation.title(template: "#tab #sample", titleOverride: "", tokens: tokens)
        #expect(resolved == WorkbenchTitleResolver.resolve(template: "#tab #sample", tokens: tokens.merging(["tab": "AHE"]) { $1 }))
        #expect(AHEPlotComputation.title(template: "#tab", titleOverride: "Mine", tokens: tokens) == "Mine")
    }
}
