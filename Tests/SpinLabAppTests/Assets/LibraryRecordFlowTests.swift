import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Exercises the cross-feature Library flow on directly created records.
@Suite("Library workflows with existing records")
struct LibraryRecordFlowTests {
    @Test("Browse, search, edit, ingest, plot, trash, phone entry, export, backup and single writer")
    func existingRecords() async throws {
        let f = try AssetTestSupport.makeScenario()
        let root = f.root
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: base)
        }
        let store = f.store
        let service = f.service
        let appLeases = base.appending(path: "app-leases")
        let app = LibraryWriteLease(lockDirectory: appLeases)
        defer { app.release() }
        #expect(LibraryOpenGuard.acquire(app, rootURL: root) == .writable)

        try await LibraryWriteLease.$testScoped.withValue(app) {
            let initial = try service.ingestAsset(
                sourceFileURL: try AssetTestSupport.writeFixture(seed: 1), adapter: AFMIBWStandardizationAdapter(),
                targetSampleUID: f.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "afm", workflowOrigin: .manual), rootURL: root
            )
            for (uid, name) in [(f.uidA, "run.dat"), (f.uidB, "other.dat")] {
                let file = base.appending(path: name)
                try Data(name.utf8).write(to: file)
                _ = try service.ingestAsset(sourceFileURL: file, adapter: nil, targetSampleUID: uid,
                                            operationID: UUID().uuidString, rootURL: root)
            }
            _ = try store.moveSampleToTrash(sample: f.sampleB, rootURL: root)
            // Browse: both samples and the Batch, with the Trash state carried over.
            let index = try store.readOnlyCompleteIndex(rootURL: root)
            #expect(Set(index.samples.compactMap(\.sampleUID)) == [f.uidA, f.uidB])
            #expect(index.batches.map(\.id).sorted() == ["PN501", "PN502"])
            // Search: the measurement catalog finds the existing AFM Dataset by Sample and workflow; table files are Source-only.
            let catalog = try service.listMeasurementCatalog(query: .init(sampleUID: f.uidA), rootURL: root)
            #expect(catalog.datasets.count == 1 && catalog.datasets.first?.workflowID == "afm")
            #expect(catalog.sourceOnly.map(\.originalFileName) == ["run.dat"])

            // Edit: a Result value on a existing Sample.
            let sampleA = try #require(index.samples.first { $0.sampleUID == f.uidA })
            let results = LibraryResultService(libraryStore: store)
            let definition = try results.createDefinition(name: "Hc", unit: "Oe", qualifier: "300 K", rootURL: root)
            let edited = try results.setValue(sample: sampleA, definitionID: definition.definitionID, newValue: 12.5, expectedCurrent: nil, rootURL: root)
            #expect(edited.results?[definition.definitionID]?.value == 12.5)

            // Inbox: a new AFM file goes into a existing Sample and is standardized.
            let ingested = try service.ingestAsset(
                sourceFileURL: try AssetTestSupport.writeFixture(seed: 7), adapter: AFMIBWStandardizationAdapter(),
                targetSampleUID: f.uidA, operationID: UUID().uuidString, rootURL: root
            )
            #expect(ingested.datasetIDs.count == 1)
            // Workbench: a Plot from a existing Dataset and one from the new Dataset.
            let existingDataset = try #require(initial.datasetIDs.first)
            _ = try service.registerDerivedAsset(kind: "plot", inputAssetIDs: [existingDataset] + ingested.datasetIDs, rootURL: root)

            // Trash: restore the existing trashed Sample, trash it again, delete it for good with its Source.
            let sampleB = try #require(index.samples.first { $0.sampleUID == f.uidB })
            #expect(sampleB.isTrashed)
            let restored = try store.restoreSampleFromTrash(sample: sampleB, rootURL: root)
            #expect(!restored.isTrashed)
            _ = try store.moveSampleToTrash(sample: restored, rootURL: root)
            let plan = try service.planPermanentSampleDeletion(sampleUIDs: [f.uidB], rootURL: root)
            #expect(!plan.assetsToDelete.isEmpty, "the existing Source of the trashed Sample is part of the deletion")
            _ = try service.commitPermanentSampleDeletion(plan: plan, operationID: "del-existing-b", rootURL: root)
            #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.compactMap(\.sampleUID) == [f.uidA])

            // Phone: a New Sample submitted from the phone page lands in the existing Library.
            let envelope = try #require(PhoneGrowthEnvelope.decode(fromFields: Data(Self.phoneNewSample.utf8)))
            let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o")
            let applier = PhoneGrowthApplier(rootURL: root, store: store, settings: .default, rules: .builtin, choices: choices)
            let transport = PhoneTransport(PendingPhoneSample(submissionId: "22222222-cccc", fields: nil, envelope: envelope))
            let summary = try await PhoneSamplePickup.pickUp(
                transport: transport, choices: choices,
                applyGrowth: { id, env in applier.apply(submissionId: id, envelope: env) }, create: { _ in .failure(error: .missingLibraryRoot) }
            )
            #expect(summary.created == 1 && summary.held.isEmpty, "\(summary)")
            #expect(try store.readOnlyCompleteIndex(rootURL: root).batches.map(\.id).sorted() == ["PN501", "PN502", "PN901"])

            // Publish: the static Web Library export the Publish step runs reads the copy (built-in Growth rules, no Rules Book).
            _ = try GrowthProjection.write(rootURL: root, store: store, rules: .builtin)
            let exportDirectory = base.appending(path: "web-export")
            let rulesBook = base.appending(path: "rules-book", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: rulesBook, withIntermediateDirectories: true)
            let rulesPaths = RulesConfigPaths(configDirectoryURL: rulesBook)
            RulesBookSeeding.seedMissingRuleFilesIfNeeded(paths: rulesPaths)
            try Data(#"{"registry":{"labOptions":["Lab A"],"growthMaterialOptions":["SRO"]}}"#.utf8).write(to: rulesPaths.libraryImportRulesURL)
            let (status, output) = try Self.runExport(libraryRoot: root, outputDirectory: exportDirectory, rulesBook: rulesBook)
            #expect(status == 0, "\(output)")
            let exported = FileManager.default.enumerator(at: exportDirectory, includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            #expect(exported.contains { $0.pathExtension == "json" && ((try? String(contentsOf: $0, encoding: .utf8))?.contains("PN501") ?? false) },
                    "the export lists the existing Batch")

            // Backup (WP0) of the copy after all of the above verifies.
            let backups = base.appending(path: "backups")
            let backup = LibraryV2BackupService(lease: app)
            _ = try backup.verifyBackup(at: try backup.createBackup(rootURL: root, backupDirectory: backups))
            #expect(try LibraryRelationProbe.relationsHold(root: root))
        }

        // Single writer: a second SpinLab opening the copy is read-only and its writes are refused.
        let second = LibraryWriteLease(lockDirectory: appLeases)
        defer { second.release() }
        if case .readOnly = LibraryOpenGuard.acquire(second, rootURL: root) {} else { Issue.record("a second instance could write the copy") }
        LibraryWriteLease.$testScoped.withValue(second) {
            #expect(throws: (any Error).self) {
                _ = try service.ingestAsset(
                    sourceFileURL: try AssetTestSupport.writeFixture(seed: 8), adapter: AFMIBWStandardizationAdapter(),
                    targetSampleUID: f.uidA, operationID: UUID().uuidString, rootURL: root
                )
            }
        }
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
enum LibraryRelationProbe {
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
