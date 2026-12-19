import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// The synthetic Library of the end-to-end acceptance of #666 (`scripts/research_e2e.py`). It is not a test of its own: it is
/// opt-in through `SPINLAB_RESEARCH_E2E_DIR` and does what a person does in SpinLab before an agent is asked anything, through
/// the same Library code (create Samples, import measurement files, standardize them).
///
///   step `library`: 20 Samples, each with 3ω field sweeps of a 0° and a 30° device at 30 K and 70 K (1ω, 2ω and 3ω in one
///                   file), written to `<dir>/library` with `<dir>/fixture.json` naming every Sample and Dataset.
///   step `revise`:  corrects one Dataset's condition in that Library (the Library's own correction, revision 2), which is what
///                   "a Dataset revised later" means.
///
/// Every number is invented. Sample 15 has the opposite sign, Samples 18–20 were measured at 5 mA instead of 2 mA, Sample 9 has
/// no 0° device at 70 K, Sample 5 has a 60° device that recorded 3ω only, and Samples 2 and 12 have sweeps of 2001 rows.
@Suite("Research end-to-end fixture", .rulesGlobalState)
struct ResearchEndToEndFixtureTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    struct Fixture: Codable {
        struct Sample: Codable { var n: Int; var uid: String; var id: String; var name: String }
        struct Dataset: Codable {
            var n: Int; var uid: String; var device: String; var temperatureK: Double; var currentMA: Double
            var rows: Int; var scale: Double; var sourceID: String; var datasetID: String
        }
        var samples: [Sample] = []
        var datasets: [Dataset] = []
    }

    static var directory: URL? {
        ProcessInfo.processInfo.environment["SPINLAB_RESEARCH_E2E_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Samples in the Library (20 for the acceptance run; more to time a large batch).
    static let sampleCount = ProcessInfo.processInfo.environment["SPINLAB_RESEARCH_E2E_SAMPLES"].flatMap(Int.init).map { max($0, 20) } ?? 20

    static let step = ProcessInfo.processInfo.environment["SPINLAB_RESEARCH_E2E_STEP"] ?? "library"

    @Test("Build the synthetic Library (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "library"))
    func buildLibrary() throws {
        let out = try #require(Self.directory)
        let e = try R.env(); defer { P2a.cleanup(e) }
        var fixture = Fixture()
        var samples = [e.s.sampleA, e.s.sampleB]
        for n in 3...Self.sampleCount { samples.append(try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: String(format: "PN9%02d", n))) }
        for (index, sample) in samples.enumerated() {
            fixture.samples.append(.init(n: index + 1, uid: try #require(sample.sampleUID), id: sample.id, name: sample.displayName))
        }

        func add(_ n: Int, device: String, temperature: Double, harmonics3Only: Bool = false) throws {
            let sample = fixture.samples[n - 1]
            let long = n == 2 || n == 12
            let fields = long ? R.fieldsOe(steps: 1000) : nil
            let currentMA = n >= 18 ? 5.0 : 2.0
            let scale = (n == 15 ? -1.0 : 1.0) * (temperature > 50 ? 0.8 : 1.0)
            // The 0° device is a different film orientation: a larger loop, a lower and unequal switching field and some
            // ripple, so that the two curves can be told apart in a figure. The 30° loops keep the hand-computed shape.
            let reference = device == "0deg"
            let shape = (scale: reference ? scale * 1.5 : scale, hc: reference ? 1200.0 : 2000.0, down: reference ? 1.3 : 1.0, noise: reference ? 0.015 : 0.0)
            // Sample 3 records the two devices with different constant offsets, so its raw overlay needs a shift to be read.
            let offset = n == 3 ? (reference ? 45.0 : -45.0) : 0.0
            let csv = harmonics3Only
                ? T.csv(harmonics: ["3", "3", "3"], instruments: ["10"], salt: fixture.datasets.count, temperature: String(Int(temperature)), current: currentMA, fields: fields,
                        scale: shape.scale, offset: offset, hcOe: shape.hc, hcDownFactor: shape.down, noise: shape.noise)
                : T.csv(salt: fixture.datasets.count, temperature: String(Int(temperature)), current: currentMA, fields: fields,
                        scale: shape.scale, offset: offset, hcOe: shape.hc, hcDownFactor: shape.down, noise: shape.noise)
            let name = "PPMS_20261029_\(100000 + fixture.datasets.count).csv"
            let file = try WP1SourceIngestTests.writeFile(csv, name: name)
            let source = try e.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: file, targetSampleUID: sample.uid, operationID: UUID().uuidString,
                    context: SourceContextInput(
                        workflowID: "3w", workflowOrigin: .manual,
                        conditions: R.conditions(device: device, temperature: String(Int(temperature)), current: nil)
                    ),
                    effectiveChannels: nil
                ), rootURL: e.root
            ).sourceID
            let result = try P2a.standardize(e, source, name: name, adapter: DelimitedTextStandardizationAdapter())
            fixture.datasets.append(.init(
                n: n, uid: sample.uid, device: device, temperatureK: temperature, currentMA: currentMA, rows: (fields ?? T.fields).count,
                scale: scale, sourceID: source, datasetID: try #require(result.datasetIDs.first, "Sample \(n) \(device) \(temperature) K was not standardized")
            ))
        }
        for n in 1...Self.sampleCount {
            for temperature in [30.0, 70.0] {
                // Sample 20 has only its 0° device: nothing to compare it with, but it must not vanish from the coverage.
                for device in ["0deg", "30deg"] where !(n == 9 && temperature == 70 && device == "0deg") && !(n == 20 && device == "30deg") {
                    try add(n, device: device, temperature: temperature)
                }
            }
        }
        try add(5, device: "60deg", temperature: 30, harmonics3Only: true)

        let library = out.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: e.root, to: library)
        try Data("spinlab-isolated-test-root-v1".utf8).write(to: library.appending(path: ".spinlab-isolated-test-root"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(fixture).write(to: out.appending(path: "fixture.json"))
    }

    @Test("Correct one Dataset of that Library (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "revise"))
    func reviseDataset() throws {
        let out = try #require(Self.directory)
        let library = out.appending(path: "library", directoryHint: .isDirectory)
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: out.appending(path: "fixture.json")))
        let target = try #require(fixture.datasets.first { $0.n == 4 && $0.device == "30deg" && $0.temperatureK == 30 })

        let rules = FileManager.default.temporaryDirectory.appending(path: "SpinLab_e2e_rules_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rules) }
        try Data(RTFixtures.defaultBookText().utf8).write(to: rules.appending(path: MeasurementMappingBook.fileName))
        let store = LibraryStore()
        let service = LibraryAssetService(libraryStore: store)
        service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: ["3w"],
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: rules) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        let lockDirectory = FileManager.default.temporaryDirectory.appending(path: "SpinLab_e2e_lease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDirectory)
        #expect(lease.acquire(rootURL: library) == .writable)
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDirectory) }
        service.writeLease = lease

        let state = try service.datasetCorrectionState(sourceID: target.sourceID, rootURL: library)
        // The Library offers the mapping profiles of the enabled workflows; the one that reads this file is the one that applies.
        var receipt: DatasetCorrectionReceipt?
        var refusals: [String] = []
        for profile in state.profiles where receipt == nil {
            let request = DatasetCorrectionRequest(
                sourceID: target.sourceID, datasetID: target.datasetID, sampleUID: target.uid, expectedRevision: state.revision,
                expectedContextDigest: state.contextDigest, conditions: ["frequency": "317.3"], profileID: profile.id, profileHash: profile.contentHash
            )
            do {
                receipt = try service.correctSourceAndReviseDataset(
                    request, adapter: DelimitedTextStandardizationAdapter(), operationID: "e2e-revise-\(profile.id)-\(target.datasetID)", rootURL: library
                )
            } catch { refusals.append("\(profile.id): \(error)") }
        }
        let done = try #require(receipt, "no profile could correct the Dataset: \(refusals)")
        #expect(done.revision == state.revision + 1)
        try Data(target.datasetID.utf8).write(to: out.appending(path: "revised-dataset.txt"))
    }
}
