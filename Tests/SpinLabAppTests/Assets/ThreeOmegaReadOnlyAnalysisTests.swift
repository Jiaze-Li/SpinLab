import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #646: the read-only 3ω analysis of an explicit selection. Synthetic data only.
///
/// Hand computation (THREE_OMEGA_PHYSICS.md §3): square loops with zero-field intercepts of the saturated
/// states, I_rms = 2 mA.
///   1ω: +8 / −4 mV → V = 6 mV → R = 3 Ω
///   2ω: +3 / −1 μV → V = 2 μV → R = 1 mΩ
///   3ω: +6 / −2 μV → V = 4 μV → R = 2 mΩ
@Suite("3ω read-only analysis", .rulesGlobalState)
struct ThreeOmegaReadOnlyAnalysisTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias A = ThreeOmegaReadOnlyAnalysis

    /// +1 T → −1 T → +1 T in 0.1 T steps, in oersted.
    static let fields: [Double] = (0...20).map { 10000 - 1000 * Double($0) } + (1...20).map { -10000 + 1000 * Double($0) }

    static func loop(_ row: Int, _ high: Double, _ low: Double) -> Double {
        let h = fields[row]
        let up = row <= 20 ? h > -2000 : h > 2000
        return up ? high : low
    }

    /// The shared synthetic CSV with its signal columns replaced by the hand-computed loops.
    static func csv(harmonics: [String] = ["1", "2", "3"], instruments: Set<String> = ["8", "9", "10"], salt: Int = 0,
                    extraColumn: String? = nil, temperature: String = "30", current: Double = 2.0, fields: [Double]? = nil,
                    scale: Double = 1, slope: Double = 0, offset: Double = 0, hcOe2: Double = 2000,
                    hcOe: Double = 2000, hcDownFactor: Double = 1, noise: Double = 0) -> Data {
        let fields = fields ?? Self.fields
        let turn = (fields.count - 1) / 2   // the sweep turns here: down to it, up after it (20 for the default 41 points)
        let lines = String(decoding: R.csv(fields, harmonics: harmonics, temperature: temperature, instruments: instruments), as: UTF8.self)
            .components(separatedBy: "\r\n").filter { !$0.isEmpty }
        let header = lines[0].components(separatedBy: ",")
        let out = lines.enumerated().map { index, line -> String in
            guard index > 0 else { return line + (extraColumn.map { "," + $0 } ?? "") }
            var cells = line.components(separatedBy: ",")
            let row = index - 1
            // `scale` stretches the loops, `slope` adds a linear background (a fraction of the loop's height at 1 T)
            // and `offset` a constant: a device that differs from the hand-computed one, with something to remove.
            // `hcOe` is the switching field of the up branch and `hcDownFactor` stretches it for the down branch (a loop
            // whose branches are not mirror images); `noise` adds a repeatable ripple of that fraction of the loop height.
            func shaped(_ high: Double, _ low: Double, hc: Double? = nil) -> Double {
                let height = (high - low) * scale
                let hc = hc ?? hcOe
                let up = row <= turn ? fields[row] > -hc * hcDownFactor : fields[row] > hc
                let ripple = noise * height * sin(Double(row * 7919 + salt * 131))
                return (up ? high : low) * scale + height * (slope * fields[row] / 10000 + offset) + ripple
            }
            for (column, value) in [
                ("6221_current_rms_ma", current), ("sr830_8_x_v", shaped(8e-3, -4e-3)),
                (R.signalColumn("9", harmonic: harmonics[1]), shaped(3e-6, -1e-6, hc: hcOe2)), ("sr830_10_x_v", shaped(6e-6, -2e-6)),
                ("elapsed_s", Double(salt)),   // different bytes for a repeated sweep
            ] {
                if let at = header.firstIndex(of: column) { cells[at] = R.g(value) }
            }
            return cells.joined(separator: ",") + (extraColumn == nil ? "" : ",0.25")
        }
        return Data((out.joined(separator: "\r\n") + "\r\n").utf8)
    }

    func add(_ e: P2a.Env, device: String, csv: Data, temperature: String = "30", sampleUID: String? = nil) throws -> (source: String, dataset: String) {
        let resolved = try R.dataset(e, csv: csv, conditions: R.conditions(device: device, temperature: temperature, current: nil), sampleUID: sampleUID)
        return (resolved.identity.sourceID, resolved.identity.datasetID)
    }

    /// Every Library file with its bytes; SQLite's transient side files are left out.
    func snapshot(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in walker where !url.path.hasSuffix("-wal") && !url.path.hasSuffix("-shm") {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files[url.path] = try Data(contentsOf: url) }
        }
        return files
    }

    func cli(_ words: [String], library: URL) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        return try InboxAgentCommandLine.run(
            command: "analyze", arguments: ["SpinLab", "--inbox-agent", "analyze"] + words + ["--library", library.path],
            environment: environment
        )
    }

    func analyze(_ e: P2a.Env, datasets: [String] = [], sources: [String] = [], samples: [String] = []) throws -> A.Report {
        try A.run(selection: .init(datasetIDs: datasets, sourceIDs: sources, sampleUIDs: samples), rootURL: e.root, service: e.service)
    }

    func close(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) <= 1e-9 * abs(b) + 1e-15 } ?? false }

    @Test("123w, 3ω-only, an unknown column and a repeated sweep: hand-computed values per harmonic, comparisons, no write")
    func handComputedBatch() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try add(e, device: "0deg", csv: Self.csv())
        let repeated = try add(e, device: "0deg", csv: Self.csv(salt: 1))
        let b = try add(e, device: "30deg", csv: Self.csv(extraColumn: "range_wait_s"))
        let only3 = try add(e, device: "60deg", csv: Self.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        let lvm3w = try R.dataset(e, lvm: R.lvm(Self.fields), conditions: R.conditions(device: "90deg", temperature: "30", current: nil))
        let before = try snapshot(e.root)

        let report = try analyze(e, samples: [e.s.uidA])
        #expect(report.state == "done", "\(report.inputs)")
        #expect(report.counts == .init(selected: 5, analyzed: 5, excluded: 0, failed: 0))
        let first = try #require(report.inputs.first { $0.datasetID == a.dataset })
        #expect(first.declaredHarmonics == [1, 2, 3] && first.analyzedHarmonics == [2, 3])
        #expect(first.sourceID == a.source && first.device == "0deg" && first.deviceAngleDeg == 0)
        #expect(Set(first.channels.filter { $0.component == "X" }.map { "\($0.harmonic):\($0.column ?? "")" })
            == ["1:sr830_8_x_v", "2:sr830_9_x_v", "3:sr830_10_x_v"])
        #expect(Set(first.channels.filter { $0.component == "Y" }.map(\.harmonic)) == [1, 2, 3])
        #expect(!report.inputs.flatMap(\.channels).contains { $0.column == "range_wait_s" })
        let lvmInput = try #require(report.inputs.first { $0.datasetID == lvm3w.identity.datasetID })
        #expect(lvmInput.declaredHarmonics == [1, 3] && lvmInput.analyzedHarmonics == [3])
        #expect(lvmInput.device == "90deg" && lvmInput.deviceAngleDeg == 90)
        #expect(report.units.temperature == "K" && report.units.current == "A rms" && report.units.frequency == "Hz")
        #expect(report.methods.fallback == "none" && report.scaling.state == "notComputed")

        for sweep in report.sweeps where sweep.datasetID != lvm3w.identity.datasetID {
            #expect(close(sweep.currentRmsA, 2e-3) && close(sweep.frequencyHz, 317.3) && abs(sweep.temperatureK - 30) < 0.02)
            #expect(sweep.fieldMinT == -1 && sweep.fieldMaxT == 1)
            #expect(close(sweep.raheHFEOhm, sweep.harmonic == 2 ? 1e-3 : 2e-3), "\(sweep)")
            #expect(close(sweep.vAHEHFEVolt, sweep.harmonic == 2 ? 2e-6 : 4e-6))
            if sweep.datasetID == only3.dataset {
                #expect(sweep.rahe1omegaHFEOhm == nil && sweep.unavailable.contains("1ω HFE"))
            } else {
                #expect(close(sweep.rahe1omegaHFEOhm, 3), "\(sweep)")
            }
        }
        // 3w LVM matches existing V2 ThreeOmegaStandardReader + ThreeOmegaFitUseCase computation.
        let lvmSweep = try #require(report.sweeps.first { $0.datasetID == lvm3w.identity.datasetID })
        let (expectedLVM, _) = try R.v2Result(lvm3w, harmonic: 3)
        #expect(close(lvmSweep.raheHFEOhm, expectedLVM.rahe(harmonic: 3, method: .highField) ?? .nan))
        #expect(close(lvmSweep.raheWAOhm, expectedLVM.rahe(harmonic: 3, method: .window) ?? .nan))
        #expect(close(lvmSweep.rahe1omegaHFEOhm, expectedLVM.rahe1omega ?? .nan))
        #expect(report.sweeps.count == 8)   // 2ω + 3ω for three 123w files, 3ω for the 3ω-only file, 3ω for the 3w LVM file

        func comparison(_ n: Int, _ extraction: String) throws -> A.Comparison {
            try #require(report.comparisons.first { $0.harmonic == n && $0.extraction == extraction })
        }
        let third = try comparison(3, "HFE")
        #expect(third.complete && third.noComparisonReason == nil && third.comparableGroups.count == 1)
        #expect(Set(third.comparableGroups[0].points.map(\.datasetID)) == [a.dataset, repeated.dataset, b.dataset, only3.dataset])
        #expect(third.comparableGroups[0].points.allSatisfy { close($0.valueOhm, 2e-3) })
        #expect(try comparison(2, "WA").comparableGroups[0].points.count == 3)
        // The 1ω control takes each Dataset once; the 3ω-only file has none.
        #expect(try comparison(1, "HFE").comparableGroups[0].points.count == 3)

        #expect(try snapshot(e.root) == before)
        #expect(try e.service.listPlots(rootURL: e.root).isEmpty)
    }

    @Test("Ambiguous, unreadable, unstandardized and unknown selections are counted, never guessed or called unmeasured")
    func failuresReconcile() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let good = try add(e, device: "0deg", csv: Self.csv())
        let ambiguous = try add(e, device: "30deg", csv: Self.csv(harmonics: ["1", "3", "3"]))
        let broken = try add(e, device: "60deg", csv: Self.csv(salt: 2))
        let firstOnly = try add(e, device: "90deg", csv: Self.csv(harmonics: ["1", "1", "1"], instruments: ["8"]))
        let file = try WP1SourceIngestTests.writeFile(Self.csv(salt: 3), name: "PPMS_20261029_140000.csv")
        let sourceOnly = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: R.conditions()),
                effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
        let badColFile = try WP1SourceIngestTests.writeFile(Self.csv(salt: 4, extraColumn: "mystery_signal"), name: "PPMS_20261029_140500.csv")
        let badColSource = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: badColFile, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: R.conditions()),
                effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
        _ = try R.P.standardize(e, badColSource, name: "PPMS_20261029_140500.csv", adapter: DelimitedTextStandardizationAdapter())
        let record = try #require(try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == broken.dataset })
        for stored in record.files { try Data("not a dataset".utf8).write(to: e.root.appending(path: record.storageRelPath + "/" + stored.name)) }
        let before = try snapshot(e.root)

        let report = try analyze(
            e, datasets: [good.dataset, ambiguous.dataset, broken.dataset, firstOnly.dataset, "no-such-dataset"], sources: [sourceOnly, badColSource, good.source]
        )
        #expect(report.state == "partial")
        #expect(report.counts == .init(selected: 7, analyzed: 1, excluded: 2, failed: 4), "\(report.inputs)")
        func input(_ id: String) throws -> A.Input { try #require(report.inputs.first { $0.datasetID == id }) }
        #expect(try input(ambiguous.dataset).status == "failed")
        #expect(try input(ambiguous.dataset).reasons.joined().contains("two lock-ins record 3ω"))
        #expect(try input(broken.dataset).status == "failed" && !input(broken.dataset).reasons.isEmpty)
        #expect(try input(firstOnly.dataset).status == "excluded")
        #expect(try input("no-such-dataset").status == "failed")
        #expect(report.inputs.first { $0.sourceID == sourceOnly }?.status == "excluded")
        let badColInput = try #require(report.inputs.first { $0.sourceID == badColSource })
        #expect(badColInput.status == "failed" && badColInput.reasons.joined().contains("the file has columns the mapping does not know"))
        // One device left: nothing to compare, and the comparison says it is missing inputs.
        #expect(report.comparisons.allSatisfy { !$0.complete && $0.comparableGroups.isEmpty && $0.noComparisonReason != nil })
        #expect(try snapshot(e.root) == before)
    }

    @Test("Too few high-field points: HFE is unavailable and WA does not stand in")
    func noFallback() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let coarse = [10000.0, 5000, 0, -5000, -10000, -5000, 0, 5000, 10000]
        let a = try add(e, device: "0deg", csv: R.csv(coarse, temperature: "30"))
        let report = try analyze(e, datasets: [a.dataset])
        let third = try #require(report.sweeps.first { $0.harmonic == 3 })
        #expect(third.raheHFEOhm == nil && third.vAHEHFEVolt == nil && third.raheWAOhm != nil)
        #expect(third.unavailable.contains("3ω HFE"))
        let hfe = try #require(report.comparisons.first { $0.harmonic == 3 && $0.extraction == "HFE" })
        #expect(hfe.comparableGroups.isEmpty && !hfe.missingFits.isEmpty && hfe.noComparisonReason != nil)
    }

    @Test("A large Library is listed on a page, with what a topic has not seen; a broad question names how many there are")
    func listOfManyDatasets() throws {
        let rows = (0..<770).map { n in
            A.ListedDataset(
                datasetID: "ds_\(n)", sourceID: "src_\(n)", sampleUID: "smp_\(n / 8)", sample: "PN\(100 + n / 8)", batchID: "PN\(100 + n / 40)", substrate: "STO (111)",
                fileName: "PPMS_\(n).csv", measuredAt: String(format: "2026-%02d-10T00:00:00Z", 1 + n / 80), conditions: ["temperature": n % 2 == 0 ? "30 K" : "70 K", "current": "2 mA"]
            )
        }
        let listing = A.Listing(datasets: rows, sourcesWithoutDataset: [], otherDatasets: 0, otherByType: [:])
        let new = ThreeOmegaListingDigest.NewToTopic(topicID: "top_1", latestUpdateID: "upd_1", known: Set(rows.dropLast(3).map(\.datasetID)), listing: listing)
        let digest = ThreeOmegaListingDigest(listing, newToTopic: new, more: "")
        let (short, long) = (try ScreeningRun.encode(digest).count, try ScreeningRun.encode(listing).count)
        #expect(digest.datasets == 770 && digest.samples == 97 && digest.batches.count == 20 && short * 20 < long, "\(short) of \(long) bytes")
        #expect(digest.batches[0].hasPrefix("PN118 |") && digest.batches[0].hasSuffix("| measured 2026-10-10 | 30, 70 K"), "the newest measurement first: \(digest.batches)")
        #expect(digest.newToTopic?.datasets == 3 && digest.newToTopic?.samples == ["PN196: 2 (ds_768, ds_769)", "PN195: 1 (ds_767)"].sorted(), "\(String(describing: digest.newToTopic))")
        let many = ThreeOmegaListedRows(rows.map { .init(datasetID: $0.datasetID, sample: $0.sample, sampleUID: $0.sampleUID, fileName: $0.fileName, conditions: $0.conditions) }, sources: [])
        #expect(many.found == 770 && many.datasets.count == ThreeOmegaListedRows.limit && many.more != nil)
    }

    @Test("The command lists, analyses only what is named, and reports a Library it cannot read as an error, not as empty")
    func commandLine() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try add(e, device: "0deg", csv: Self.csv())
        let before = try snapshot(e.root)

        // The whole Library is one line for each Batch; every Dataset stands in the file.
        let file = FileManager.default.temporaryDirectory.appending(path: "list-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let listed = try cli(["list", "--out", file.path], library: e.root)
        let digest = try JSONDecoder().decode(ThreeOmegaListingDigest.self, from: Data(try #require(listed.output).utf8))
        #expect(listed.exitCode == 0 && digest.datasets == 1 && digest.samples == 1 && digest.batches.count == 1 && digest.batches[0].contains("1 Datasets") && digest.batches[0].contains("30 K"), "\(digest)")
        #expect(listed.output?.contains(a.dataset) == false)
        let whole = try JSONDecoder().decode(A.Listing.self, from: Data(contentsOf: file))
        #expect(whole == (try A.list(rootURL: e.root, service: e.service)) && whole.datasets.map(\.datasetID) == [a.dataset])
        // A few of them are asked for by Sample, Batch, temperature and harmonic.
        func rows(_ words: [String]) throws -> ThreeOmegaListedRows {
            try JSONDecoder().decode(ThreeOmegaListedRows.self, from: Data(try #require(cli(["list"] + words, library: e.root).output).utf8))
        }
        let one = try rows(["--sample", whole.datasets[0].sample.lowercased(), "--temperature", "30", "--harmonic", "3"])
        #expect(one.found == 1 && one.datasets.map(\.datasetID) == [a.dataset] && one.datasets[0].harmonics == [1, 2, 3], "\(one)")
        #expect(try rows(["--sample", whole.datasets[0].batchID]).found == 1)
        #expect(try rows(["--temperature", "70"]).found == 0 && rows(["--sample", "PN999"]).found == 0 && rows(["--temperature", "30", "--harmonic", "5"]).found == 0)
        #expect(throws: (any Error).self, "every Dataset would be read") { try cli(["list", "--harmonic", "3"], library: e.root) }
        #expect(throws: (any Error).self) { try cli(["list", "--temperature", "warm"], library: e.root) }
        #expect(throws: (any Error).self) { try cli(["list", "--topic", "top_nope"], library: e.root) }
        let ran = try cli(["run", "--dataset", a.dataset], library: e.root)
        #expect(ran.exitCode == 0)
        let report = try JSONDecoder().decode(A.Report.self, from: Data(try #require(ran.output).utf8))
        #expect(report.schema == A.schemaName && report.sweeps.count == 2 && report.scaling.state == "notComputed")
        #expect(throws: (any Error).self) { try cli(["run"], library: e.root) }
        #expect(throws: (any Error).self) { try cli(["run", "--dataset", a.dataset, "--out", e.root.path + "/out.json"], library: e.root) }
        #expect(try snapshot(e.root) == before)

        for name in try FileManager.default.subpathsOfDirectory(atPath: e.root.path) where name.contains(".sqlite") {
            try Data("not a database".utf8).write(to: e.root.appending(path: name))
        }
        #expect(throws: (any Error).self) { try cli(["list"], library: e.root) }
    }
}
