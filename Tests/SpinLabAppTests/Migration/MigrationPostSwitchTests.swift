import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// WP8 — the migrated copy is a working Library (design-11 §7 item 5), and the reconciler really
/// checks every §3.2 category it claims to (one deliberate difference per category).
@Suite("WP8 migrated Library: workflows after the switch, reconciler categories")
struct MigrationPostSwitchTests {
    typealias M = MigrationTestSupport

    private func migrated(_ f: M.Fixture) throws -> MigrationBuildResult {
        let session = f.session()
        defer { session.abandon() }
        try session.freeze(); _ = try session.preflight()
        return try session.build()
    }

    @Test("after the switch: browse, search, edit, Inbox, Workbench Plot, Trash restore and permanent delete, phone sample, backup and single writer all work on the copy")
    func workflowsAfterSwitch() async throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let build = try migrated(f)
        let root = f.target
        let store = LibraryStore()
        let service = LibraryAssetService(libraryStore: store)
        let appLeases = f.base.appending(path: "app-leases")
        let app = LibraryWriteLease(lockDirectory: appLeases)
        defer { app.release() }
        #expect(LibraryMigrationGuard.acquire(app, rootURL: root) == .writable)

        try await LibraryWriteLease.$testScoped.withValue(app) {
            // Browse: both samples and the Batch, with the Trash state carried over.
            let index = try store.readOnlyCompleteIndex(rootURL: root)
            #expect(Set(index.samples.compactMap(\.sampleUID)) == [f.uidA, f.uidB])
            #expect(index.batches.map(\.id) == ["PN501"])
            // Search: the measurement catalog finds the migrated AFM Dataset by Sample and workflow; table files are Source-only.
            let catalog = try service.listMeasurementCatalog(query: .init(sampleUID: f.uidA), rootURL: root)
            #expect(catalog.datasets.count == 1 && catalog.datasets.first?.workflowID == "afm")
            #expect(catalog.sourceOnly.map(\.originalFileName) == ["run.dat"])

            // Edit: a Result value on a migrated Sample.
            let sampleA = try #require(index.samples.first { $0.sampleUID == f.uidA })
            let results = LibraryResultService(libraryStore: store)
            let definition = try results.createDefinition(name: "Hc", unit: "Oe", qualifier: "300 K", rootURL: root)
            let edited = try results.setValue(sample: sampleA, definitionID: definition.definitionID, newValue: 12.5, expectedCurrent: nil, rootURL: root)
            #expect(edited.results?[definition.definitionID]?.value == 12.5)

            // Inbox: a new AFM file goes into a migrated Sample and is standardized.
            let ingested = try service.ingestAsset(
                sourceFileURL: try AssetTestSupport.writeFixture(seed: 7), adapter: AFMIBWStandardizationAdapter(),
                targetSampleUID: f.uidA, operationID: UUID().uuidString, rootURL: root
            )
            #expect(ingested.datasetIDs.count == 1)
            // Workbench: a Plot from a migrated Dataset and one from the new Dataset.
            let migratedDataset = try #require(build.sources.first { !$0.datasetIDs.isEmpty }?.datasetIDs.first)
            _ = try service.registerDerivedAsset(kind: "plot", inputAssetIDs: [migratedDataset] + ingested.datasetIDs, rootURL: root)

            // Trash: restore the migrated trashed Sample, trash it again, delete it for good with its Source.
            let sampleB = try #require(index.samples.first { $0.sampleUID == f.uidB })
            #expect(sampleB.isTrashed)
            let restored = try store.restoreSampleFromTrash(sample: sampleB, rootURL: root)
            #expect(!restored.isTrashed)
            _ = try store.moveSampleToTrash(sample: restored, rootURL: root)
            let plan = try service.planPermanentSampleDeletion(sampleUIDs: [f.uidB], rootURL: root)
            #expect(!plan.assetsToDelete.isEmpty, "the migrated Source of the trashed Sample is part of the deletion")
            _ = try service.commitPermanentSampleDeletion(plan: plan, operationID: "del-migrated-b", rootURL: root)
            #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.compactMap(\.sampleUID) == [f.uidA])

            // Phone: a New Sample submitted from the phone page lands in the migrated Library.
            let envelope = try #require(PhoneGrowthEnvelope.decode(fromFields: Data(Self.phoneNewSample.utf8)))
            let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o")
            let applier = PhoneGrowthApplier(rootURL: root, store: store, settings: .default, rules: .builtin, choices: choices)
            let transport = PhoneTransport(PendingPhoneSample(submissionId: "22222222-cccc", fields: nil, envelope: envelope))
            let summary = try await PhoneSamplePickup.pickUp(
                transport: transport, choices: choices,
                applyGrowth: { id, env in applier.apply(submissionId: id, envelope: env) }, create: { _ in .failure(error: .missingLibraryRoot) }
            )
            #expect(summary.created == 1 && summary.held.isEmpty, "\(summary)")
            #expect(try store.readOnlyCompleteIndex(rootURL: root).batches.map(\.id).sorted() == ["PN501", "PN901"])

            // Publish: the static Web Library export the Publish step runs reads the copy (built-in Growth rules, no Rules Book).
            _ = try GrowthProjection.write(rootURL: root, store: store, rules: .builtin)
            let exportDirectory = f.base.appending(path: "web-export")
            let rulesBook = f.base.appending(path: "rules-book", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: rulesBook, withIntermediateDirectories: true)
            let rulesPaths = RulesConfigPaths(configDirectoryURL: rulesBook)
            RulesBookSeeding.seedMissingRuleFilesIfNeeded(paths: rulesPaths)
            try Data(#"{"registry":{"labOptions":["Lab A"],"growthMaterialOptions":["SRO"]}}"#.utf8).write(to: rulesPaths.libraryImportRulesURL)
            let (status, output) = try Self.runExport(libraryRoot: root, outputDirectory: exportDirectory, rulesBook: rulesBook)
            #expect(status == 0, "\(output)")
            let exported = FileManager.default.enumerator(at: exportDirectory, includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            #expect(exported.contains { $0.pathExtension == "json" && ((try? String(contentsOf: $0, encoding: .utf8))?.contains("PN501") ?? false) },
                    "the export lists the migrated Batch")

            // Backup (WP0) of the copy after all of the above verifies.
            let backups = f.base.appending(path: "backups")
            let backup = LibraryV2BackupService(lease: app)
            _ = try backup.verifyBackup(at: try backup.createBackup(rootURL: root, backupDirectory: backups))
            #expect(try MigrationReconcilerProbe.relationsHold(root: root))
        }

        // Single writer: a second SpinLab opening the copy is read-only and its writes are refused.
        let second = LibraryWriteLease(lockDirectory: appLeases)
        defer { second.release() }
        if case .readOnly = LibraryMigrationGuard.acquire(second, rootURL: root) {} else { Issue.record("a second instance could write the copy") }
        LibraryWriteLease.$testScoped.withValue(second) {
            #expect(throws: (any Error).self) {
                _ = try service.ingestAsset(
                    sourceFileURL: try AssetTestSupport.writeFixture(seed: 8), adapter: AFMIBWStandardizationAdapter(),
                    targetSampleUID: f.uidA, operationID: UUID().uuidString, rootURL: root
                )
            }
        }
    }

    // MARK: Reconciler categories

    private struct Category: CustomTestStringConvertible, Sendable {
        let name: String
        let expected: String
        let damage: @Sendable (M.Fixture, MigrationBuildResult) throws -> Void
        var testDescription: String { name }
    }

    private static let categories: [Category] = [
        Category(name: "Sample record bytes (UID, Results, Growth, unknown fields)", expected: "sample.json of") { f, _ in
            let url = f.target.appending(path: "records/samples/\(f.uidA)/sample.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["future_field"] = "changed"
            try M.write(object, to: url)
        },
        Category(name: "Trash set", expected: "the Trash set differs") { f, _ in
            let url = f.target.appending(path: "records/samples/\(f.uidB)/sample.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object.removeValue(forKey: "deletedAt")
            try M.write(object, to: url)
        },
        Category(name: "Sample UID set", expected: "sample UID set differs") { f, _ in
            try FileManager.default.createDirectory(at: f.target.appending(path: "records/samples/smp_extra"), withIntermediateDirectories: true)
        },
        Category(name: "Batch record", expected: "batch.json of PN501") { f, _ in
            let url = f.target.appending(path: "records/batches/PN501/batch.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["note"] = "edited"
            try M.write(object, to: url)
        },
        Category(name: "Library-level file", expected: "_spinlab/library_identity.json differs") { f, _ in
            try M.write(["schemaVersion": 1, "libraryId": "someone-else"], to: f.target.appending(path: "_spinlab/library_identity.json"))
        },
        Category(name: "Source bytes", expected: "stored bytes") { f, build in
            let victim = try #require(build.sources.first)
            try Data("tampered".utf8).write(to: f.target.appending(path: "storage/\(victim.sourceID)/payload.bin"))
        },
        Category(name: "Source to Sample ownership", expected: "do not have exactly one Sample") { f, build in
            let victim = try #require(build.sources.first)
            let db = try #require(try LibraryAssetDatabase.open(rootURL: f.target, createIfMissing: false))
            try db.execute("DELETE FROM sample_asset_links WHERE asset_id = '\(victim.sourceID)';")
        },
        Category(name: "No V1 folders in the copy", expected: "top-level 'samples/'") { f, _ in
            try FileManager.default.createDirectory(at: f.target.appending(path: "samples"), withIntermediateDirectories: true)
        },
    ]

    @Test("the reconciler reports one deliberate difference in each §3.2 category", arguments: categories)
    private func reconcilerCategory(_ category: Category) throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let build = try migrated(f)
        let scan = V1LibraryScanner().scan(rootURL: f.source)
        let reconciler = MigrationReconciler(scan: scan, build: build, targetRoot: f.target, service: LibraryAssetService(libraryStore: LibraryStore()))
        #expect(try reconciler.differences().isEmpty)
        try category.damage(f, build)
        let found = try reconciler.differences()
        #expect(found.contains { $0.contains(category.expected) }, "\(found)")
    }

    // MARK: Helpers

    /// Runs the repository's `scripts/export_static_library.py`, the export behind Publish.
    /// Always given a temporary seeded Rules Book: the script's default would read the user's configured one.
    static func runExport(libraryRoot: URL, outputDirectory: URL, rulesBook: URL) throws -> (Int32, String) {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "python3", repository.appending(path: "scripts/export_static_library.py").path,
            "--library-root", libraryRoot.path, "--output-dir", outputDirectory.path, "--rules-book-dir", rulesBook.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static let phoneNewSample = #"{"kind":"newSample","growthContract":2,"batch":"PN901","growthType":"pld","growth":{"material":"SRO","growthTemperature":"700","oxygenPressure":"100 mT","growthPulseCount":"2000"},"rulesVersion":"growth-tags-1+e8170b968f98","substrateTreatment":"","substrateMaterial":"STO","substrateOrientation":"001","purpose":"","note":"","growthMaterial":"SRO"}"#

    final class PhoneTransport: PendingSampleTransport, @unchecked Sendable {
        let row: PendingPhoneSample; var received = false
        init(_ row: PendingPhoneSample) { self.row = row }
        func fetchPending() async throws -> [PendingPhoneSample] { received ? [] : [row] }
        func markReceived(submissionId: String) async throws { received = true }
    }
}

/// The SQLite relation rules of design-11 §6.6.2-5 on any V2 root (each Source exactly one Sample, each Dataset exactly one Source).
enum MigrationReconcilerProbe {
    static func relationsHold(root: URL) throws -> Bool {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: root, createIfMissing: false))
        let sourcesNotOwnedOnce = try db.query(
            """
            SELECT COUNT(*) AS n FROM assets a WHERE a.kind = 'source' AND a.status = 'ready' AND
              (SELECT COUNT(*) FROM sample_asset_links l WHERE l.asset_id = a.asset_id AND l.ownership_status = 'active') <> 1;
            """
        ).first?.int("n") ?? -1
        let datasetsWithoutOneSource = try db.query(
            """
            SELECT COUNT(*) AS n FROM assets a WHERE a.kind = 'dataset' AND a.status = 'ready' AND
              (SELECT COUNT(*) FROM asset_dependencies d WHERE d.consumer_asset_id = a.asset_id AND d.dependency_kind = 'dataset_source') <> 1;
            """
        ).first?.int("n") ?? -1
        return sourcesNotOwnedOnce == 0 && datasetsWithoutOneSource == 0
    }
}
