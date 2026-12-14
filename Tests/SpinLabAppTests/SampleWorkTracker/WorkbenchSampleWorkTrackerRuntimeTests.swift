import XCTest
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

private actor CallCounter {
    private(set) var count = 0
    @discardableResult func increment() -> Int {
        count += 1
        return count
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
final class WorkbenchSampleWorkTrackerRuntimeTests: XCTestCase {

    private func makeHit(
        sampleKey: String = "PN70|B|STO|111",
        sourceFilePath: String = "/lib/run1.dat",
        workflowCanonicalID: String = "3w",
        workflowID: String = "3w",
        workflowDisplayName: String = "3ω"
    ) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "/lib/\(sourceFilePath.hashValue).spinlab.json",
            measurementFilePath: "/lib/run1_m.dat",
            sourceFilePath: sourceFilePath,
            workflowID: workflowID,
            workflowDisplayName: workflowDisplayName,
            workflowCanonicalID: workflowCanonicalID,
            batchID: "PN70",
            sampleKey: sampleKey,
            sampleSubstrate: "STO111",
            conditions: [:],
            channels: [],
            appliedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private nonisolated func makeColumn(id: String, displayName: String) -> BuildSampleWorkSummariesUseCase.WorkflowColumn {
        .init(id: id, displayName: displayName)
    }

    private func makeRuntime(
        hits: [WorkflowMeasurementSearchHit] = [],
        columns: [BuildSampleWorkSummariesUseCase.WorkflowColumn] = [],
        chartLinkedBySample: [String: Set<String>] = [:],
        hitsError: Error? = nil
    ) -> WorkbenchSampleWorkTrackerRuntime {
        WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: {
                if let error = hitsError { throw error }
                return hits
            },
            workflowColumnsProvider: { columns },
            chartLinkedBasenamesForSample: { sampleKey in
                chartLinkedBySample[sampleKey] ?? []
            }
        )
    }

    // MARK: - Successful refresh

    func test_refresh_updatesSummaries() async throws {
        let hit = makeHit(sampleKey: "PN70|B|STO|111", sourceFilePath: "/lib/run1.dat")
        let runtime = makeRuntime(
            hits: [hit],
            columns: [makeColumn(id: "3w", displayName: "3ω")]
        )

        runtime.refresh()
        await runtime.refreshTask?.value

        XCTAssertFalse(runtime.isRefreshing)
        XCTAssertEqual(runtime.summaries.count, 1)
        XCTAssertEqual(runtime.summaries.first?.sampleKey, "PN70|B|STO|111")
        XCTAssertNil(runtime.lastErrorMessage)
        XCTAssertNotNil(runtime.lastRefreshAt)
    }

    func test_refresh_loadsCoverageFactsByTrimmedSampleKey() async {
        let measurement = ThreeOmegaCoverageMeasurement(
            datasetID: "d", sampleKey: " S1 ", sampleName: "S1", batchID: "B", kind: .fieldSweep, devices: ["0deg"], temperatureK: 70,
            excitationCurrentRmsMA: nil, excitationFrequencyHz: nil, measuredAt: nil, geometry: nil
        )
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: { [] }, workflowColumnsProvider: { [] }, chartLinkedBasenamesForSample: { _ in [] },
            coverageProvider: { ThreeOmegaCoverage.facts(for: [measurement]) }
        )
        runtime.refresh()
        await runtime.refreshTask?.value
        XCTAssertEqual(runtime.coverageBySample["S1"]?.fieldSweepCount, 1)
    }

    func test_refresh_slowOlderCoverageDoesNotOverwriteNewerFacts() async {
        @Sendable func facts(_ device: String) -> [ThreeOmegaCoverageFacts] {
            ThreeOmegaCoverage.facts(for: [ThreeOmegaCoverageMeasurement(
                datasetID: device, sampleKey: "S1", sampleName: "S1", batchID: "B", kind: .fieldSweep, devices: [device], temperatureK: 70,
                excitationCurrentRmsMA: nil, excitationFrequencyHz: nil, measuredAt: nil, geometry: nil
            )])
        }
        let counter = CallCounter()
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: { [] }, workflowColumnsProvider: { [] }, chartLinkedBasenamesForSample: { _ in [] },
            coverageProvider: {
                if await counter.increment() == 1 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    return facts("0deg")
                }
                return facts("30deg")
            }
        )
        runtime.refresh()
        let first = runtime.refreshTask
        while runtime.isRefreshing { try? await Task.sleep(nanoseconds: 5_000_000) }
        runtime.refresh()
        await runtime.refreshTask?.value
        await first?.value
        XCTAssertEqual(runtime.coverageBySample["S1"]?.devices.map(\.label), ["30deg"])
    }

    // MARK: - Failure preserves existing summaries

    func test_refresh_failure_preservesOldSummaries() async throws {
        let hit = makeHit()
        let counter = CallCounter()
        // Call 1: succeeds and loads a summary. Call 2: throws.
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: {
                let n = await counter.increment()
                if n == 1 { return [hit] }
                throw AppError.validation("simulated failure")
            },
            workflowColumnsProvider: { [BuildSampleWorkSummariesUseCase.WorkflowColumn(id: "3w", displayName: "3ω")] },
            chartLinkedBasenamesForSample: { _ in [] }
        )

        runtime.refresh()
        await runtime.refreshTask?.value
        XCTAssertEqual(runtime.summaries.count, 1, "precondition: baseline loaded")

        runtime.refresh()
        await runtime.refreshTask?.value

        XCTAssertEqual(runtime.summaries.count, 1, "summaries must be preserved on failure")
        XCTAssertNotNil(runtime.lastErrorMessage)
        XCTAssertFalse(runtime.isRefreshing)
    }

    // MARK: - Duplicate refresh guard

    func test_refresh_whileAlreadyRefreshing_isIgnored() async {
        let counter = CallCounter()
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: {
                _ = await counter.increment()
                return []
            },
            workflowColumnsProvider: { [] },
            chartLinkedBasenamesForSample: { _ in [] }
        )

        runtime.refresh()
        runtime.refresh() // must be dropped
        runtime.refresh() // must be dropped

        await runtime.refreshTask?.value

        let callCount = await counter.count
        XCTAssertEqual(callCount, 1, "hitsProvider must be called exactly once despite multiple refresh() calls")
        XCTAssertFalse(runtime.isRefreshing)
    }

    // MARK: - Workflow column propagation

    func test_refresh_workflowColumns_arePassedToUseCase() async throws {
        let hit = makeHit(workflowCanonicalID: "ahe", workflowID: "ahe")
        let capturedColumns = LockedBox<[BuildSampleWorkSummariesUseCase.WorkflowColumn]>([])
        let expectedColumns = [makeColumn(id: "ahe", displayName: "AHE"), makeColumn(id: "3w", displayName: "3ω")]

        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: { [hit] },
            workflowColumnsProvider: {
                capturedColumns.set(expectedColumns)
                return expectedColumns
            },
            chartLinkedBasenamesForSample: { _ in [] }
        )

        runtime.refresh()
        await runtime.refreshTask?.value

        let columns = capturedColumns.get()
        XCTAssertEqual(columns.map(\.id), ["ahe", "3w"],
                       "runtime must pass all workflow columns from provider to use case")
        XCTAssertEqual(runtime.summaries.first?.workflowRows.count, 2,
                       "one row per workflow column")
    }

    // MARK: - Dynamic settings (Bug-fix coverage: stale snapshot / security-scoped access)

    func test_refresh_readsProvidersLiveOnEachRefresh() async throws {
        let hits = LockedBox<[WorkflowMeasurementSearchHit]>([makeHit(sampleKey: "PN1|B|STO|111", sourceFilePath: "/lib/a.dat")])
        let columns = LockedBox<[BuildSampleWorkSummariesUseCase.WorkflowColumn]>([makeColumn(id: "3w", displayName: "3ω")])
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: { hits.get() },
            workflowColumnsProvider: { columns.get() },
            chartLinkedBasenamesForSample: { _ in [] }
        )

        runtime.refresh()
        await runtime.refreshTask?.value
        XCTAssertEqual(runtime.summaries.map(\.sampleKey), ["PN1|B|STO|111"])
        XCTAssertEqual(runtime.summaries.first?.workflowRows.count, 1)

        // Settings change between refreshes: providers must be consulted again, not cached at init.
        hits.set([makeHit(sampleKey: "PN2|B|STO|111", sourceFilePath: "/lib/b.dat")])
        columns.set([makeColumn(id: "3w", displayName: "3ω"), makeColumn(id: "ahe", displayName: "AHE")])
        runtime.refresh()
        await runtime.refreshTask?.value

        XCTAssertEqual(runtime.summaries.map(\.sampleKey), ["PN2|B|STO|111"])
        XCTAssertEqual(runtime.summaries.first?.workflowRows.count, 2)
    }

    // MARK: - Chart-linked basename loader usage

    func test_refresh_chartLinkedBasenameLoader_isCalledPerSampleKey() async throws {
        let hit1 = makeHit(sampleKey: "S1|A|X|1", sourceFilePath: "/lib/s1.dat")
        let hit2 = makeHit(sampleKey: "S2|B|Y|2", sourceFilePath: "/lib/s2.dat")
        let queriedSampleKeys = LockedBox<Set<String>>([])

        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: { [hit1, hit2] },
            workflowColumnsProvider: { [BuildSampleWorkSummariesUseCase.WorkflowColumn(id: "3w", displayName: "3ω")] },
            chartLinkedBasenamesForSample: { sampleKey in
                var values = queriedSampleKeys.get()
                values.insert(sampleKey)
                queriedSampleKeys.set(values)
                if sampleKey == "S1|A|X|1" { return ["s1.dat"] }
                return []
            }
        )

        runtime.refresh()
        await runtime.refreshTask?.value

        XCTAssertEqual(queriedSampleKeys.get(), ["S1|A|X|1", "S2|B|Y|2"],
                       "chart-linked basename loader must be invoked for every distinct sampleKey")

        let s1 = runtime.summaries.first { $0.sampleKey == "S1|A|X|1" }
        let s2 = runtime.summaries.first { $0.sampleKey == "S2|B|Y|2" }
        XCTAssertEqual(s1?.workflowRows.first?.status, .hasChart)
        XCTAssertEqual(s2?.workflowRows.first?.status, .todo)
    }
}
