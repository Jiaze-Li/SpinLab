import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #604: drawing the raw-value plots of a stored Library: what is drawn, what is left alone, what is never touched.
@Suite("Raw plot run", .isolatedWriteLease)
struct RawPlotRunTests {
    typealias R = P5bThreeOmegaStandardReadTests

    private func cli(_ words: [String], _ e: P2a.Env) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.lease = .shared
        return try InboxAgentCommandLine.run(
            command: "raw-plots", arguments: ["SpinLab", "--inbox-agent", "raw-plots"] + words + ["--library", e.root.path], environment: environment
        )
    }

    private func report(_ words: [String], _ e: P2a.Env) throws -> RawPlotRun.Report {
        try JSONDecoder().decode(RawPlotRun.Report.self, from: Data(try #require(try cli(words, e).output).utf8))
    }

    private func snapshot(_ root: URL) throws -> [String: Data] {
        try ThreeOmegaReadOnlyAnalysisTests().snapshot(root).filter { !$0.key.contains("/\(RawPlotStore.folderPath)/") }
    }

    @Test("A Dataset and a stored-only file are both drawn; the stored files and the registration stay as they were")
    func drawsBoth() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let dataset = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions())
        let declined = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        _ = try? P2a.standardize(e, declined, name: "SL1_0deg_3w_10K.lvm", adapter: ZurichLVMStandardizationAdapter())
        let before = try snapshot(e.root)

        let first = try report(["draw", "--all"], e)
        #expect(first.state == "done" && first.sources == 2 && first.drawn == 2 && first.plotsToReview == 0 && first.failed.isEmpty && first.withoutPlot.isEmpty)
        #expect(try snapshot(e.root) == before)

        let store = RawPlotStore(rootURL: e.root)
        let standard = try #require(try store.record(sampleUID: e.s.uidA, sourceID: dataset.identity.sourceID))
        #expect(standard.plots.count == 6 && Set(standard.plots.compactMap(\.harmonic)) == [1, 2, 3])
        #expect(standard.inputs == [.init(datasetID: dataset.identity.datasetID, revision: 1)] && standard.method == "3w")
        #expect(standard.plots.allSatisfy { $0.segments == 1 && $0.points == R.fieldsOe().count && $0.review.isEmpty })
        let stored = try #require(try store.record(sampleUID: e.s.uidA, sourceID: declined))
        #expect(stored.inputs.isEmpty && stored.plots.count == 4)
        #expect(stored.plots.allSatisfy { $0.review.isEmpty })

        let again = try report(["draw", "--all"], e)
        #expect(again.drawn == 0 && again.unchanged == 2 && again.plots == first.plots)

        let picture = e.root.appending(path: "\(RawPlotStore.imagesPath)/\(e.s.uidA)/\(declined)/\(stored.plots[0].image)")
        try FileManager.default.removeItem(at: picture)
        #expect(try report(["draw", "--source", declined], e).drawn == 1)
        #expect(FileManager.default.fileExists(atPath: picture.path))
        let record = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(declined).json")
        try Data("{".utf8).write(to: record)
        #expect(try report(["draw", "--source", declined], e).drawn == 1, "a damaged record is drawn again")
        #expect(try cli(["list"], e).output?.contains(declined) == true)
    }

    @Test("Swapped or malformed curve files and mismatched records are detected and redrawn (#959, #960)")
    func redrawsMismatchedOrCorruptCurvesAndRecords() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let sourceA = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        let sourceB = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        _ = try report(["draw", "--all"], e)

        let store = RawPlotStore(rootURL: e.root)
        let recordA = try #require(try store.record(sampleUID: e.s.uidA, sourceID: sourceA))
        let curvesAURL = e.root.appending(path: "\(RawPlotStore.curvesPath)/\(e.s.uidA)/\(sourceA).json")
        let curvesBURL = e.root.appending(path: "\(RawPlotStore.curvesPath)/\(e.s.uidA)/\(sourceB).json")
        let originalCurvesAData = try Data(contentsOf: curvesAURL)

        // 1. Curves file replaced with another Source's file (valid schema, wrong sourceID).
        try Data(contentsOf: curvesBURL).write(to: curvesAURL)
        #expect(try store.hasAllFiles(recordA) == false)
        #expect(try report(["draw", "--source", sourceA], e).drawn == 1)
        let restoredA = try JSONDecoder().decode(RawPlotCurves.self, from: Data(contentsOf: curvesAURL))
        #expect(restoredA.sourceID == sourceA && restoredA.sampleUID == e.s.uidA)
        #expect(try Data(contentsOf: curvesAURL) == originalCurvesAData)

        // 2. Curves file with malformed curve entry (missing "y").
        var json = try #require(try JSONSerialization.jsonObject(with: originalCurvesAData) as? [String: Any])
        var curves = try #require(json["curves"] as? [[String: Any]])
        curves[0].removeValue(forKey: "y")
        json["curves"] = curves
        try JSONSerialization.data(withJSONObject: json).write(to: curvesAURL)
        #expect(try store.hasAllFiles(recordA) == false)
        #expect(try report(["draw", "--source", sourceA], e).drawn == 1)
        #expect(try store.hasAllFiles(recordA) == true)

        // 3. Corrupt JSON curves file.
        try Data("{".utf8).write(to: curvesAURL)
        #expect(try store.hasAllFiles(recordA) == false)
        #expect(try report(["draw", "--source", sourceA], e).drawn == 1)
        #expect(try store.hasAllFiles(recordA) == true)

        // 4. Index record replaced with mismatched sourceID.
        let recordAURL = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(sourceA).json")
        var recordJSON = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: recordAURL)) as? [String: Any])
        recordJSON["sourceID"] = sourceB
        try JSONSerialization.data(withJSONObject: recordJSON).write(to: recordAURL)
        #expect(try store.record(sampleUID: e.s.uidA, sourceID: sourceA) == nil)
        #expect(try report(["draw", "--source", sourceA], e).drawn == 1)
        #expect(try store.record(sampleUID: e.s.uidA, sourceID: sourceA)?.sourceID == sourceA)
    }

    @Test("The number table has one row per recorded loop, with ΔR, its unit and its labels; it writes nothing in the Library")
    func table() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let source = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        _ = try report(["draw", "--all"], e)
        let before = try ThreeOmegaReadOnlyAnalysisTests().snapshot(e.root)
        let lines = try #require(try cli(["table"], e).output).split(separator: "\n").map(String.init)
        #expect(try ThreeOmegaReadOnlyAnalysisTests().snapshot(e.root) == before)
        #expect(lines.first == "sample,device,temperature_K,harmonic,component,current_mA,delta_R,unit,loop_over_scatter,no_value_because,measured_at,to_review,file,source,plot")
        #expect(lines.count == 7, "a header and X and Y of three harmonics")
        let record = try #require(try RawPlotStore(rootURL: e.root).record(sampleUID: e.s.uidA, sourceID: source))
        let third = try #require(record.plots.first { $0.harmonic == 3 && $0.component == "x" })
        let row = try #require(lines.first { $0.hasSuffix("\(source),\(third.id)") }).components(separatedBy: ",")
        #expect(row[1] == "30deg" && row[3] == "3" && row[4] == "x" && row[7] == "Ω")
        #expect(Double(row[6]) == third.loop?.height && Double(row[8]) == third.loop?.ratio)
    }

    @Test("Incomplete scans are skipped by raw-plots and stale records are removed on --all (#936)")
    func skipsIncompleteScans() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let complete = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        let incomplete = try P5aLVMDispositionTests.ingest(e, R.lvm(Array(R.fieldsOe().prefix(4))), name: "cut_3w.lvm")
        _ = try P2a.standardize(e, incomplete, name: "cut_3w.lvm", adapter: ZurichLVMStandardizationAdapter())

        // Plant a stale record for the incomplete scan and confirm --all removes it.
        let staleDir = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)", directoryHint: .isDirectory)
        let staleURL = staleDir.appending(path: "\(incomplete).json")
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        let staleRecord = RawPlotRecord(
            sourceID: incomplete, sampleUID: e.s.uidA, sampleName: "SL1", fileName: "cut_3w.lvm",
            workflowID: "3w", method: "3w", inputs: [], fingerprint: "stale", plots: [], notDrawn: []
        )
        try JSONEncoder().encode(staleRecord).write(to: staleURL)

        let result = try report(["draw", "--all"], e)
        #expect(result.state == "done" && result.sources == 1 && result.drawn == 1 && result.removed == 1)
        #expect(result.failed.isEmpty && result.withoutPlot.isEmpty && result.plotsToReview == 0)
        let store = RawPlotStore(rootURL: e.root)
        #expect(try store.record(sampleUID: e.s.uidA, sourceID: complete) != nil)
        #expect(!FileManager.default.fileExists(atPath: staleURL.path))
    }

    @Test("PPMS: only the Sample's own channel; every channel while none is confirmed; no review marks; a dead bridge has no plot")
    func ppmsChannels() throws {
        let header = "Comment,Time Stamp (sec),Status (code),Temperature (K),Magnetic Field (Oe),Sample Position (deg),"
            + "Bridge 1 Resistance (Ohms),Bridge 1 Excitation (uA),Bridge 2 Resistance (Ohms),Bridge 2 Excitation (uA)"
        let rows = (0..<20).map { ",\($0),1,10,\(Double($0) * 1000),0,\(100 + $0),500,\($0 < 10 ? 5 + $0 : 0),\($0 < 10 ? 500.0 : 0.002)" }
        let loaded = try PPMSDATStandardizationAdapter().load(
            sourceBytes: Data((["[Header]", "[Data]", header] + rows).joined(separator: "\r\n").utf8), originalFileName: "a.dat"
        )
        func figures(_ channels: [String]?) throws -> [RawPlotFigures.Figure] {
            RawPlotFigures.build(try RawPlotTable(.legacyUnmapped(loaded), channels: channels), context: .init(sampleName: "S", workflowID: "MR")).figures
        }
        #expect(try figures(["ch2"]).map(\.signal) == ["Bridge 2"])
        #expect(try figures(["ch2"])[0].points == 10)
        #expect(try figures([measurementFileChannelID]).allSatisfy { !$0.payload.title.contains("待核对") })
        #expect(try figures(nil).allSatisfy { !$0.payload.title.contains("待核对") })
        #expect(try figures(nil).count == 2)
    }

    @Test("The command wants a clear selection and does not write while another SpinLab holds the Library")
    func command() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        for words in [["draw"], ["draw", "--all", "--sample", "x"], ["erase"], ["list", "--source", "x"]] {
            #expect(throws: (any Error).self) { _ = try cli(words, e) }
        }
        #expect(try cli(["draw", "--sample", "smp_none"], e).exitCode == 3)
        let declined = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        #expect(throws: (any Error).self) {
            try RawPlotRun.run(selection: .init(sourceIDs: [declined]), rootURL: e.root, service: e.service, lease: LibraryWriteLease()).failed.first.map { throw AppError.state($0.reasons.joined()) }
        }
        #expect(!FileManager.default.fileExists(atPath: e.root.appending(path: RawPlotStore.folderPath).path))
    }
}
