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
///   step `repeat`:  imports one more measurement into that Library: the 60° device of the harmonic batch Sample at 70 K again,
///                   now with nearly the 3ω loop of 0°. The 0° device is not repeated (`<dir>/repeat-dataset.txt` names the Dataset).
///   step `sweeps`:  another Library, with exactly the sweeps that `<dir>/spec.json` lists (`scripts/blind_test.py`, #678).
///
/// Every number is invented. Sample 15 has the opposite sign, Samples 18–20 were measured at 5 mA instead of 2 mA, Sample 9 has
/// no 0° device at 70 K, Sample 5 has a 60° device that recorded 3ω only, and Samples 2 and 12 have sweeps of 2001 rows.
/// One more Sample after those has 0°, 30° and 60° devices with a recorded 2ω Y, for the harmonic batch report.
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

    @Test("Build the synthetic Library (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "library", "SPINLAB_RESEARCH_E2E_DIR not set"))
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
            try store(csv, n, device: device, temperature: temperature, currentMA: currentMA, rows: (fields ?? T.fields).count, scale: scale)
        }

        func store(_ csv: Data, _ n: Int, device: String, temperature: Double, currentMA: Double, rows: Int, scale: Double) throws {
            fixture.datasets.append(try Self.store(
                csv, into: e, sample: fixture.samples[n - 1], index: fixture.datasets.count, device: device, temperature: temperature,
                currentMA: currentMA, rows: rows, scale: scale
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

        // The harmonic batch Sample. 60° is stored first, temperatures are measured ones, the two film orientations have
        // opposite 2ω Y, and the 3ω X of 60° is smaller than that of 0°. 30 K: the 60° device has a twice as large 1ω loop.
        // 70 K: every device passes. 80 K: 0° was swept twice. 90 K: there is no 0° device, and 30° recorded a constant 2ω Y.
        let batch = try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: "PN990")
        fixture.samples.append(.init(n: fixture.samples.count + 1, uid: try #require(batch.sampleUID), id: batch.id, name: batch.displayName))
        let batchNumber = fixture.samples.count
        for (nominal, devices) in [(30.0, ["60deg", "30deg", "0deg"]), (70, ["60deg", "30deg", "0deg"]), (80, ["60deg", "0deg", "0deg"]), (90, ["60deg", "30deg"])] {
            for (index, device) in devices.enumerated() {
                let measured = nominal + Double(index) * 0.02 - 0.01
                let csv = Self.batchCSV(
                    device: device, measured: measured, nominal: nominal, salt: fixture.datasets.count,
                    first: device == "60deg" && nominal == 30 ? 2 : 1, third: device == "60deg" ? 0.5 : 1
                )
                try store(csv, batchNumber, device: device, temperature: measured, currentMA: 2, rows: T.fields.count, scale: 1)
            }
        }

        let library = out.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: e.root, to: library)
        try Data("spinlab-isolated-test-root-v1".utf8).write(to: library.appending(path: ".spinlab-isolated-test-root"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(fixture).write(to: out.appending(path: "fixture.json"))
    }

    /// Imports and standardizes one file, as the Inbox does.
    static func store(
        _ csv: Data, into e: P2a.Env, sample: Fixture.Sample, index: Int, device: String, temperature: Double, currentMA: Double, rows: Int, scale: Double
    ) throws -> Fixture.Dataset {
        let (source, dataset) = try importFile(csv, into: e, sample: sample, index: index, device: device, temperature: temperature)
        return .init(
            n: sample.n, uid: sample.uid, device: device, temperatureK: temperature, currentMA: currentMA, rows: rows, scale: scale, sourceID: source,
            datasetID: try #require(dataset, "Sample \(sample.n) \(device) \(temperature) K was not standardized")
        )
    }

    /// The stored Source and its Dataset; none when the file cannot be read as a measurement.
    static func importFile(
        _ csv: Data, into e: P2a.Env, sample: Fixture.Sample, index: Int, device: String, temperature: Double
    ) throws -> (source: String, dataset: String?) {
        let name = "PPMS_20261029_\(100000 + index).csv"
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
        return (source, try P2a.standardize(e, source, name: name, adapter: DelimitedTextStandardizationAdapter()).datasetIDs.first)
    }

    /// One sweep of the harmonic batch Sample: `first` and `third` scale its 1ω and 3ω X loops.
    static func batchCSV(device: String, measured: Double, nominal: Double, salt: Int, first: Double, third: Double) -> Data {
        let y = device == "0deg" ? 1.0 : -1.0
        return rewrite(T.csv(salt: salt, temperature: String(Int(nominal)))) { cells in
            let sign = (cells["sr830_8_x_v"].flatMap(Double.init) ?? 0) > 0 ? 1.0 : -1.0
            cells["target_temperature_k"] = R.g(measured)
            cells["temperature_k"] = R.g(measured)
            cells["sr830_8_x_v"] = R.g((cells["sr830_8_x_v"].flatMap(Double.init) ?? 0) * first)
            cells["sr830_9_y_v"] = R.g(nominal == 90 && device == "30deg" ? 1e-7 : sign * y * 2e-7)
            cells["sr830_10_x_v"] = R.g((cells["sr830_10_x_v"].flatMap(Double.init) ?? 0) * third)
        }
    }

    /// The same CSV with some cells of every data row changed.
    static func rewrite(_ csv: Data, _ change: (inout [String: String]) -> Void) -> Data {
        let lines = String(decoding: csv, as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }
        let header = lines[0].components(separatedBy: ",")
        let rows = lines.dropFirst().map { line -> String in
            var cells = Dictionary(uniqueKeysWithValues: zip(header, line.components(separatedBy: ",")))
            change(&cells)
            return header.map { cells[$0] ?? "" }.joined(separator: ",")
        }
        return Data((([lines[0]] + rows).joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// The Library built before, open for writing with its measurement mappings; call the second value when done.
    static func open(_ library: URL) throws -> (service: LibraryAssetService, close: () -> Void) {
        let rules = FileManager.default.temporaryDirectory.appending(path: "SpinLab_e2e_rules_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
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
        service.writeLease = lease
        return (service, {
            lease.release()
            try? FileManager.default.removeItem(at: lockDirectory)
            try? FileManager.default.removeItem(at: rules)
        })
    }

    /// The sweeps of the blind test: the script gives every recorded column, this file format and the import are SpinLab's.
    struct SweepSpec: Decodable {
        struct Sweep: Decodable {
            var key: String; var sample: String; var device: String; var temperatureK: Double; var currentMA: Double
            var fieldsOe: [Double]
            /// Recorded values by column name, one per row.
            var columns: [String: [Double]]
            /// The lock-ins that recorded ("8" 1ω, "9" 2ω, "10" 3ω).
            var instruments: [String]
            /// The rows from this one on are cut off in the middle of a line: a file that cannot be read.
            var cutAtRow: Int?
        }
        var sweeps: [Sweep]
    }

    @Test("Build a Library from a list of sweeps (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "sweeps", "SPINLAB_RESEARCH_E2E_DIR not set"))
    func buildSweeps() throws {
        let out = try #require(Self.directory)
        let spec = try JSONDecoder().decode(SweepSpec.self, from: Data(contentsOf: out.appending(path: "spec.json")))
        let e = try R.env(); defer { P2a.cleanup(e) }
        var samples: [String: Fixture.Sample] = [:]
        var index: [String: [String: String]] = [:]
        for (number, sweep) in spec.sweeps.enumerated() {
            if samples[sweep.sample] == nil {
                let made = try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: sweep.sample)
                samples[sweep.sample] = .init(n: samples.count + 1, uid: try #require(made.sampleUID), id: made.id, name: made.displayName)
            }
            let sample = try #require(samples[sweep.sample])
            let nominal = String(Int(sweep.temperatureK))
            var row = 0
            let table = Self.rewrite(T.csv(instruments: Set(sweep.instruments), salt: number, temperature: nominal, current: sweep.currentMA, fields: sweep.fieldsOe)) { cells in
                for (column, values) in sweep.columns where cells[column] != nil { cells[column] = R.g(values[row]) }
                row += 1
            }
            var bytes = table
            if let cut = sweep.cutAtRow {
                let lines = String(decoding: table, as: UTF8.self).components(separatedBy: "\r\n")
                bytes = Data((lines.prefix(cut + 1) + [String(lines[cut + 1].prefix(40))]).joined(separator: "\r\n").utf8)
            }
            let (source, dataset) = try Self.importFile(bytes, into: e, sample: sample, index: number, device: sweep.device, temperature: sweep.temperatureK)
            #expect((dataset == nil) == (sweep.cutAtRow != nil), "\(sweep.key)")
            var entry = ["sampleUID": sample.uid, "sample": sample.name, "sourceID": source]
            entry["datasetID"] = dataset
            index[sweep.key] = entry
        }
        let library = out.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: e.root, to: library)
        try Data("spinlab-isolated-test-root-v1".utf8).write(to: library.appending(path: ".spinlab-isolated-test-root"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: out.appending(path: "index.json"))
    }

    @Test("Import one repeated sweep into that Library (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "repeat", "SPINLAB_RESEARCH_E2E_DIR not set"))
    func repeatOneDevice() throws {
        let out = try #require(Self.directory)
        let library = out.appending(path: "library", directoryHint: .isDirectory)
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: out.appending(path: "fixture.json")))
        let sample = try #require(fixture.samples.last)
        let (service, close) = try Self.open(library)
        defer { close() }
        let record = try #require(service.activeSample(sample.uid, rootURL: library))
        let e = P2a.Env(s: .init(root: library, store: LibraryStore(), service: service, sampleA: record, sampleB: record), rules: library)
        let index = fixture.datasets.count
        let csv = Self.batchCSV(device: "60deg", measured: 69.99, nominal: 70, salt: index, first: 1, third: 0.975)
        let added = try Self.store(csv, into: e, sample: sample, index: index, device: "60deg", temperature: 69.99, currentMA: 2, rows: T.fields.count, scale: 1)
        try Data(added.datasetID.utf8).write(to: out.appending(path: "repeat-dataset.txt"))
    }

    @Test("Correct one Dataset of that Library (opt-in via SPINLAB_RESEARCH_E2E_DIR)", .enabled(if: directory != nil && step == "revise", "SPINLAB_RESEARCH_E2E_DIR not set"))
    func reviseDataset() throws {
        let out = try #require(Self.directory)
        let library = out.appending(path: "library", directoryHint: .isDirectory)
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: out.appending(path: "fixture.json")))
        let target = try #require(fixture.datasets.first { $0.n == 4 && $0.device == "30deg" && $0.temperatureK == 30 })

        let (service, close) = try Self.open(library)
        defer { close() }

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
