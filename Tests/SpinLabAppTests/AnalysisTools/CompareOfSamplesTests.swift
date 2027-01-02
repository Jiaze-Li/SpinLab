import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Compare of Samples and CLI", .rulesGlobalState)
struct CompareOfSamplesTests {
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    private func runCLI(_ lab: AnalysisToolPublicationTests.Lab, _ words: [String]) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.toolResultsFolder = lab.tools.folder
        environment.progress = { _ in }
        return try InboxAgentCommandLine.run(
            command: "analyze",
            arguments: ["SpinLab", "--inbox-agent", "analyze", "compare"] + words,
            environment: environment
        )
    }

    private func addGrowthTags(sampleUID: String, batchID: String, fields: [GrowthRawField], root: URL, store: LibraryStore) throws {
        let submission = GrowthAppendSubmission(
            operationID: "op-\(UUID().uuidString.prefix(8))",
            batchID: batchID,
            growthTypeID: "pld",
            fields: fields,
            sampleUIDs: [sampleUID],
            origin: .historical(pldConventions: false),
            orderCheck: .acknowledged
        )
        try store.commitGrowthAppend(submission, rootURL: root)
    }

    private func addSample(batchID: String, substrate: String, root: URL, store: LibraryStore) throws -> String {
        let made = try AssetTestSupport.makeSample(store: store, root: root, batch: batchID)
        let uid = try #require(made.sampleUID)
        if var loaded = store.sampleRecords.listed(in: store.v2SampleDirectoryURL(root, sampleUID: uid)) {
            loaded.substrateDisplay = substrate
            loaded.substrateRaw = substrate
            loaded.substrateTokens = [substrate]
            try store.writeSampleChecked(loaded, to: store.v2SampleDirectoryURL(root, sampleUID: uid))
        }
        return uid
    }

    @Test("Temperature comparison works across temperatures and writes standard PNG/JSON figures")
    func temperatureComparisonAndFigures() throws {
        let lab = AnalysisToolPublicationTests.Lab(world: try .make()); defer { lab.world.cleanup() }
        _ = try lab.measure(0, factor: 1.0, salt: 1, temperature: "30")
        _ = try lab.measure(0, factor: 1.8, salt: 2, temperature: "60")
        let figDir = lab.world.scratch.appending(path: "cmp-figs", directoryHint: .isDirectory)

        let ran = try runCLI(lab, [
            "--sample", lab.world.e.s.uidA,
            "--by", "temperature",
            "--harmonic", "3",
            "--figures", figDir.path,
            "--library", lab.world.e.root.path
        ])
        #expect(ran.exitCode == 0)
        let answer = try JSONDecoder().decode(CompareOfSamples.Answer.self, from: Data(try #require(ran.output).utf8))
        #expect(answer.variable == "temperature")
        #expect(answer.results.count == 1)
        let result = try #require(answer.results.first)
        #expect(result.report.trend?.direction == "increasing")
        let png = try #require(result.figureImage)
        let json = try #require(result.figureData)
        #expect(FileManager.default.fileExists(atPath: png))
        #expect(FileManager.default.fileExists(atPath: json))

        // Recomputing by ID yields identical report with exit 0.
        let again = try runCLI(lab, ["--result", result.id])
        #expect(again.exitCode == 0)
        let reloaded = try JSONDecoder().decode(CompareReport.self, from: Data(try #require(again.output).utf8))
        #expect(reloaded == result.report)
    }

    @Test("Growth-variable comparison aligns matching substrate and reports missing or mismatched entries in leftOut")
    func growthComparisonAndComparability() throws {
        let lab = AnalysisToolPublicationTests.Lab(world: try .make()); defer { lab.world.cleanup() }
        let store = LibraryStore()
        let root = lab.world.e.root
        let uidA = lab.world.e.s.uidA
        let sampleA = try #require(lab.world.e.service.activeSample(uidA, rootURL: root))
        let uidB = try addSample(batchID: "PN2", substrate: sampleA.substrateDisplay, root: root, store: store)
        let uidOtherSub = try addSample(batchID: "PN3", substrate: "STO(111)", root: root, store: store)
        let uidMissing = try addSample(batchID: "PN4", substrate: sampleA.substrateDisplay, root: root, store: store)

        try addGrowthTags(sampleUID: uidA, batchID: sampleA.batchId, fields: [.init("frontEnergy", "1.5")], root: root, store: store)
        try addGrowthTags(sampleUID: uidB, batchID: "PN2", fields: [.init("frontEnergy", "2.5")], root: root, store: store)
        try addGrowthTags(sampleUID: uidOtherSub, batchID: "PN3", fields: [.init("frontEnergy", "3.5")], root: root, store: store)

        _ = try lab.measure(0, factor: 1.0, salt: 10, temperature: "30")
        let csvB = ScreeningRunTests.thirdScaled(T.csv(salt: 11, temperature: "30"), by: 2.0)
        _ = try T().add(lab.world.e, device: "0deg", csv: csvB, temperature: "30", sampleUID: uidB)
        let csvSub = ScreeningRunTests.thirdScaled(T.csv(salt: 12, temperature: "30"), by: 3.0)
        _ = try T().add(lab.world.e, device: "0deg", csv: csvSub, temperature: "30", sampleUID: uidOtherSub)
        let csvMiss = ScreeningRunTests.thirdScaled(T.csv(salt: 13, temperature: "30"), by: 4.0)
        _ = try T().add(lab.world.e, device: "0deg", csv: csvMiss, temperature: "30", sampleUID: uidMissing)

        let ran = try runCLI(lab, [
            "--sample", "\(uidA),\(uidB),\(uidOtherSub),\(uidMissing)",
            "--by", "frontEnergy",
            "--harmonic", "3",
            "--library", root.path
        ])
        #expect(ran.exitCode == 0)
        let answer = try JSONDecoder().decode(CompareOfSamples.Answer.self, from: Data(try #require(ran.output).utf8))
        #expect(answer.results.count == 1)
        let res = try #require(answer.results.first)
        #expect(res.substrate == sampleA.substrateDisplay)
        #expect(res.report.groupSummaries.count == 2)
        #expect(res.report.trend?.direction == "increasing")
        // Mismatched substrate and missing growth parameter are both left out with explicit reasons.
        #expect(answer.leftOut.contains { $0.sampleUID == uidOtherSub && $0.reason.contains("fewer than 2 comparable") })
        #expect(answer.leftOut.contains { $0.sampleUID == uidMissing && $0.reason.contains("missing growth parameter") })
    }

    @Test("Standalone --in, --help, and invalid flags behave as specified")
    func standaloneAndHelp() throws {
        let lab = AnalysisToolPublicationTests.Lab(world: try .make()); defer { lab.world.cleanup() }
        let help = try runCLI(lab, ["--help"])
        #expect(help.exitCode == 0 && help.output == CompareTool.help)

        let inputFile = lab.world.scratch.appending(path: "compare-in.json")
        let input = CompareInput(
            variable: "oxygenPressure",
            variableUnit: "mTorr",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            groups: [
                .init(label: "10 mTorr", variableValue: 10, entries: [.init(sample: "A", value: 1.0)]),
                .init(label: "50 mTorr", variableValue: 50, entries: [.init(sample: "B", value: 3.0)])
            ]
        )
        try JSONEncoder().encode(input).write(to: inputFile)
        let standalone = try runCLI(lab, ["--in", inputFile.path])
        #expect(standalone.exitCode == 0)
        let report = try JSONDecoder().decode(CompareReport.self, from: Data(try #require(standalone.output).utf8))
        #expect(report.id.hasPrefix("cmp-") && report.trend?.direction == "increasing")

        #expect(throws: AppError.self) { try runCLI(lab, ["--in", inputFile.path, "--by", "temperature"]) }
        #expect(throws: AppError.self) { try runCLI(lab, ["--sample", "a"]) }
    }
}
