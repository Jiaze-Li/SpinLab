import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Daily-use check on a migrated copy of the real Library (V2 migration rehearsal, #322).
///
/// Runs only with `SPINLAB_REAL_COPY_V2_ROOT=<scratch copy of a migrated V2 Library>`; never point it at a
/// Library in use (the search may write its index cache). It goes through the Workbench's own entries:
/// search, AFM numeric display, RT Analyze, AHE analysis and 3ω ingestion on every standard Dataset,
/// and times a selection of the size a daily run uses. Prints counts and seconds only; names and
/// warnings of failed files go to `SPINLAB_REAL_COPY_DETAIL` (a local file) when it is set.
@Suite("Real-copy V2 acceptance")
@MainActor
struct RealCopyV2AcceptanceTests {
    private static let rootPath = ProcessInfo.processInfo.environment["SPINLAB_REAL_COPY_V2_ROOT"]
    private static let detailPath = ProcessInfo.processInfo.environment["SPINLAB_REAL_COPY_DETAIL"]

    private func clock<T>(_ body: () async throws -> T) async rethrows -> (value: T, seconds: Double) {
        let start = ContinuousClock.now
        let value = try await body()
        let d = ContinuousClock.now - start
        return (value, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }

    private func line(_ text: String) { print("[RealCopyV2] \(text)") }
    private func secs(_ s: Double) -> String { String(format: "%.2f s", s) }

    @Test(
        "Search, AFM, RT, AHE and 3ω on a migrated real copy",
        .enabled(if: RealCopyV2AcceptanceTests.rootPath != nil, "SPINLAB_REAL_COPY_V2_ROOT is not set")
    )
    func dailyFlows() async throws {
        let rootPath = try #require(Self.rootPath)
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        var detail: [String] = ["LOCAL ONLY: contains sample names. Do not share."]

        // Catalog: what the Library holds.
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let catalog = try await clock { try service.listMeasurementCatalog(rootURL: root) }
        line("catalog: \(catalog.value.datasets.count) Datasets, \(catalog.value.sourceOnly.count) Source-only, \(secs(catalog.seconds))")

        // Search: the whole Library, as the Workbench sends it, then the AFM numeric display.
        let search = try await clock { try SearchWorkflowMeasurementsUseCase().execute(query: WorkflowSearchQuery(rawText: ""), libraryRootURL: root) }
        let hits = search.value
        let byWorkflow = Dictionary(grouping: hits) { $0.workflowID.lowercased() }
        line("search all: \(hits.count) hits (" + byWorkflow.keys.sorted().map { "\($0) \(byWorkflow[$0]!.count)" }.joined(separator: ", ") + "), \(secs(search.seconds))")
        let afm = byWorkflow["afm"] ?? []
        let display = await clock {
            await SpinLabDataActor().lookupSampleNumericDisplays(libraryRootPath: root.path, sampleKeys: Set(afm.map(\.sampleKey)).sorted()).count
        }
        line("AFM search + numeric display: \(afm.count) hits, \(display.value) of \(Set(afm.map(\.sampleKey)).count) Samples have one, \(secs(search.seconds + display.seconds)) (target 5 s)")
        // Every hit's Sample key must reach its Sample, as a V1 sidecar hit does (titles, legends, numeric display).
        if let index = LibraryStore().loadIndex(from: root) {
            let keys = Set(hits.map(\.sampleKey))
            let found = index.samples(matchingDiskKeys: keys.sorted())
            let withDisplay = await SpinLabDataActor().lookupSampleNumericDisplays(libraryRootPath: root.path, sampleKeys: keys.sorted()).count
            line("hit Sample keys: \(found.count) of \(keys.count) find their Sample, \(withDisplay) have a numeric display")
        }

        // RT: every standard file, analyzed exactly as the Workbench does.
        let rtHits = (byWorkflow[WorkflowKey.rt.rawValue.lowercased()] ?? []).sorted { $0.id < $1.id }
        let rtResolver = AnalyzeRTWorkflowUseCase.libraryResolver(rootPath: root.path)
        let rt = await clock {
            rtHits.map { hit in (hit, AnalyzeRTWorkflowUseCase().executeStandard(hit: hit, workflowID: "rt", resolve: rtResolver)) }
        }
        var rtFilesOK = 0, rtCurves = 0, rtWarnings = 0
        for (hit, results) in rt.value {
            let good = results.filter { !$0.temperatureK.isEmpty && $0.temperatureK.count == $0.rxx.count }
            rtCurves += good.count
            rtWarnings += results.reduce(0) { $0 + $1.warnings.count }
            if good.isEmpty {
                detail.append("RT no curve: \(hit.sampleKey) | \(hit.measurementFilePath) | " + results.flatMap(\.warnings).joined(separator: "; "))
            } else {
                rtFilesOK += 1
            }
        }
        line("RT Analyze all: \(rtFilesOK)/\(rtHits.count) files gave curves (\(rtCurves) channel curves, \(rtWarnings) warnings), \(secs(rt.seconds)) (target 10 s for 32)")

        // AHE: each file alone (to find any that fails), then the largest one-Sample selection timed.
        let aheHits = (byWorkflow["ahe"] ?? []).sorted { $0.id < $1.id }
        let aheResolver = AHEWorkspaceStore.defaultStandardInputResolver(rootPath: root.path)
        var aheOK = 0, aheWarnings = 0, aheMetrics = 0
        let ahe = await clock {
            for hit in aheHits {
                let selections = Self.aheSelections([hit])
                guard !selections.isEmpty else {
                    detail.append("AHE no confirmed channel: \(hit.sampleKey) | \(hit.measurementFilePath)")
                    continue
                }
                do {
                    let analysis = try AHEPlotComputation.analyze(selections: selections, resolveStandardInput: aheResolver)
                    aheWarnings += analysis.ingestion.warnings.count
                    aheMetrics += analysis.metrics.count
                    if analysis.ingestion.series.isEmpty {
                        detail.append("AHE no series: \(hit.sampleKey) | \(hit.measurementFilePath) | " + analysis.ingestion.warnings.joined(separator: "; "))
                    } else {
                        aheOK += 1
                    }
                } catch {
                    detail.append("AHE error: \(hit.sampleKey) | \(hit.measurementFilePath) | \(error.localizedDescription)")
                }
            }
        }
        line("AHE analyze each: \(aheOK)/\(aheHits.count) files gave series (\(aheMetrics) Hc/R_AHE results, \(aheWarnings) warnings), \(secs(ahe.seconds))")
        if let group = Dictionary(grouping: aheHits, by: \.sampleKey).values.max(by: { $0.count < $1.count }), group.count > 1 {
            let run = await clock { try? AHEPlotComputation.analyze(selections: Self.aheSelections(group), resolveStandardInput: aheResolver) }
            line("AHE one-Sample run: \(group.count) files, \(run.value?.ingestion.series.count ?? 0) series, \(secs(run.seconds))")
        }

        // 3ω: each file alone at the harmonic it holds (3ω, or 1ω for a 1ω-only file), then the largest one-device run.
        let threeHits = (byWorkflow["3w"] ?? []).sorted { $0.id < $1.id }
        let threeResolver = ThreeOmegaWorkspaceStore.libraryResolver(rootPath: root.path)
        var threeOK = 0, threeWarnings = 0, oneOmegaOnly = 0
        var warningKinds: [String: Int] = [:]
        let three = await clock {
            for hit in threeHits {
                var harmonic = 3
                if case let .datasetV2(datasetID, _, sampleUID, _, _)? = hit.inputRef,
                   let resolved = try? service.resolveMeasurementInput(datasetID: datasetID, expectedSampleUID: sampleUID, rootURL: root) {
                    let available = ThreeOmegaStandardReader.availableHarmonics(resolved)
                    if !available.contains(3), let first = available.first { harmonic = first; oneOmegaOnly += 1 }
                }
                // A 1ω-only file has no higher harmonic, so it never gives a 3ω sweep (by design).
                if harmonic < 2 { continue }
                let result = ThreeOmegaPlotComputation.ingest(hits: [hit], harmonic: harmonic, resolveStandard: threeResolver)
                threeWarnings += result.warnings.count
                for warning in result.warnings { warningKinds[Self.warningKind(warning), default: 0] += 1 }
                if result.fieldSweeps.isEmpty {
                    detail.append("3w no sweep: \(hit.sampleKey) | \(hit.measurementFilePath) | h\(harmonic) | " + result.warnings.joined(separator: "; "))
                } else {
                    threeOK += 1
                }
            }
        }
        line("3ω ingest each: \(threeOK)/\(threeHits.count - oneOmegaOnly) files with a 3ω channel gave a field sweep (\(oneOmegaOnly) 1ω-only files skipped by design, \(threeWarnings) warnings), \(secs(three.seconds))")
        for (kind, n) in warningKinds.sorted(by: { $0.value > $1.value }).prefix(8) { line("  3ω warning x\(n): \(kind)") }
        let devices = Dictionary(grouping: threeHits) { "\($0.sampleKey)|\($0.conditions[BuiltInConditionID.device] ?? "")" }
        if let group = devices.values.max(by: { $0.count < $1.count }) {
            let run = await clock { ThreeOmegaPlotComputation.ingest(hits: group, resolveStandard: threeResolver) }
            line("3ω one-device run: \(group.count) files, \(run.value.fieldSweeps.count) sweeps, \(secs(run.seconds))")
        }

        if let path = Self.detailPath {
            try (detail.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        line("details: \(detail.count - 1) line(s) in the local detail file")
        #expect(!hits.isEmpty, "the search found nothing on the copy")
    }

    /// A warning with every name, number and bracketed or quoted part taken out, so only its kind is printed.
    static func warningKind(_ warning: String) -> String {
        var text = warning
        for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#, #""[^"]*""#, #"'[^']*'"#, #"\S*[/\\]\S*"#, #"\S+\.[A-Za-z]{2,4}\b"#, #"[-+]?\d+(\.\d+)?"#] {
            text = text.replacingOccurrences(of: pattern, with: "…", options: .regularExpression)
        }
        return String(text.prefix(90))
    }

    /// The Workbench's AHE selection rule for standard inputs: only the channels confirmed for the owning Sample.
    private static func aheSelections(_ hits: [WorkflowMeasurementSearchHit]) -> [AHEPlotSelectionItem] {
        hits.flatMap { hit in
            hit.channels.compactMap { AHEChannel(rawValue: $0.lowercased()) }.map { channel in
                AHEPlotSelectionItem(
                    sampleKey: hit.sampleKey, sourceFilePath: hit.measurementFilePath, channel: channel, conditions: hit.conditions,
                    workflowID: hit.workflowID, sampleSubstrate: hit.sampleSubstrate, batchID: hit.batchID, hitID: hit.id, inputRef: hit.inputRef
                )
            }
        }
    }
}
