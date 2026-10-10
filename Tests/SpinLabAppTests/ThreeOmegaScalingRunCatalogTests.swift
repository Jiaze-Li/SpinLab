import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Fixtures

private func record(
    sampleKey: String,
    runID: String,
    device: String,
    method: String = "HFE",
    range: String = "30K–110K",
    metric: String,
    value: Double,
    sourceMeasurement: String? = nil,
    date: Date = Date(timeIntervalSince1970: 1000)
) -> WorkbenchMetricRecord {
    var conditions: [String: String] = ["device": device, "v3method": method, "range": range]
    if let sourceMeasurement { conditions["sourcemeasurement"] = sourceMeasurement }
    return WorkbenchMetricRecord(
        recordID: UUID().uuidString,
        sampleKey: sampleKey,
        displayKey: sampleKey,
        workflowID: "3w",
        metric: metric,
        value: value,
        canonicalUnit: "",
        conditions: conditions,
        generatedAt: date,
        runID: runID
    )
}

private func completeRun(
    sampleKey: String = "SK",
    runID: String,
    device: String,
    method: String = "HFE",
    range: String = "30K–110K",
    alpha: Double,
    beta: Double,
    rSquared: Double,
    sourceMeasurement: String? = nil,
    date: Date = Date(timeIntervalSince1970: 1000)
) -> [WorkbenchMetricRecord] {
    [
        record(sampleKey: sampleKey, runID: runID, device: device, method: method, range: range, metric: "alpha", value: alpha, sourceMeasurement: sourceMeasurement, date: date),
        record(sampleKey: sampleKey, runID: runID, device: device, method: method, range: range, metric: "beta", value: beta, sourceMeasurement: sourceMeasurement, date: date),
        record(sampleKey: sampleKey, runID: runID, device: device, method: method, range: range, metric: "r_squared", value: rSquared, sourceMeasurement: sourceMeasurement, date: date)
    ]
}

// MARK: - Catalog reconstruction

@Suite("ThreeOmegaScalingRunCatalog — run reconstruction")
struct ThreeOmegaScalingRunCatalogTests {

    @Test("A complete alpha+beta+r_squared triple becomes one run with signed values preserved")
    func completeTripleBecomesOneRun() {
        let recs = completeRun(runID: "run1", device: "device_30deg", alpha: -1.5, beta: 2.5, rSquared: 0.98)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.count == 1)
        #expect(catalog.legacy.isEmpty)
        let run = try! #require(catalog.runs.first)
        #expect(run.alpha == -1.5)
        #expect(run.beta == 2.5)
        #expect(run.rSquared == 0.98)
        #expect(run.recordIDs.count == 3)
    }

    @Test("A group missing one metric is surfaced as legacy/incomplete, never guessed into a complete run")
    func incompleteGroupBecomesLegacy() {
        let recs = [
            record(sampleKey: "SK", runID: "run1", device: "device_30deg", metric: "beta", value: 2.0),
            record(sampleKey: "SK", runID: "run1", device: "device_30deg", metric: "r_squared", value: 0.9)
        ]
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.isEmpty)
        #expect(catalog.legacy.count == 1)
        #expect(catalog.legacy.first?.missingMetrics == ["α"])
    }

    @Test("No cross-run stitching: two distinct runs never merge alpha from A with beta from B")
    func noCrossRunStitching() {
        let recs = completeRun(runID: "runA", device: "device_30deg", alpha: 1.0, beta: 10.0, rSquared: 0.9)
            + completeRun(runID: "runB", device: "device_30deg", alpha: 2.0, beta: 20.0, rSquared: 0.8)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.count == 2)
        let pairs = Set(catalog.runs.map { "\($0.alpha)|\($0.beta)|\($0.rSquared)" })
        #expect(pairs == Set(["1.0|10.0|0.9", "2.0|20.0|0.8"]))
        // No combination like alphaA+betaB+r2A should ever appear.
        #expect(!pairs.contains("1.0|20.0|0.9"))
    }

    @Test("Multiple fit ranges for the same angle+method remain independent runs")
    func multipleFitRangesStayDistinct() {
        let recs = completeRun(runID: "r1", device: "device_120deg", range: "30K–110K", alpha: 1, beta: 1, rSquared: 0.9)
            + completeRun(runID: "r2", device: "device_120deg", range: "50K–110K", alpha: 2, beta: 2, rSquared: 0.9)
            + completeRun(runID: "r3", device: "device_120deg", range: "70K–110K", alpha: 3, beta: 3, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.count == 3)
        #expect(Set(catalog.runs.map(\.fitRange)) == Set(["30K–110K", "50K–110K", "70K–110K"]))
    }

    @Test("HFE and WA at the same angle remain independent runs")
    func methodsStayDistinct() {
        let recs = completeRun(runID: "r1", device: "device_120deg", method: "HFE", alpha: 1, beta: 1, rSquared: 0.9)
            + completeRun(runID: "r2", device: "device_120deg", method: "WA", alpha: 2, beta: 2, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.count == 2)
        #expect(Set(catalog.runs.map(\.method)) == Set(["HFE", "WA"]))
    }

    @Test("Three saved runs for the same angle/method/range all remain visible and independently identified")
    func threeRunsSameGroupStayIndependent() {
        let recs = completeRun(runID: "rA", device: "device_120deg", alpha: 1, beta: 1, rSquared: 0.9)
            + completeRun(runID: "rB", device: "device_120deg", alpha: 2, beta: 2, rSquared: 0.9)
            + completeRun(runID: "rC", device: "device_120deg", alpha: 3, beta: 3, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        #expect(catalog.runs.count == 3)
        #expect(Set(catalog.runs.map(\.runID)) == Set(["rA", "rB", "rC"]))
    }

    @Test("latestIndex is irrelevant to the catalog: non-latest runs still appear")
    func nonLatestRunsStillAppearInCatalog() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "catalog-latest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = LibraryPathResolver(libraryRootURL: root)
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: resolver)

        for rec in completeRun(runID: "old", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, date: Date(timeIntervalSince1970: 1)) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "new", device: "device_0deg", alpha: 2, beta: 2, rSquared: 0.9, date: Date(timeIntervalSince1970: 2)) {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        let store = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        // latestIndex only points at the "new" run's records, per current append() semantics.
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: store.records)
        #expect(catalog.runs.count == 2)
        #expect(Set(catalog.runs.map(\.runID)) == Set(["old", "new"]))
    }

    @Test("Numeric angle sort: parseable angles order numerically; non-parseable devices sort after, deterministically")
    func numericAngleSort() {
        let devices = ["dev_150deg", "dev_0deg", "dev_90deg", "unlabeled-b", "dev_30deg", "unlabeled-a", "dev_180deg", "dev_60deg", "dev_120deg"]
        let sorted = ThreeOmegaScalingDeviceSortKey.sort(devices)
        #expect(sorted == ["dev_0deg", "dev_30deg", "dev_60deg", "dev_90deg", "dev_120deg", "dev_150deg", "dev_180deg", "unlabeled-a", "unlabeled-b"])
    }
}

// MARK: - Explicit per-angle selection resolver

@Suite("ResolveThreeOmegaScalingVsAngleSelectionUseCase")
struct ResolveThreeOmegaScalingVsAngleSelectionUseCaseTests {

    @Test("Exactly one candidate matching defaults is auto-preselected when no manual selection exists")
    func autoPreselectsUnambiguousDefaultMatch() {
        let recs = completeRun(runID: "r0", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: [:]
        )
        #expect(result.points.map(\.angleDeg) == [0.0])
        #expect(result.points.first?.isOverride == false)
        #expect(result.candidatesByAngleKey.isEmpty)
    }

    @Test("Multiple runs matching defaults at one angle require explicit selection — no silent pick")
    func multipleDefaultMatchesRequireExplicitChoice() {
        let recs = completeRun(runID: "rA", device: "device_30deg", alpha: 1, beta: 1, rSquared: 0.9)
            + completeRun(runID: "rB", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: [:]
        )
        #expect(result.points.isEmpty)
        #expect(result.candidatesByAngleKey["30"]?.count == 2)
    }

    @Test("Fit-range override: a persisted selection differing from defaults is honored and marked as override")
    func fitRangeOverrideHonored() {
        let recs = completeRun(runID: "r60", device: "device_60deg", range: "50K–110K", alpha: 1, beta: 1, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let selection = ThreeOmegaScalingAngleSelection(runID: "r60", device: "device_60deg", method: "HFE", fitRange: "50K–110K", isOverride: true)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: ["60": selection]
        )
        #expect(result.points.map(\.angleDeg) == [60.0])
        #expect(result.points.first?.isOverride == true)
        #expect(result.points.first?.run.fitRange == "50K–110K")
    }

    @Test("Method override: WA selected while the plot default is HFE is allowed and preserved in provenance")
    func methodOverrideHonored() {
        let recs = completeRun(runID: "r90", device: "device_90deg", method: "WA", alpha: 1, beta: 1, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let selection = ThreeOmegaScalingAngleSelection(runID: "r90", device: "device_90deg", method: "WA", fitRange: "30K–110K", isOverride: true)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: ["90": selection]
        )
        #expect(result.points.map(\.angleDeg) == [90.0])
        #expect(result.points.first?.run.method == "WA")
        #expect(result.points.first?.isOverride == true)
    }

    @Test("Mixed method + fit-range override is allowed simultaneously in the same plot")
    func mixedOverrideAllowed() {
        let recs = completeRun(runID: "r0", device: "device_0deg", method: "HFE", range: "30K–110K", alpha: 1, beta: 1, rSquared: 0.9)
            + completeRun(runID: "r90", device: "device_90deg", method: "WA", range: "50K–110K", alpha: 2, beta: 2, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let selection = ThreeOmegaScalingAngleSelection(runID: "r90", device: "device_90deg", method: "WA", fitRange: "50K–110K", isOverride: true)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: ["90": selection]
        )
        #expect(result.points.map(\.angleDeg).sorted() == [0.0, 90.0])
        let overridden = result.points.first { $0.angleDeg == 90.0 }
        #expect(overridden?.run.method == "WA")
        #expect(overridden?.run.fitRange == "50K–110K")
        #expect(overridden?.isOverride == true)
        let normal = result.points.first { $0.angleDeg == 0.0 }
        #expect(normal?.isOverride == false)
    }

    @Test("A persisted selection whose run no longer exists is missing, never auto-substituted")
    func deletedSelectedRunBecomesMissingNotSubstituted() {
        // Only one candidate remains at 60°, which is NOT the one the persisted selection points to.
        let recs = completeRun(runID: "survivor", device: "device_60deg", range: "70K–110K", alpha: 9, beta: 9, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let stalePersisted = ThreeOmegaScalingAngleSelection(runID: "deleted-run", device: "device_60deg", method: "HFE", fitRange: "50K–110K", isOverride: true)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: ["60": stalePersisted]
        )
        #expect(result.points.isEmpty)
        #expect(result.missingSelectionAngleKeys.contains("60"))
        // The surviving run is offered as a candidate, but never silently substituted.
        #expect(result.candidatesByAngleKey["60"]?.contains { $0.run.runID == "survivor" } == true)
    }

    @Test("An angle whose selection was force-explicit-invalidated does not get auto-repopulated even if unambiguous")
    func forceExplicitAngleNeverAutoRepopulated() {
        let recs = completeRun(runID: "only", device: "device_60deg", alpha: 1, beta: 1, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: [:], forceExplicitAngleKeys: ["60"]
        )
        #expect(result.points.isEmpty)
        #expect(result.candidatesByAngleKey["60"]?.count == 1)
    }

    @Test("Signed alpha and beta are preserved through resolution — never abs()")
    func signedValuesPreserved() {
        let recs = completeRun(runID: "r0", device: "device_0deg", alpha: -5.0, beta: -7.0, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: [:]
        )
        #expect(result.points.first?.run.alpha == -5.0)
        #expect(result.points.first?.run.beta == -7.0)
    }

    @Test("No averaging or folding: two runs at the same angle are never combined into one value")
    func noAveragingOrFolding() {
        let recs = completeRun(runID: "rA", device: "device_45deg", alpha: 10, beta: 10, rSquared: 0.9)
            + completeRun(runID: "rB", device: "device_45deg", alpha: 20, beta: 20, rSquared: 0.9)
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: recs)
        let result = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog, defaultMethod: "HFE", defaultFitRange: "30K–110K", selections: [:]
        )
        // Ambiguous: neither averaged (15) nor arbitrarily folded — requires explicit choice.
        #expect(result.points.isEmpty)
        let betas = Set((result.candidatesByAngleKey["45"] ?? []).map(\.run.beta))
        #expect(betas == Set([10.0, 20.0]))
    }
}

// MARK: - Atomic run delete

@Suite("LibraryDiskCleanupService.deleteScalingRunOnDisk")
struct DeleteScalingRunOnDiskTests {

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "delete-scaling-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Deleting one run removes exactly its recordIDs and any latestIndex entries pointing at them")
    func deletesExactRecordSet() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = LibraryPathResolver(libraryRootURL: root)
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: resolver)

        for rec in completeRun(runID: "keep", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "remove", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9) {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        let before = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: before.records)
        let toRemove = try #require(catalog.runs.first { $0.runID == "remove" })

        #expect(LibraryDiskCleanupService.deleteScalingRunOnDisk(recordIDs: toRemove.recordIDs, sampleKey: "SK", rootURL: root))

        let after = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        #expect(after.records.allSatisfy { !toRemove.recordIDs.contains($0.recordID) })
        #expect(after.latestIndex.values.allSatisfy { !toRemove.recordIDs.contains($0.recordID) })
        let afterCatalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: after.records)
        #expect(afterCatalog.runs.map(\.runID) == ["keep"])
    }

    @Test("Delete fails closed (no on-disk mutation) when the store is missing")
    func failsClosedWhenStoreMissing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(LibraryDiskCleanupService.deleteScalingRunOnDisk(recordIDs: ["nonexistent"], sampleKey: "SK", rootURL: root) == false)
    }
}

// MARK: - Applied Measurement cascade delete of derived Scaling data

@Suite("LibraryDiskCleanupService.cascadeDeleteScalingDataOnDisk")
struct CascadeDeleteScalingDataTests {

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "cascade-scaling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Only runs carrying the exact sourcemeasurement provenance are removed; unrelated runs are untouched")
    func removesOnlyProvablyOwnedRuns() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = LibraryPathResolver(libraryRootURL: root)
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: resolver)

        for rec in completeRun(runID: "owned", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "raw_0deg.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "unrelated", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9, sourceMeasurement: "raw_30deg.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "no-provenance", device: "device_60deg", alpha: 3, beta: 3, rSquared: 0.9, sourceMeasurement: nil) {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        #expect(LibraryDiskCleanupService.cascadeDeleteScalingDataOnDisk(sourceFileName: "raw_0deg.lvm", sampleKey: "SK", rootURL: root))

        let after = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: after.records)
        #expect(Set(catalog.runs.map(\.runID)) == Set(["unrelated", "no-provenance"]))
    }

    @Test("No matching provenance is a safe no-op, not a failure")
    func noMatchIsNoOp() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = LibraryPathResolver(libraryRootURL: root)
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: resolver)
        for rec in completeRun(runID: "r1", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "raw_0deg.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        #expect(LibraryDiskCleanupService.cascadeDeleteScalingDataOnDisk(sourceFileName: "nothing-matches.lvm", sampleKey: "SK", rootURL: root))
        let after = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        #expect(after.records.count == 3)
    }
}

// MARK: - Legacy reconciliation

@Suite("ReconcileThreeOmegaScalingDataUseCase")
struct ReconcileThreeOmegaScalingDataUseCaseTests {

    private struct Fixture {
        let rootURL: URL
        let resolver: LibraryPathResolver
        private let fm = FileManager.default

        init() throws {
            rootURL = fm.temporaryDirectory.appending(path: "reconcile-3w-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
            resolver = LibraryPathResolver(libraryRootURL: rootURL)
        }

        func cleanup() { try? fm.removeItem(at: rootURL) }

        /// Creates a measurement's raw file + sidecar under the nested batch layout,
        /// mirroring the real "measurement still exists" location.
        @discardableResult
        func writeMeasurementFiles(sampleKey: String, workflow: String = "3w", fileName: String) throws -> String {
            let dir = rootURL.appending(path: "batches/A/batch1/samples/\(sampleKey)/measurements/\(workflow)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("raw".utf8).write(to: dir.appending(path: fileName))
            let sidecarURL = dir.appending(path: "\(fileName).spinlab.json")
            let sidecar = SpinLabFileSidecar(
                workflow: workflow, workflowDisplayName: workflow, channels: [],
                sourceFilePath: "/original/\(fileName)", appliedAt: Date(),
                ruleSnapshot: SidecarRuleSnapshot(
                    ruleSetVersion: 0, ruleSetFingerprint: "test:fixture", appliedAt: Date(),
                    fields: SidecarRuleFields(sampleID: nil, conditions: [:], substrateTags: [])
                )
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(sidecar).write(to: sidecarURL)
            return sidecarURL.path
        }
    }

    @Test("Runs owned by a measurement that still exists are preserved, including older non-latest runs")
    func preservesRunsForExistingMeasurement() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        try fx.writeMeasurementFiles(sampleKey: "SK", fileName: "still_here.lvm")

        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: fx.resolver)
        for rec in completeRun(runID: "old", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "still_here.lvm", date: Date(timeIntervalSince1970: 1)) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "new", device: "device_0deg", alpha: 2, beta: 2, rSquared: 0.9, sourceMeasurement: "still_here.lvm", date: Date(timeIntervalSince1970: 2)) {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "SK", rootURL: fx.rootURL))

        let after = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: after.records)
        #expect(Set(catalog.runs.map(\.runID)) == Set(["old", "new"]))
    }

    @Test("Runs whose source measurement was deleted are removed; unrelated data is untouched")
    func removesRunsForDeletedMeasurement() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        // "still_here" exists on disk; "was_deleted" does not (never written / already removed).
        try fx.writeMeasurementFiles(sampleKey: "SK", fileName: "still_here.lvm")

        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: fx.resolver)
        for rec in completeRun(runID: "keep", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "still_here.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "orphan", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9, sourceMeasurement: "was_deleted.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "SK", rootURL: fx.rootURL))

        let after = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: after.records)
        #expect(catalog.runs.map(\.runID) == ["keep"])
        // Dangling latestIndex entries for the orphaned run must also be gone.
        #expect(after.latestIndex.values.allSatisfy { pointer in
            after.records.contains { $0.recordID == pointer.recordID }
        })
    }

    @Test("Records with no sourcemeasurement provenance are never touched — surfaced as legacy, not guessed")
    func recordsWithoutProvenanceAreUntouched() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: fx.resolver)
        for rec in completeRun(runID: "unlinked", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: nil) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "SK", rootURL: fx.rootURL))
        let after = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))
        #expect(after.records.count == 3)
    }

    @Test("Reconciliation is idempotent: running it twice produces no further change")
    func idempotent() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        try fx.writeMeasurementFiles(sampleKey: "SK", fileName: "still_here.lvm")
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: fx.resolver)
        for rec in completeRun(runID: "keep", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "still_here.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "orphan", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9, sourceMeasurement: "was_deleted.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "SK", rootURL: fx.rootURL))
        let firstPass = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))

        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "SK", rootURL: fx.rootURL))
        let secondPass = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))

        #expect(Set(firstPass.records.map(\.recordID)) == Set(secondPass.records.map(\.recordID)))
        #expect(firstPass.records.map(\.recordID).sorted() == secondPass.records.map(\.recordID).sorted())
    }

    @Test("Reconciliation over a sample with no measurement_data.json is a safe no-op")
    func noDataFileIsSafeNoOp() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        #expect(ReconcileThreeOmegaScalingDataUseCase().execute(sampleKey: "NOPE", rootURL: fx.rootURL))
    }
}

// MARK: - Applied Measurement deletion cascades derived Scaling data

@Suite("deleteAppliedMeasurementOnDisk — cascades derived 3ω Scaling data")
struct DeleteAppliedMeasurementCascadesScalingDataTests {

    private struct Fixture {
        let rootURL: URL
        let resolver: LibraryPathResolver
        private let fm = FileManager.default

        init() throws {
            rootURL = fm.temporaryDirectory.appending(path: "cascade-applied-3w-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
            resolver = LibraryPathResolver(libraryRootURL: rootURL)
        }

        func cleanup() { try? fm.removeItem(at: rootURL) }

        @discardableResult
        func writeMeasurementFiles(sampleKey: String, fileName: String) throws -> String {
            let dir = rootURL.appending(path: "batches/A/batch1/samples/\(sampleKey)/measurements/3w")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("raw".utf8).write(to: dir.appending(path: fileName))
            let sidecarURL = dir.appending(path: "\(fileName).spinlab.json")
            let sidecar = SpinLabFileSidecar(
                workflow: "3w", workflowDisplayName: "3ω", channels: [],
                sourceFilePath: "/original/\(fileName)", appliedAt: Date(),
                ruleSnapshot: SidecarRuleSnapshot(
                    ruleSetVersion: 0, ruleSetFingerprint: "test:fixture", appliedAt: Date(),
                    fields: SidecarRuleFields(sampleID: nil, conditions: [:], substrateTags: [])
                )
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(sidecar).write(to: sidecarURL)
            return sidecarURL.path
        }
    }

    @Test("Deleting an Applied Measurement removes its derived Scaling runs (via provenance) but leaves unrelated runs and files intact")
    func deletingMeasurementCascadesOwnedScalingRuns() throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let sidecarID = try fx.writeMeasurementFiles(sampleKey: "SK", fileName: "device0.lvm")
        try fx.writeMeasurementFiles(sampleKey: "SK", fileName: "device30.lvm")

        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: fx.resolver)
        for rec in completeRun(runID: "r0", device: "device_0deg", alpha: 1, beta: 1, rSquared: 0.9, sourceMeasurement: "device0.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "r30", device: "device_30deg", alpha: 2, beta: 2, rSquared: 0.9, sourceMeasurement: "device30.lvm") {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        let measurement = AppliedMeasurement(
            id: sidecarID, workflow: "3w", workflowDisplayName: "3ω",
            conditions: [:], appliedAt: Date(), sourceFileName: "device0.lvm"
        )

        #expect(LibraryDiskCleanupService.deleteAppliedMeasurementOnDisk(measurement, rootURL: fx.rootURL))

        // Sidecar + data file for device0 are gone.
        #expect(!FileManager.default.fileExists(atPath: sidecarID))

        // Derived Scaling data owned by device0.lvm is gone; device30's run survives untouched.
        let after = try #require(LoadMeasurementDataUseCase(pathResolver: fx.resolver).execute(sampleKey: "SK"))
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: after.records)
        #expect(catalog.runs.map(\.runID) == ["r30"])
    }
}

// MARK: - Full disk-reload integration (save -> reload -> select -> reload -> delete -> reload)

@Suite("3ω Scaling — full disk-reload integration")
struct ThreeOmegaScalingDiskReloadIntegrationTests {

    @MainActor
    @Test("Save multiple runs, reload, select for Scaling vs Angle, reload, confirm exact selection, delete a selected run, reload, confirm it is absent everywhere")
    func fullDiskReloadLifecycle() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "integration-3w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = LibraryPathResolver(libraryRootURL: root)
        let persist = PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: resolver)

        // Step 1: save multiple runs across angles, including two candidates at 30°.
        for rec in completeRun(runID: "r0", device: "device_0deg", alpha: 1, beta: 10, rSquared: 0.9) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "r30A", device: "device_30deg", alpha: 2, beta: 20, rSquared: 0.9) {
            try persist.execute(sampleKey: "SK", record: rec)
        }
        for rec in completeRun(runID: "r30B", device: "device_30deg", alpha: 3, beta: 30, rSquared: 0.9) {
            try persist.execute(sampleKey: "SK", record: rec)
        }

        // Step 2: reload -> confirm all three runs are visible via the shared catalog (Library's source).
        let reloaded1 = try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK"))
        let catalog1 = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: reloaded1.records)
        #expect(Set(catalog1.runs.map(\.runID)) == Set(["r0", "r30A", "r30B"]))

        // Step 3: select runs for Scaling vs Angle via the store (0° auto-preselects; 30° needs explicit choice).
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = root.path
        store.cachedSampleKeys = ["SK"]
        store.scalingAngleDefaultMethod = "HFE"
        store.scalingAngleDefaultFitRange = "30K–110K"
        store._refreshScalingVsAngleResult()
        #expect(store.scalingAngleSelectionResult?.points.map(\.angleDeg) == [0.0])
        store.selectScalingAngleRun(angleKey: "30", candidateRunID: "SK|r30B|device_30deg|HFE|30K–110K")
        #expect(store.scalingAngleSelections["30"]?.runID == "r30B")

        // Encode selections the way the interaction snapshot would persist them.
        let encoder = JSONEncoder()
        let persistedSelectionsJSON = try store.scalingAngleSelections.mapValues { selection -> String in
            String(data: try encoder.encode(selection), encoding: .utf8)!
        }

        // Step 4: reload -> confirm the exact persisted selection restores (no silent replacement).
        let decoder = JSONDecoder()
        let restoredSelections = try persistedSelectionsJSON.mapValues { json in
            try decoder.decode(ThreeOmegaScalingAngleSelection.self, from: Data(json.utf8))
        }
        let store2 = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store2.lastLibraryRootPath = root.path
        store2.cachedSampleKeys = ["SK"]
        store2.scalingAngleDefaultMethod = "HFE"
        store2.scalingAngleDefaultFitRange = "30K–110K"
        store2.scalingAngleSelections = restoredSelections
        store2._refreshScalingVsAngleResult()
        #expect(store2.scalingAngleSelectionResult?.points.map(\.angleDeg).sorted() == [0.0, 30.0])
        #expect(store2.scalingAngleSelectionResult?.points.first { $0.angleDeg == 30.0 }?.run.runID == "r30B")

        // Step 5: delete the selected run (r30B) from Library.
        let catalog2 = BuildThreeOmegaScalingRunCatalogUseCase().execute(records:
            try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK")).records
        )
        let r30B = try #require(catalog2.runs.first { $0.runID == "r30B" })
        #expect(LibraryDiskCleanupService.deleteScalingRunOnDisk(recordIDs: r30B.recordIDs, sampleKey: "SK", rootURL: root))

        // Step 6: reload -> confirm r30B is absent from the catalog (Library) and its selection is
        // invalidated in Scaling vs Angle (missing, NOT auto-substituted with r30A).
        let store3 = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store3.lastLibraryRootPath = root.path
        store3.cachedSampleKeys = ["SK"]
        store3.scalingAngleDefaultMethod = "HFE"
        store3.scalingAngleDefaultFitRange = "30K–110K"
        store3.scalingAngleSelections = restoredSelections
        store3._refreshScalingVsAngleResult()

        let catalog3 = BuildThreeOmegaScalingRunCatalogUseCase().execute(records:
            try #require(LoadMeasurementDataUseCase(pathResolver: resolver).execute(sampleKey: "SK")).records
        )
        #expect(!catalog3.runs.contains { $0.runID == "r30B" })
        #expect(store3.scalingAngleSelectionResult?.points.map(\.angleDeg) == [0.0])
        #expect(store3.scalingAngleSelections["30"] == nil) // invalidated, not substituted
        #expect(store3.scalingAngleSelectionResult?.candidatesByAngleKey["30"]?.contains { $0.run.runID == "r30A" } == true)
    }
}

// MARK: - No self-feeding regression (store-level)

@Suite("Scaling vs Angle — no self-feeding regression")
struct ScalingVsAngleNoSelfFeedingTests {
    @MainActor
    @Test("Active-chart metrics for the Scaling vs Angle tab are always empty — it never writes new α/β/R² records")
    func scalingVsAngleTabContributesNoMetrics() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.tabs.activeTab = .scalingVsAngle
        store.scalingResult = ThreeOmegaScalingResult(
            points: [],
            segments: [ThreeOmegaScalingSegment(id: UUID(), tLo: 30, tHi: 110, alpha: 1, beta: 2, rSquared: 0.9, pointCount: 0, participatingXValues: [])]
        )
        #expect(store.buildActiveChartMetrics().isEmpty)
    }
}
