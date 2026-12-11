import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@MainActor
@Suite("V2.2.0 Library Diff Engine", .serialized, .rulesGlobalState)
struct V220LibraryDiffEngineTests {
    @Test("numeric key normalization matches oxygen pressure only")
    func numericKeyNormalizationMatchesOxygenPressureOnly() {
        // LibraryRegistryParser.normalizeNumericKey(_:) is a static function that reads
        // SpinLabRuleProvider.shared / RuleLoader.shared global state directly — there is
        // no instance-level injection point (unlike LibraryRegistryParser's instance API),
        // so the bundled Rules Book's numericKeyAliases table must be applied by
        // reconfiguring the global RuleLoader for the duration of this test, then restored.
        let (savedPaths, seededDir) = configureBundledRulesGlobally()
        defer {
            RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths())
            try? FileManager.default.removeItem(at: seededDir)
        }

        #expect(LibraryRegistryParser.normalizeNumericKey("氧压") == "氧压")
        #expect(LibraryRegistryParser.normalizeNumericKey("pressure") == "氧压")
        #expect(LibraryRegistryParser.normalizeNumericKey("压强") == nil)
    }

    @Test("empty-like values do not produce pending changes")
    func emptyLikeValuesAreIgnored() {
        let engine = LibraryDiffEngine()
        let sampleID = "PN17|o|STO|111"
        let oldIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["温度": ""]
            )
        )
        let newIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["温度": "   "]
            )
        )

        let diff = engine.diff(current: oldIndex, updated: newIndex)

        #expect(diff.changedSamples.isEmpty)
    }

    @Test("hidden key prefix is normalized and does not create fake change")
    func hiddenPrefixInMetadataKeyIsNormalized() {
        let engine = LibraryDiffEngine()
        let sampleID = "PN17|o|STO|111"
        let oldIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["\u{FEFF}厚度": "12"]
            )
        )
        let newIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["厚度": "12"]
            )
        )

        let diff = engine.diff(current: oldIndex, updated: newIndex)

        #expect(diff.changedSamples.isEmpty)
    }

    @Test("real metadata change remains visible after normalization")
    func realMetadataChangeStillDetected() {
        // LibraryDiffEngine.fieldChanges(...) determines isNumeric via the static
        // LibraryRegistryParser.normalizeNumericKey(_:), which reads global RuleLoader
        // state — needs the bundled Rules Book's numericKeyAliases ("生长温度" -> [...]) active.
        let (savedPaths, seededDir) = configureBundledRulesGlobally()
        defer {
            RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths())
            try? FileManager.default.removeItem(at: seededDir)
        }

        let engine = LibraryDiffEngine()
        let sampleID = "PN17|o|STO|111"
        let oldIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["\u{FEFF}生长温度": "700"]
            )
        )
        let newIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["生长温度": "750"]
            )
        )

        let diff = engine.diff(current: oldIndex, updated: newIndex)

        #expect(diff.changedSamples.count == 1)
        #expect(diff.changedSamples[0].fieldChanges.count == 1)
        #expect(diff.changedSamples[0].fieldChanges[0].key == "生长温度")
        #expect(diff.changedSamples[0].fieldChanges[0].oldValue == "700")
        #expect(diff.changedSamples[0].fieldChanges[0].newValue == "750")
        #expect(diff.changedSamples[0].fieldChanges[0].isNumeric)
    }

    @Test("legacy sample-level numeric display is not Registry-owned and yields no change")
    func legacySampleNumericDisplayIsNotDiffed() {
        let engine = LibraryDiffEngine()
        let sampleID = "PN5|o|STO|001"
        var stored = makeSample(id: sampleID, batchId: "PN5", metadata: ["氧压": "50mT"])
        stored.numericTags = ["氧压": 50, "温度": 680]
        stored.numericDisplay = ["氧压": "50 mT", "温度": "680 °C"]
        // The Registry parser keeps Sample numeric empty (Batch is the growth authority).
        let incoming = makeSample(id: sampleID, batchId: "PN5", metadata: ["氧压": "50mT"])

        let diff = engine.diff(current: makeIndex(sample: stored), updated: makeIndex(sample: incoming))

        #expect(diff.changedSamples.isEmpty)
    }

    @Test("non-empty to empty still reports change")
    func nonEmptyToEmptyReportsChange() {
        let engine = LibraryDiffEngine()
        let sampleID = "PN17|o|STO|111"
        let oldIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["备注": "changed"]
            )
        )
        let newIndex = makeIndex(
            sample: makeSample(
                id: sampleID,
                batchId: "PN17",
                metadata: ["备注": " "]
            )
        )

        let diff = engine.diff(current: oldIndex, updated: newIndex)

        #expect(diff.changedSamples.count == 1)
        #expect(diff.changedSamples[0].fieldChanges.count == 1)
        #expect(diff.changedSamples[0].fieldChanges[0].key == "备注")
        #expect(diff.changedSamples[0].fieldChanges[0].oldValue == "changed")
        #expect(diff.changedSamples[0].fieldChanges[0].newValue == nil)
    }

    private func makeIndex(sample: LibrarySample) -> LibraryIndex {
        let batch = LibraryBatch(
            id: sample.batchId,
            displayName: sample.batchId,
            sheetName: "Sheet1",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: [sample.id],
            updatedAt: .now
        )
        return LibraryIndex(
            createdAt: .now,
            updatedAt: .now,
            registryInternalPath: nil,
            registrySourcePath: nil,
            metadataColumnOrder: [],
            batches: [batch],
            samples: [sample]
        )
    }

    private func makeSample(id: String, batchId: String, metadata: [String: String]) -> LibrarySample {
        LibrarySample(
            id: id,
            displayName: "\(batchId) - test",
            batchId: batchId,
            substrateRaw: "STO(111)",
            substrateDisplay: "test STO(111)",
            substrateTokens: ["test", "STO", "111"],
            substrateTags: ["test", "STO111"],
            metadata: metadata,
            orderedMetadata: metadata
                .keys
                .sorted()
                .map { LibraryMetadataItem(key: $0, value: metadata[$0] ?? "") },
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: "Sheet1",
            sourceRowNumber: 2,
            updatedAt: .now
        )
    }

    /// Points the global RuleLoader at a seeded temporary Rules Book
    /// for tests that exercise APIs with no instance-level
    /// rule-provider injection point (e.g. LibraryRegistryParser.normalizeNumericKey(_:),
    /// a static function reading SpinLabRuleProvider.shared directly). Returns the
    /// previously-configured book paths and temp directory so callers can restore/clean in a `defer` — this
    /// mutates process-wide static state and MUST be paired with a restore so other tests
    /// in the same `swift test` process are not affected.
    @discardableResult
    private func configureBundledRulesGlobally() -> (RulesConfigPaths?, URL) {
        let seeded = makeSeededRulesTempDirectory(prefix: "SL-v220")
        let savedPaths = RuleLoader.currentBookPaths
        RuleLoader.configure(bookPaths: seeded.paths, internalPaths: AppInternalPaths(appSupportDirectoryURL: seeded.directoryURL))
        _ = RuleLoader.shared.reloadCached()
        return (savedPaths, seeded.directoryURL)
    }
}
