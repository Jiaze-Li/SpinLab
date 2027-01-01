import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #604: the relay Download folder -> personal archive -> Library -> raw-value plots -> Trash: what it moves on, when it stops,
/// and when verified input files are moved to the Trash. Synthetic folders and test Libraries only.
@Suite("Measurement relay", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct MeasurementRelayTests {
    private struct World {
        var base: URL
        var scenario: AssetTestSupport.Scenario
        var watch: URL { base.appending(path: "Downloads", directoryHint: .isDirectory) }
        var archive: URL { base.appending(path: "Archive", directoryHint: .isDirectory) }
        var told = Told()
        var trashed = Told()

        var relay: MeasurementRelay {
            var relay = MeasurementRelay()
            relay.store = .init(url: base.appending(path: "State/measurement_relay.json"))
            relay.configureRules = { "seeded" }
            relay.notify = { [told] title, body in told.add("\(title): \(body)"); return true }
            relay.trashInputFile = { [trashed] url in
                trashed.add(url.lastPathComponent)
                try FileManager.default.removeItem(at: url)
            }
            return relay
        }

        func run(at now: Date) async -> [String] {
            await relay.runInBackground(libraryRoot: scenario.root, archiveRoots: ["PN": archive], now: now)
        }

        func batch(_ name: String) throws -> MeasurementRelay.Batch? { try relay.store.load().batches[name] }

        func storedCount() throws -> Int {
            let catalog = try scenario.service.listMeasurementCatalog(rootURL: scenario.root)
            return catalog.datasets.count + catalog.sourceOnly.count
        }

        func write(_ text: String, _ path: String) throws {
            let url = watch.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    /// 2026-01-15 12:00 in Singapore, so a notification is allowed.
    private static let noon = Date(timeIntervalSince1970: 1_768_449_600)

    private static func withWorld(on: Bool = true, _ body: (World) async throws -> Void) async throws {
        let savedPaths = RuleLoader.currentBookPaths, savedInternalPaths = RuleLoader.currentInternalPaths
        let base = try makeTestInputFolder("spinlab-relay")
        let rules = base.appending(path: "Rules", directoryHint: .isDirectory)
        for name in ["Downloads", "Archive/3w", "Rules"] {
            try FileManager.default.createDirectory(at: base.appending(path: name), withIntermediateDirectories: true)
        }
        let paths = RulesConfigPaths(configDirectoryURL: rules)
        seedBundledRulesForTest(at: paths)
        RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths(appSupportDirectoryURL: rules))
        _ = RuleLoader.shared.reloadCached()
        let world = World(base: base, scenario: try AssetTestSupport.makeScenario())
        defer {
            RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternalPaths)
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: world.scenario.root)
        }
        if on { try world.relay.store.save(.init(watchFolder: world.watch.path)) }
        try await body(world)
    }

    private static func snapshot(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for case let url as URL in try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)) {
            files[url.path] = (try? Data(contentsOf: url)) ?? Data()
        }
        return files
    }

    private static let sweep = String(decoding: P5bThreeOmegaStandardReadTests.csv(P5bThreeOmegaStandardReadTests.fieldsOe()), as: UTF8.self)
    private static let name = "20260115_first"
    private static let file = "PN501_001_0deg_3w_FT_5K.csv"

    @Test("A cancelled foreground scan cannot process a settled folder after the window task ends")
    func cancelledScan() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            _ = await world.run(at: Self.noon)
            let run = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                _ = await world.run(at: Self.noon.addingTimeInterval(180))
            }
            await run.value
            #expect(try world.storedCount() == 0)
            #expect(world.trashed.all.isEmpty)
            #expect(try world.batch(Self.name)?.state == "settling")
            _ = await world.run(at: Self.noon.addingTimeInterval(240))
            #expect(try world.storedCount() == 1)
        }
    }

    @Test("An open app can process a batch without giving up its Library session to the background process")
    func openApp() async throws {
        try await Self.withWorld { world in
            let lease = world.relay.lease
            let root = world.scenario.root
            _ = LibraryOpenGuard.acquire(lease, rootURL: root, as: .app)
            defer { lease.release() }
            let session = try #require(lease.sessionID)
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            _ = await world.run(at: Self.noon)
            _ = await world.run(at: Self.noon.addingTimeInterval(180))
            #expect(try world.batch(Self.name)?.checked == "cleaned")
            #expect(try world.storedCount() == 1)
            #expect(lease.holdsWritableLease(for: root))
            #expect(lease.sessionID == session)
        }
    }

    @Test("The first archive scan leaves history alone. Only a new measurement is stored and drawn, once across restarts")
    func incrementalArchive() async throws {
        try await Self.withWorld { world in
            let folder = world.archive.appending(path: "3w")
            let old = folder.appending(path: "PN501_001_30deg_3w_FT_5K.csv")
            try Data((Self.sweep + "\n").utf8).write(to: old)
            _ = await world.run(at: Self.noon)
            _ = await world.run(at: Self.noon.addingTimeInterval(180))
            #expect(try world.storedCount() == 0)
            let added = folder.appending(path: Self.file)
            try Data(Self.sweep.utf8).write(to: added)
            let originals = try Self.snapshot(world.archive)
            _ = await world.run(at: Self.noon.addingTimeInterval(240))
            #expect(try world.storedCount() == 0)
            let lines = await world.run(at: Self.noon.addingTimeInterval(420))
            #expect(try world.storedCount() == 1, "\(lines)")
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 1)
            _ = await world.run(at: Self.noon.addingTimeInterval(900))
            #expect(try world.storedCount() == 1)
            #expect(try Self.snapshot(world.archive) == originals)
            #expect(world.trashed.all.isEmpty)
            let second = folder.appending(path: "second")
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
            let alias = second.appending(path: "PN502_001_0deg_3w_FT_5K.csv")
            let stub = second.appending(path: ".instrument.log.icloud")
            try Data().write(to: stub)
            try FileManager.default.copyItem(at: added, to: alias)
            _ = await world.run(at: Self.noon.addingTimeInterval(960))
            let repeated = await world.run(at: Self.noon.addingTimeInterval(1200))
            #expect(try world.storedCount() == 1, "A second archive path cannot change ownership: \(repeated)")
            func tracked() throws -> MeasurementRelay.Batch? {
                let inventory = try #require(try world.relay.store.load().archives?.values.first)
                return inventory["3w/second/" + alias.lastPathComponent]?.pending
            }
            #expect(try tracked()?.state == "waiting", "Duplicate bytes cannot hide a cloud-only companion")
            try FileManager.default.removeItem(at: stub)
            try Data("ready".utf8).write(to: second.appending(path: "instrument.log"))
            _ = await world.run(at: Self.noon.addingTimeInterval(2000))
            #expect(try world.storedCount() == 1)
            #expect(try tracked()?.checked == "plots")
            let loose = world.archive.appending(path: "unassigned/instrument.unknown")
            try FileManager.default.createDirectory(at: loose.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("unknown".utf8).write(to: loose)
            _ = await world.run(at: Self.noon.addingTimeInterval(2100))
            let status = await world.run(at: Self.noon.addingTimeInterval(2300))
            let inventory = try #require(try world.relay.store.load().archives?.values.first)
            #expect(inventory["3w/" + old.lastPathComponent]?.pending == nil)
            #expect(inventory["3w/" + Self.file]?.pending?.state == "done")
            #expect(inventory["3w/second/instrument.log"]?.pending?.checked == "companion")
            #expect(inventory["unassigned/instrument.unknown"]?.pending?.state == "stopped")
            #expect(status.contains { $0.contains("instrument.unknown") })
            // A stopped entry must still be due after a restart, even when its bytes never changed.
            try FileManager.default.copyItem(at: added, to: loose.deletingLastPathComponent().appending(path: Self.file))
            _ = await world.run(at: Self.noon.addingTimeInterval(2500))
            _ = await world.run(at: Self.noon.addingTimeInterval(3000))
            let retried = try #require(try world.relay.store.load().archives?.values.first)
            #expect(retried["unassigned/instrument.unknown"]?.pending?.checked == "companion")
            #expect(retried["unassigned/" + Self.file]?.pending?.state == "done")
            #expect(try world.storedCount() == 1)
        }
    }

    @Test("Relay reports incomplete inputs and keeps the batch in place while storing valid runs")
    func incompleteAndValid() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let short = "short/PN501_001_0deg_3w_FT_5K.csv"
            try world.write("loop,points_per_loop\n1,49\n", "\(Self.name)/\(short)")
            _ = await world.run(at: Self.noon)
            let lines = await world.run(at: Self.noon.addingTimeInterval(180))
            let batch = try #require(try world.batch(Self.name))
            #expect(batch.stored == 1 && batch.leftOut.contains(short))
            #expect(world.trashed.all.isEmpty)
            #expect(lines.contains { $0.contains(short) && $0.contains("1 of 49") })
        }
    }

    @Test("A folder that settled is archived, stored, drawn and moved to the Trash; undated folders stay; a second look does nothing")
    func movesOn() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            try world.write("", "\(Self.name)/stray.log")
            try world.write(Self.sweep, "notes/\(Self.file)")
            let notes = try Self.snapshot(world.watch.appending(path: "notes"))

            #expect(await world.run(at: Self.noon).isEmpty)
            #expect(try world.batch(Self.name)?.state == "settling")
            #expect(await world.run(at: Self.noon.addingTimeInterval(60)).isEmpty, "too early")
            let lines = await world.run(at: Self.noon.addingTimeInterval(180))

            let batch = try #require(try world.batch(Self.name))
            #expect(batch.state == "done" && batch.checked == "cleaned" && batch.problems.isEmpty, "\(batch.problems)")
            #expect(batch.stored == 1 && batch.plots > 0 && batch.movedToTrash == 2 && lines.count == 1)
            #expect(batch.measurements == 1)
            #expect(world.trashed.all.sorted() == [Self.file, "stray.log"])
            #expect(!FileManager.default.fileExists(atPath: world.watch.appending(path: Self.name).path), "empty batch folder is removed")
            #expect(try Self.snapshot(world.watch.appending(path: "notes")) == notes, "undated folders are untouched")
            #expect(FileManager.default.fileExists(atPath: world.archive.appending(path: "3w/PN501 001/0deg/\(Self.file)").path))
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 1)
            #expect(try world.relay.store.load().batches.keys.sorted() == [Self.name], "only dated folders are looked into")

            #expect(await world.run(at: Self.noon.addingTimeInterval(3600)).isEmpty)
            #expect(try world.storedCount() == 1)
        }
    }

    @Test("A folder with a skipped measurement stays in the input folder even after the other measurement passes")
    func keepsFolderWithSkippedFile() async throws {
        try await Self.withWorld { world in
            let skippedFile = "PN999_001_0deg_3w_FT_5K.csv"
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            try world.write(Self.sweep + "\n", "\(Self.name)/\(skippedFile)")
            let input = try Self.snapshot(world.watch)
            let folder = world.watch.appending(path: Self.name)
            let service = InboxAgentCommandLine.serviceLikeTheApp()
            let request = InboxAgentPreviewService.Request(
                inputRoot: folder, libraryRoot: world.scenario.root, archiveRoot: nil,
                prefixArchiveRoots: ["PN": world.archive], answers: nil, rulesBook: "seeded"
            )
            let question = try #require(service.preview(request).questions.first { $0.subject.contains("PN999") })
            let answers = InboxAgentAnswers(answers: [.init(question: question.id, skip: true)])
            let batch = world.relay.move(folder, signature: "s", libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], answers: answers, now: Self.noon)

            #expect(batch.state == "done" && batch.checked == "plots" && batch.problems.isEmpty, "\(batch.problems)")
            #expect(!batch.leftOut.isEmpty && batch.movedToTrash == nil)
            #expect(world.trashed.all.isEmpty, "a batch with a skipped file stays in the input folder")
            #expect(try Self.snapshot(world.watch) == input)
        }
    }

    @Test("A fully verified folder with no skipped or left-out file is moved to the Trash after plots pass")
    func cleansVerifiedFolderToTrash() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            _ = await world.run(at: Self.noon)
            let lines = await world.run(at: Self.noon.addingTimeInterval(180))

            let batch = try #require(try world.batch(Self.name))
            #expect(batch.state == "done" && batch.checked == "cleaned" && batch.problems.isEmpty, "\(batch.problems)")
            #expect(batch.movedToTrash == 1 && world.trashed.all == [Self.file])
            #expect(lines.first?.contains("1 moved to Trash") == true)
            #expect(!FileManager.default.fileExists(atPath: world.watch.appending(path: Self.name).path), "empty batch folder is removed")
            #expect(FileManager.default.fileExists(atPath: world.archive.appending(path: "3w/PN501 001/0deg/\(Self.file)").path))
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 1)
        }
    }

    @Test("One unknown sample stops the whole folder before anything is written, once told, and it goes on when the folder changes")
    func stopsAsAWhole() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            try world.write(Self.sweep + "\n", "\(Self.name)/PN999_001_0deg_3w_FT_5K.csv")
            let before = [try Self.snapshot(world.archive), try Self.snapshot(world.watch)]
            _ = await world.run(at: Self.noon)
            let lines = await world.run(at: Self.noon.addingTimeInterval(180))
            let batch = try #require(try world.batch(Self.name))
            #expect(batch.state == "stopped" && batch.checked == nil && lines.count == 1)
            #expect(batch.problems.contains { $0.contains("PN999") })
            #expect([try Self.snapshot(world.archive), try Self.snapshot(world.watch)] == before)
            #expect(try world.storedCount() == 0)
            #expect(world.told.all.count == 1)
            #expect(world.trashed.all.isEmpty, "a stopped folder is never cleaned")

            _ = await world.run(at: Self.noon.addingTimeInterval(900))
            #expect(world.told.all.count == 1, "the same stop is told once")
            try FileManager.default.removeItem(at: world.watch.appending(path: "\(Self.name)/PN999_001_0deg_3w_FT_5K.csv"))
            _ = await world.run(at: Self.noon.addingTimeInterval(960))
            _ = await world.run(at: Self.noon.addingTimeInterval(1200))
            #expect(try world.batch(Self.name)?.state == "done")
        }
    }

    @Test("The background run reads the Rules Book on the main actor, as the app's own configuration demands")
    func rulesOnTheMainActor() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let threads = Told()
            var relay = world.relay
            relay.configureRules = { threads.add(Thread.isMainThread ? "main" : "other"); return "seeded" }
            relay.makeService = { threads.add(Thread.isMainThread ? "main" : "other"); return InboxAgentCommandLine.serviceLikeTheApp() }
            for seconds in [0.0, 180] {
                _ = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon.addingTimeInterval(seconds))
            }
            #expect(threads.all == ["main", "main"])
        }
    }

    @Test("Another file under the same archive name stops the folder: nothing is replaced and nothing is stored")
    func archiveConflict() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let taken = world.archive.appending(path: "3w/PN501 001/0deg/\(Self.file)")
            try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("other".utf8).write(to: taken)
            _ = await world.run(at: Self.noon)
            _ = await world.run(at: Self.noon.addingTimeInterval(180))
            #expect(try world.batch(Self.name)?.state == "stopped")
            #expect(try Data(contentsOf: taken) == Data("other".utf8))
            #expect(try world.storedCount() == 0)
        }
    }

    @Test("An archive that cannot be written stops the folder before the Library, and it goes on once it can")
    func archiveNotWritable() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let type = world.archive.appending(path: "3w").path
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: type)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: type) }
            _ = await world.run(at: Self.noon)
            _ = await world.run(at: Self.noon.addingTimeInterval(180))
            let batch = try #require(try world.batch(Self.name))
            #expect(batch.state == "stopped" && batch.checked == "download" && !batch.problems.isEmpty)
            #expect(try world.storedCount() == 0, "nothing reaches the Library without its archive copy")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: type)
            _ = await world.run(at: Self.noon.addingTimeInterval(1000))
            #expect(try world.batch(Self.name)?.state == "done")
            #expect(try world.storedCount() == 1)
        }
    }

    @Test("After verified archiving, Library ingest no longer needs to reopen the download")
    func ingestFromArchive() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let folder = world.watch.appending(path: Self.name)
            let saved = world.archive.appending(path: "3w/PN501 001/0deg/\(Self.file)")
            var relay = world.relay
            relay.makeService = {
                var service = InboxAgentCommandLine.serviceLikeTheApp()
                service.scanner.probe.state = { url in
                    if FileManager.default.fileExists(atPath: saved.path),
                       InboxAgentArchivePlanner.isInside(url, of: folder) { return .unreadable }
                    return InboxAgentFileProbe.liveState(url)
                }
                return service
            }
            let batch = relay.move(folder, signature: "stable", libraryRoot: world.scenario.root,
                                   archiveRoots: ["PN": world.archive], now: Self.noon)
            #expect(try Data(contentsOf: saved) == Data(Self.sweep.utf8))
            #expect(batch.stored == 1, "\(batch.problems)")
            let records = try RawPlotStore(rootURL: world.scenario.root).records()
            #expect(records.count == 1)
            #expect(batch.plots > 0 && batch.plots == records.first?.plots.count)
        }
    }

    @Test("The archive is read back: a copy whose bytes changed after it was written counts as missing")
    func archiveReadBack() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            let relay = world.relay
            let request = InboxAgentPreviewService.Request(
                inputRoot: world.watch.appending(path: Self.name), libraryRoot: world.scenario.root, archiveRoot: nil,
                prefixArchiveRoots: ["PN": world.archive], answers: nil, rulesBook: relay.configureRules()
            )
            let applier = InboxAgentApplyService(previewService: relay.makeService(), workflowDefinitions: relay.workflowDefinitions(), lease: relay.lease)
            let plan = applier.previewService.preview(request)
            #expect(applier.filesMissingFromArchive(plan, request: request).count == 1, "nothing is archived yet")
            #expect(applier.apply(.init(preview: request, confirmedPlan: plan, keepInput: true)).state == "done")
            #expect(applier.filesMissingFromArchive(plan, request: request).isEmpty)
            try Data("damaged".utf8).write(to: world.archive.appending(path: "3w/PN501 001/0deg/\(Self.file)"))
            #expect(applier.filesMissingFromArchive(plan, request: request).count == 1)
        }
    }

    @Test("Off by default; a measurement stored another way gets its plots")
    func offAndMissing() async throws {
        try await Self.withWorld(on: false) { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            _ = await world.run(at: Self.noon)
            #expect(await world.run(at: Self.noon.addingTimeInterval(600)).isEmpty)
            #expect(try world.relay.store.load() == .init())

            try world.relay.store.save(.init(watchFolder: world.watch.path))
            let done = world.relay.move(
                world.watch.appending(path: Self.name), signature: "s", libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon
            )
            #expect(done.state == "done", "\(done.problems)")
            try FileManager.default.removeItem(at: world.scenario.root.appending(path: RawPlotStore.folderPath))
            let lines = await world.run(at: Self.noon.addingTimeInterval(700))
            #expect(lines.count == 1, "\(lines)")
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 1)
        }
    }

    @Test("A file with several samples is never given to one of them; the answer stores it once per sample with its channels")
    func channelSamples() async throws {
        try await Self.withWorld { world in
            let file = "RT_1mA_ch1_PN501_STO001_ch2_PN502_STO001_ch3_PN999_wafer.dat"
            try world.write(Self.sweep, "\(Self.name)/\(file)")
            let service = InboxAgentCommandLine.serviceLikeTheApp()
            func request(_ answers: InboxAgentAnswers?) -> InboxAgentPreviewService.Request {
                .init(inputRoot: world.watch.appending(path: Self.name), libraryRoot: world.scenario.root, archiveRoot: nil, prefixArchiveRoots: [:], answers: answers, rulesBook: "seeded")
            }
            let asked = service.preview(request(nil))
            let question = try #require(asked.questions.first { $0.kind == "channelSamples" })
            #expect(asked.measurements.first?.sample.sampleUID == nil && asked.measurements.first?.status == "needsAnswer")

            let (a, b) = (try #require(world.scenario.sampleA.sampleUID), try #require(world.scenario.sampleB.sampleUID))
            let partial = service.preview(request(.init(answers: [.init(question: question.id, channelSamples: ["ch1": a, "ch2": b])])))
            #expect(partial.questions.contains { $0.kind == "channelSamples" }, "every channel has to be named")
            let plan = service.preview(request(.init(answers: [.init(question: question.id, channelSamples: ["ch1": a, "ch2": b, "ch3": ""])])))
            #expect(!plan.questions.contains { $0.kind == "channelSamples" })
            #expect(plan.measurements.first?.sample.channelTargets?.map(\.channels) == [["ch1"], ["ch2"]])
            #expect(plan.planDigest != asked.planDigest)
        }
    }

    @Test("The researcher's answers let a stopped folder go on, each sample with its own channels; without them it stays stopped")
    func answersMoveOn() async throws {
        try await Self.withWorld { world in
            let file = "RT_1mA_ch1_PN501_STO001_ch2_PN502_STO001_0deg_3w_5K.csv"
            try world.write(Self.sweep, "\(Self.name)/\(file)")
            let folder = world.watch.appending(path: Self.name)
            func move(_ answers: InboxAgentAnswers?) -> MeasurementRelay.Batch {
                world.relay.move(folder, signature: "s", libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], answers: answers, now: Self.noon)
            }
            #expect(move(nil).state == "stopped")
            let request = InboxAgentPreviewService.Request(inputRoot: folder, libraryRoot: world.scenario.root, archiveRoot: nil, prefixArchiveRoots: ["PN": world.archive], answers: nil, rulesBook: "seeded")
            var answers = InboxAgentAnswers(answers: [])
            for _ in 0..<4 {
                var asking = request
                asking.answers = answers
                for question in InboxAgentCommandLine.serviceLikeTheApp().preview(asking).questions {
                    switch question.kind {
                    case "channelSamples": answers.answers.append(.init(question: question.id, channelSamples: ["ch1": world.scenario.sampleA.sampleUID ?? "", "ch2": world.scenario.sampleB.sampleUID ?? ""]))
                    case "workflowUnknown": answers.answers.append(.init(question: question.id, workflowID: "3w"))
                    default: answers.answers.append(.init(question: question.id, archiveFolder: question.kind == "archiveTypeFolder" ? "3w" : "PN501 001"))
                    }
                }
            }
            let batch = move(answers)
            #expect(batch.state == "done" && batch.stored == 2 && batch.answers == answers, "\(batch.problems)")
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 2)
        }
    }

    @Test("Asked for by hand, a folder still has to have settled")
    func runWaitsForQuiet() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.settingsStore = LibrarySettingsStore(settingsURL: world.base.appending(path: "library_settings.json"))
            var settings = environment.settingsStore.load()
            settings.archiveRootsByPrefix = ["PN": world.archive.path]
            try environment.settingsStore.save(settings)
            func run(_ seconds: TimeInterval) throws -> Int32 {
                try MeasurementRelayCommand.run(arguments: ["SpinLab", "--inbox-agent", "relay", "run", "--folder", Self.name, "--library", world.scenario.root.path], environment: environment, relay: world.relay, now: Self.noon.addingTimeInterval(seconds)).exitCode
            }
            #expect(try run(0) == 3 && run(60) == 3)
            #expect(try world.batch(Self.name)?.state == "settling" && world.storedCount() == 0)
            #expect(try run(130) == 0)
        }
    }

    @Test("A measurement type given as an answer reads the conditions of the file name by that type")
    func answeredTypeReadsConditions() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/PN501_001_90deg_zz_5K.csv")
            let service = InboxAgentCommandLine.serviceLikeTheApp()
            var request = InboxAgentPreviewService.Request(inputRoot: world.watch.appending(path: Self.name), libraryRoot: world.scenario.root, answers: nil, rulesBook: "seeded")
            let question = try #require(service.preview(request).questions.first { $0.kind == "workflowUnknown" })
            request.answers = .init(answers: [.init(question: question.id, workflowID: "3w")])
            let measurement = try #require(service.preview(request).measurements.first)
            #expect(measurement.conditions["device"]?.value == "90deg")

            let digest = service.preview(request).planDigest
            request.answers = .init(answers: [.init(question: question.id, workflowID: "3w", originalOnly: true)])
            let plan = service.preview(request)
            #expect(plan.measurements.first?.originalOnly == true && plan.planDigest != digest)
        }
    }

    @Test("#961: relay off and updated answers during suspended notify are never undone")
    func concurrentOffAndAnswersPreserved() async throws {
        try await Self.withWorld { world in
            // First: relay off while notify is suspended
            var record = try world.relay.store.load()
            record.batches["20260101_stopped"] = .init(
                signature: "sig-stopped", seenAt: Self.noon, state: "stopped", checked: "download",
                problems: ["needs attention"], triedAt: Self.noon, notifiedAt: nil
            )
            try world.relay.store.save(record)

            var relayOff = world.relay
            let store = world.relay.store
            relayOff.notify = { _, _ in
                try? store.mutate { fresh in fresh.watchFolder = nil }
                return true
            }
            _ = await relayOff.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon)
            let afterOff = try store.load()
            #expect(afterOff.watchFolder == nil, "relay off during notify must never be undone")
            #expect(afterOff.batches["20260101_stopped"]?.notifiedAt == nil, "do not mutate notification state for old watch folder")

            // Second: switch watchFolder and save answers while notify is suspended
            let otherWatch = world.base.appending(path: "other-watch", directoryHint: .isDirectory).path
            try store.mutate { fresh in fresh.watchFolder = world.watch.path }
            var relaySwitch = world.relay
            relaySwitch.notify = { _, _ in
                try? store.mutate { fresh in
                    fresh.watchFolder = otherWatch
                    fresh.batches["20260101_stopped"]?.answers = .init(answers: [.init(question: "q1", workflowID: "3w")])
                }
                return true
            }
            _ = await relaySwitch.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon)
            let afterSwitch = try store.load()
            #expect(afterSwitch.watchFolder == otherWatch)
            #expect(afterSwitch.batches["20260101_stopped"]?.answers?.answers.count == 1)
        }
    }

    @Test("#962: an unreadable measurement directory does not block healthy siblings, notifications, or missing plots")
    func unreadableFolderDoesNotBlockSiblings() async throws {
        try await Self.withWorld { world in
            // Unreadable folder sorted alphabetically before the healthy folder
            let badName = "20260101_a_unreadable"
            let badFolder = world.watch.appending(path: badName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: badFolder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: badFolder.appending(path: "file.csv"))
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: badFolder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badFolder.path) }

            // Healthy sibling folder
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")

            // Pending notification on another stopped batch
            let stoppedName = "20260101_pending_notify"
            try world.relay.store.mutate { fresh in
                fresh.batches[stoppedName] = .init(
                    signature: "sig-pending", seenAt: Self.noon, state: "stopped", checked: "download",
                    problems: ["earlier issue"], triedAt: Self.noon, notifiedAt: nil
                )
            }

            let notified = Box(0)
            var relay = world.relay
            relay.notify = { _, _ in notified.value += 1; return true }

            // First run: failing folder marked stopped, healthy folder starts settling, pending notification sent
            _ = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon)
            #expect(try world.batch(badName)?.state == "stopped")
            #expect(try world.batch(Self.name)?.state == "settling")
            #expect(notified.value == 2)
            #expect(try world.batch(badName)?.notifiedAt != nil)
            #expect(try world.batch(stoppedName)?.notifiedAt != nil)

            // Second run after quiet delay: healthy folder finishes done despite failing folder still unreadable
            _ = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon.addingTimeInterval(180))
            #expect(try world.batch(badName)?.state == "stopped")
            #expect(try world.batch(Self.name)?.state == "done")
            #expect(try world.storedCount() == 1)

            // Delete raw plots and verify drawMissing still runs despite the unreadable folder
            try FileManager.default.removeItem(at: world.scenario.root.appending(path: RawPlotStore.folderPath))
            let lines = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon.addingTimeInterval(900))
            #expect(lines.contains { $0.contains("plot") || $0.contains("drawn") || $0.contains("Drew") || $0.contains("1") } || ((try? RawPlotStore(rootURL: world.scenario.root).records().count) ?? 0) == 1)
            #expect(try RawPlotStore(rootURL: world.scenario.root).records().count == 1)
        }
    }

    @Test("Cleanup failure is reported accurately as cleanupFailed without causing re-ingest")
    func cleanupFailureReportedWithoutReingest() async throws {
        try await Self.withWorld { world in
            try world.write(Self.sweep, "\(Self.name)/\(Self.file)")
            var relay = world.relay
            relay.trashInputFile = { _ in throw AppError.io("simulated trash failure") }

            _ = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon)
            _ = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon.addingTimeInterval(180))

            let batch = try #require(try world.batch(Self.name))
            #expect(batch.state == "done")
            #expect(batch.checked == "cleanupFailed")
            #expect(!batch.problems.isEmpty)
            #expect(batch.line(Self.name).contains("cleanup failed"))
            #expect(try world.storedCount() == 1)

            // Re-running after retryDelay must NOT re-ingest a done batch
            let later = await relay.runInBackground(libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], now: Self.noon.addingTimeInterval(1000))
            #expect(later.isEmpty)
            #expect(try world.storedCount() == 1)
            #expect(try world.batch(Self.name)?.checked == "cleanupFailed")
        }
    }

    @Test("Partial Dataset failure stops the relay without trashing the input file")
    func partialDatasetFailurePreventsTrashCleanup() async throws {
        try await Self.withWorld { world in
            // Ingest a valid AFM file through the normal pipeline so it has a real Source + Dataset linked to sampleA.
            let afmFile = try AssetTestSupport.writeFixture(seed: 11, name: "PN501_001_0deg_partial.ibw")
            try FileManager.default.createDirectory(at: world.archive.appending(path: "afm"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: world.watch.appending(path: Self.name), withIntermediateDirectories: true)
            let folder = world.watch.appending(path: Self.name)
            try FileManager.default.copyItem(at: afmFile, to: folder.appending(path: "PN501_001_0deg_partial.ibw"))
            let previewReq = InboxAgentPreviewService.Request(inputRoot: folder, libraryRoot: world.scenario.root, archiveRoot: nil, prefixArchiveRoots: ["PN": world.archive], answers: nil, rulesBook: "seeded")
            let initialPreview = InboxAgentCommandLine.serviceLikeTheApp().preview(previewReq)
            let answers = InboxAgentAnswers(answers: initialPreview.questions.map { q in
                .init(question: q.id, archiveFolder: q.kind == "archiveTypeFolder" ? "afm" : "0deg")
            })
            let trashed = Box(0)
            var relay = world.relay
            relay.trashInputFile = { _ in trashed.value += 1 }

            // First move ingests the valid Source + Dataset cleanly.
            let initial = relay.move(folder, signature: "sig-partial", libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], answers: answers, now: Self.noon)
            #expect(initial.state == "done", "\(initial.problems)")
            let catalog = try world.scenario.service.listMeasurementCatalog(rootURL: world.scenario.root)
            let goodDatasetID = try #require(catalog.datasets.first?.datasetID)

            // Clone a second ready Dataset linked to the same Source and corrupt its stored file.
            let badDatasetID = "dst_corrupt_relay_sibling"
            let db = try #require(try LibraryAssetDatabase.open(rootURL: world.scenario.root, createIfMissing: false, fileManager: .default))
            try db.execute(
                """
                INSERT INTO assets (asset_id, kind, format, status, storage_rel_path, current_revision, sha256, byte_size, original_filename, live_state, error_message, files_json, created_at, updated_at)
                SELECT ?, kind, format, status, ?, current_revision, sha256, byte_size, original_filename, live_state, error_message, files_json, created_at, updated_at
                FROM assets WHERE asset_id = ?;
                """,
                [.text(badDatasetID), .text("storage/\(badDatasetID)/rev_1"), .text(goodDatasetID)]
            )
            try db.execute(
                """
                INSERT INTO asset_dependencies (consumer_asset_id, upstream_asset_id, dependency_kind, signal_locator)
                SELECT ?, upstream_asset_id, dependency_kind, signal_locator
                FROM asset_dependencies WHERE consumer_asset_id = ? AND dependency_kind = 'dataset_source';
                """,
                [.text(badDatasetID), .text(goodDatasetID)]
            )
            let badRevDir = world.scenario.root.appending(path: "storage/\(badDatasetID)/rev_1", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: badRevDir, withIntermediateDirectories: true)
            try Data("corrupt dataset payload".utf8).write(to: badRevDir.appending(path: AFMDatasetCodec.matricesName))

            // Reset trash counter and re-run move: the partial Dataset failure must stop before Trash cleanup.
            trashed.value = 0
            let rerun = relay.move(folder, signature: "sig-partial", libraryRoot: world.scenario.root, archiveRoots: ["PN": world.archive], answers: answers, now: Self.noon.addingTimeInterval(600))
            #expect(rerun.state == "stopped")
            #expect(rerun.problems.contains { $0.contains(badDatasetID) }, "\(rerun.problems)")
            #expect(trashed.value == 0)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "PN501_001_0deg_partial.ibw").path))
        }
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
