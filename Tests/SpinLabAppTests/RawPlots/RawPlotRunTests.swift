import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #604: drawing the raw-value plots of a stored Library: what is drawn, what is left alone, what is never touched.
@Suite("Raw plot run", .isolatedWriteLease)
struct RawPlotRunTests {
    typealias R = P5bThreeOmegaStandardReadTests

    @Test("AHE and MR plot labels and groups resolve the same temperature and origin")
    func rawTemperaturePrecedence() {
        for workflow in ["ahe", "MR"] {
            var context = RawPlotFigures.Context(sampleName: "Test", workflowID: workflow, device: nil, temperatureK: 50.003)
            context.temperatureOrigin = "fileName"
            let fallback = context.fixedTemperature(axis: .field, measured: nil)
            #expect(fallback.kelvin == 50.003)
            #expect(fallback.origin == "fileName")
            let recorded = context.fixedTemperature(axis: .field, measured: 51)
            #expect(recorded.kelvin == 51)
            #expect(recorded.origin == "file")
            context.temperatureOrigin = "person"
            let manual = context.fixedTemperature(axis: .field, measured: 51)
            #expect(manual.kelvin == 50.003)
            #expect(manual.origin == "person")
            #expect(context.fixedTemperature(axis: .temperature, measured: 51).kelvin == nil)
            context.temperatureK = nil
            #expect(context.fixedTemperature(axis: .field, measured: nil).origin == nil)
        }
    }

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

    @Test("A failed index listing leaves the last complete raw plot grouping intact")
    func incompleteIndexRoot() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let fixture = try #require(Bundle.module.resourceURL).appending(path: "TestData/ThreeOmega/3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let bytes = try Data(contentsOf: fixture)
        let source = try P5aLVMDispositionTests.ingest(e, bytes, name: fixture.lastPathComponent, disposition: .declined)
        let words = ["draw", "--source", source]
        try #require(try report(words, e).state == "done")
        let curveFile = e.root.appending(path: "\(RawPlotStore.curvesPath)/\(e.s.uidA)/\(source).json")
        let curves = try JSONDecoder().decode(RawPlotCurves.self, from: Data(contentsOf: curveFile))
        // The first field and X voltage in the recorded sweep, after Oe → T and ten-digit storage.
        #expect(curves.curves.contains { $0.x.first == 2.000054492 && $0.y.first == -0.000248911 })
        let groups = e.root.appending(path: "\(RawPlotStore.groupsPath)/\(e.s.uidA).json")
        let original = try Data(contentsOf: groups)
        let index = e.root.appending(path: RawPlotStore.indexPath)
        let moved = e.root.appending(path: "saved-index")
        try FileManager.default.moveItem(at: index, to: moved)
        try Data("not a directory".utf8).write(to: index)
        let failed = try report(words, e)
        #expect(failed.state == "partial")
        #expect(failed.detail?.contains("index") == true)
        #expect(try Data(contentsOf: groups) == original)
        #expect(try report(["draw", "--all"], e).state == "partial")
        #expect(try Data(contentsOf: groups) == original)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.moveItem(at: moved, to: index)
        #expect(try report(words, e).state == "done")
    }

    @Test("A corrupt unselected sibling blocks only its own Sample's group refresh until repaired")
    func incompleteIndexSibling() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let selected = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        let sibling = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        let independent = try P2a.ingest(e, uid: e.s.uidB)
        try #require(try report(["draw", "--all"], e).state == "done")
        let groups = e.root.appending(path: "\(RawPlotStore.groupsPath)/\(e.s.uidA).json")
        let other = e.root.appending(path: "\(RawPlotStore.groupsPath)/\(e.s.uidB).json")
        let original = try Data(contentsOf: groups)
        let otherOriginal = try Data(contentsOf: other)
        let damaged = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(sibling).json")
        let valid = try Data(contentsOf: damaged)
        try Data("{".utf8).write(to: damaged)
        let words = ["draw", "--source", selected]
        let failed = try report(words, e)
        #expect(failed.state == "partial")
        #expect(failed.detail?.contains(e.s.uidA) == true)
        #expect(failed.detail?.contains(sibling) == true)
        #expect(try Data(contentsOf: groups) == original)
        try FileManager.default.removeItem(at: other)
        #expect(try report(["draw", "--source", "\(selected),\(independent)"], e).state == "partial")
        #expect(try Data(contentsOf: other) == otherOriginal)
        #expect(try Data(contentsOf: groups) == original)
        try valid.write(to: damaged)
        try FileManager.default.removeItem(at: groups)
        #expect(try report(words, e).state == "done")
        #expect(try Data(contentsOf: groups) == original)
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

    /// The same file with one byte changed, so that its length and usually its structure stay as they were.
    private func flipLastByte(_ url: URL) throws {
        var data = try Data(contentsOf: url)
        data[data.count - 1] ^= 1
        try data.write(to: url)
    }

    @Test("A stored picture or curve changed without changing its length or form is drawn again; a record without a curve digest is not trusted")
    func contentDamageIsDrawnAgain() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let source = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        _ = try report(["draw", "--all"], e)
        let inputs = try snapshot(e.root)
        let record = try #require(try RawPlotStore(rootURL: e.root).record(sampleUID: e.s.uidA, sourceID: source))
        let picture = e.root.appending(path: "\(RawPlotStore.imagesPath)/\(e.s.uidA)/\(source)/\(record.plots[0].image)")
        let curves = e.root.appending(path: "\(RawPlotStore.curvesPath)/\(e.s.uidA)/\(source).json")
        let index = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(source).json")
        let good = try [picture, curves, index].map { try Data(contentsOf: $0) }
        #expect(try report(["draw", "--all"], e).unchanged == 1, "undamaged files are left alone")

        try flipLastByte(picture)
        #expect(try report(["draw", "--all"], e).drawn == 1)

        var values = try JSONDecoder().decode(RawPlotCurves.self, from: good[1])
        values.curves[0].y[0] += 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(values).write(to: curves)
        #expect(try report(["draw", "--all"], e).drawn == 1)

        var old = try #require(try JSONSerialization.jsonObject(with: good[2]) as? [String: Any])
        old.removeValue(forKey: "curvesSHA256")
        try JSONSerialization.data(withJSONObject: old).write(to: index)
        #expect(try report(["draw", "--all"], e).drawn == 1)

        #expect(try [picture, curves, index].map { try Data(contentsOf: $0) } == good, "drawn again from the same input, everything is as it was")
        #expect(try snapshot(e.root) == inputs, "the measurements and their registration are untouched")
        #expect(try report(["draw", "--all"], e).unchanged == 1)
    }

    @Test("Damaged stored inputs are named even when their plots are up to date, and never replace the plots drawn before")
    func damagedInputsAreNamed() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let identity = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity
        #expect(try report(["draw", "--all"], e).state == "done")
        let index = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(identity.sourceID).json")
        let drawn = try Data(contentsOf: index)
        let assets = try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root)
        func file(_ id: String) throws -> URL {
            let asset = try #require(assets.first { $0.id == id })
            return e.root.appending(path: "\(asset.storageRelPath)/\(try #require(asset.files.first).name)")
        }
        func draw() throws -> RawPlotRun.Report {
            let out = try cli(["draw", "--all"], e)
            #expect(out.exitCode == 1)
            return try JSONDecoder().decode(RawPlotRun.Report.self, from: Data(try #require(out.output).utf8))
        }

        // The original file: its Dataset passes its own check, so the plots stand, and the damage is said.
        let original = try file(identity.sourceID)
        try flipLastByte(original)
        let source = try draw()
        #expect(source.state == "partial" && source.unchanged == 1 && source.failed.map(\.sourceID) == [identity.sourceID])
        #expect(source.failed.first?.reasons.joined().contains("original file") == true)
        try FileManager.default.removeItem(at: index)
        let fromDataset = try draw()
        #expect(fromDataset.drawn == 1 && fromDataset.state == "partial", "a verified Dataset is still drawn")
        #expect(try Data(contentsOf: index) == drawn)
        try flipLastByte(original)

        // The Dataset: its plots from before stay, and without them nothing new is drawn.
        let table = try file(identity.datasetID)
        try flipLastByte(table)
        let damaged = try draw()
        #expect(damaged.state == "partial" && damaged.unchanged == 1 && damaged.failed.first?.reasons.joined().contains(identity.datasetID) == true)
        #expect(try Data(contentsOf: index) == drawn)
        try FileManager.default.removeItem(at: index)
        #expect(try draw().drawn == 0)
        #expect(!FileManager.default.fileExists(atPath: index.path))
        try flipLastByte(table)
        #expect(try report(["draw", "--all"], e).state == "done")
    }

    @Test("One drawn, one excluded and one unreadable input are counted apart; an input that is not there is not a success")
    func outcomesAreToldApart() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let good = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        let excluded = try P5aLVMDispositionTests.ingest(e, R.lvm(Array(R.fieldsOe().prefix(4))), name: "cut_3w.lvm")
        _ = try P2a.standardize(e, excluded, name: "cut_3w.lvm", adapter: ZurichLVMStandardizationAdapter())
        let broken = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        let stored = try #require(try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == broken })
        try flipLastByte(e.root.appending(path: "\(stored.storageRelPath)/payload.bin"))

        let out = try cli(["draw", "--source", "\(good),\(excluded),\(broken),src_absent"], e)
        let result = try JSONDecoder().decode(RawPlotRun.Report.self, from: Data(try #require(out.output).utf8))
        #expect(out.exitCode == 1 && result.state == "partial")
        #expect(result.sources == 2 && result.drawn == 1 && result.unchanged == 0)
        #expect(result.failed.map(\.sourceID) == [broken] && result.failed[0].reasons.joined().contains("hash"))
        #expect(result.excluded.map(\.sourceID) == [excluded] && result.excluded[0].reasons.joined().contains("incomplete_scan"))
        #expect(result.notFound == ["src_absent"])

        let absent = try cli(["draw", "--source", "\(good),src_absent"], e)
        #expect(absent.exitCode == 1, "the good one alone is not everything that was asked for")
    }

    @Test("A run that stops before its end leaves no earlier report behind that could pass for its own")
    func stoppedRunLeavesNoOldReport() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        _ = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions())
        let folder = FileManager.default.temporaryDirectory.appending(path: "spinlab-raw-out-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appending(path: "run.json")
        #expect(try cli(["draw", "--all", "--out", out.path], e).exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: out.path))
        // An unreadable database stops the run before it can report anything.
        try Data("not a database".utf8).write(to: e.root.appending(path: "_spinlab/library.sqlite"))
        #expect(throws: (any Error).self) { try cli(["draw", "--all", "--out", out.path], e) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test("A Library restored from its backup into an empty folder draws the same pictures and curves from its own files")
    func restoredLibraryDrawsTheSame() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        _ = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions())
        _ = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        let first = try report(["draw", "--all"], e)
        #expect(first.state == "done" && first.plots == 10)
        func files(_ root: URL, _ part: String) throws -> [String: Data] {
            let folder = root.appending(path: part, directoryHint: .isDirectory)
            let names = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { !$0.hasSuffix(".DS_Store") }
            return try names.reduce(into: [:]) { result, name in
                var isDirectory: ObjCBool = false
                let url = folder.appending(path: name)
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return }
                result[name] = try Data(contentsOf: url)
            }
        }
        let parts = [RawPlotStore.folderPath, "storage", "records"]
        let original = try parts.map { try files(e.root, $0) }

        let scratch = FileManager.default.temporaryDirectory.appending(path: "spinlab-raw-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        LibraryWriteLease.shared.acquire(rootURL: e.root)
        let service = LibraryV2BackupService(lease: .shared)
        let snapshot = try service.createBackup(rootURL: e.root, backupDirectory: scratch.appending(path: "backups", directoryHint: .isDirectory))
        LibraryWriteLease.shared.release()
        let restored = scratch.appending(path: "restored", directoryHint: .isDirectory)
        _ = try service.restore(backupURL: snapshot, to: restored)
        #expect(!FileManager.default.fileExists(atPath: restored.appending(path: RawPlotStore.imagesPath).path), "pictures are not in a backup")

        let again = try RawPlotCommand.draw(.init(), libraryRoot: restored, lease: .shared)
        #expect(again.state == "done" && again.drawn == 2 && again.plots == first.plots)
        #expect(try parts.map { try files(restored, $0) } == original)
        #expect(try RawPlotCommand.draw(.init(), libraryRoot: restored, lease: .shared).unchanged == 2)
    }

    @Test("Labels that cannot be read are a failure of that measurement, not a plot without labels")
    func unreadableLabelsAreAFailure() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let identity = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity
        let other = try P5aLVMDispositionTests.ingest(e, R.lvm(R.fieldsOe()), disposition: .declined)
        _ = try report(["draw", "--all"], e)
        let index = e.root.appending(path: "\(RawPlotStore.indexPath)/\(e.s.uidA)/\(identity.sourceID).json")
        let drawn = try Data(contentsOf: index)
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false, fileManager: .default))
        try db.execute("UPDATE source_context SET conditions_json = '{' WHERE source_id = ?;", [.text(identity.sourceID)])

        let damaged = try report(["draw", "--all"], e)
        #expect(damaged.state == "partial" && damaged.failed.map(\.sourceID) == [identity.sourceID] && damaged.unchanged == 1)
        #expect(damaged.failed.first?.reasons.joined().contains("conditions_json") == true)
        #expect(try Data(contentsOf: index) == drawn)
        #expect(try report(["draw", "--source", other], e).state == "done", "it says nothing about a measurement that was not selected")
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
