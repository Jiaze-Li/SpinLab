import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// IV and XY read stored columns with confirmed ownership, independent of the archive label.
@Suite(.rulesGlobalState)
struct SweepDatasetTests {
    @Test func storedSweeps() throws {
        let e = try P2a.makeEnv(enabled: [])
        defer { P2a.cleanup(e) }
        func add(_ axis: String, _ label: String) throws -> WorkflowMeasurementSearchHit {
            let name = axis + ".lvm"
            let bytes = P5aLVMDispositionTests.lvm(firstColumn: axis)
            let file = try WP1SourceIngestTests.writeFile(bytes, name: name)
            let source = try e.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                    context: SourceContextInput(workflowID: label, workflowOrigin: .manual, conditions: [
                        "temperature": .init(value: "10K", origin: .manual)
                    ]), effectiveChannels: [EffectiveChannel(id: "file")]
                ), rootURL: e.root
            ).sourceID
            let ids = try P2a.standardize(e, source, name: name).datasetIDs
            let entry = try #require(try e.service.listMeasurementCatalog(rootURL: e.root).datasets.first { ids.contains($0.datasetID) })
            let registration = try #require(WorkbenchV2InputRegistry.registration(for: entry))
            return SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: label)
        }
        let current = try add("Current", "XY")
        let position = try add("Position", "IV")
        let hits = [current, position, current]
        let iv = IVPlotComputation.ingest(hits: hits, rootPath: e.root.path)
        let xy = XYRotationPlotComputation.ingest(hits: hits, rootPath: e.root.path)
        #expect(iv.sweeps.map(\.id) == [current.id])
        #expect(xy.sweeps.map(\.id) == [position.id])
        #expect(iv.sweeps.first?.ch1X.first == 0.01)
        #expect(xy.sweeps.first?.resistanceXX.first == 120.5)
        let report = try DatasetAnalysisOptionsRun.run(datasetIDs: [current.id, position.id], sourceIDs: [], sampleUIDs: [], rootURL: e.root, service: e.service)
        #expect(report.datasets.map { $0.analyses.filter { $0.state == .available }.map(\.analysis) } == [["IV"], ["XY Rotation"]])
    }

    @Test func ppmsNeedsConfirmationAndAFullTurn() throws {
        func make(end: Int = 360, confirmed: Bool = true, transverse: Bool = true) throws -> ResolvedMeasurement {
            let text = """
            [Data]
            Comment,Sample Position (deg),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms)
            ,0,10,\(transverse ? "1" : "")
            ,180,11,\(transverse ? "2" : "")
            ,\(end),12,\(transverse ? "3" : "")
            """
            let file = try WP1SourceIngestTests.writeFile(Data(text.utf8), name: "test.dat")
            let loaded = try PPMSDATLoader().load(fileURL: file)
            return ResolvedMeasurement(
                table: .legacyUnmapped(loaded),
                identity: .init(datasetID: "a", revision: 1, sourceID: "b", sampleUID: "c", originalFileName: "missing"),
                workflowID: nil, conditions: ["temperature": "10K"], effectiveChannels: confirmed ? [.init(id: "file")] : nil,
                isSampleTrashed: false, sourceAvailability: .missing
            )
        }
        let xy = try IngestXYRotationSelectionsUseCase.read(make())
        #expect(xy.resistanceXX == [10, 11, 12] && xy.resistanceXY == [1, 2, 3])
        #expect(try IngestXYRotationSelectionsUseCase.read(make(transverse: false)).resistanceXY == nil)
        let partial = try DatasetAnalysisOptionsRun.options(of: make(end: 270))
        let unknown = try DatasetAnalysisOptionsRun.options(of: make(confirmed: false))
        #expect(partial.first { $0.analysis == "XY Rotation" }?.state == .missing)
        #expect(unknown.first { $0.analysis == "XY Rotation" }?.state == .needsConfirmation)
    }

    @Test func mappedSweepUsesCanonicalUnitsAndRejectsDuplicates() throws {
        let e = try P5bThreeOmegaStandardReadTests.env()
        defer { P2a.cleanup(e) }
        let input = try P5bThreeOmegaStandardReadTests.dataset(
            e, csv: ThreeOmegaReadOnlyAnalysisTests.csv(), conditions: P5bThreeOmegaStandardReadTests.conditions()
        )
        guard case let .standardized(d) = input.table else { Issue.record("Expected mapped table"); return }
        var columns: [SemanticDatasetColumn] = []
        func add(_ quantity: PhysicalQuantityID, _ role: SignalRole, _ order: Int, _ component: SignalComponent?, _ values: [Double]) {
            let semantics = MeasurementColumnSemantics(
                quantity: quantity, role: role, harmonic: .order(order), component: component,
                amplitudeBasis: quantity == .current ? .peak : .rms, valueOrigin: .measured, channelSlot: "file"
            )
            columns.append(.init(
                stableSourceKey: "col\(columns.count)", sourceColumnIndex: columns.count, rawLabel: nil,
                instrumentChannelLabel: nil, values: values, valueUnit: quantity == .current ? .current(.milliampere) : .voltage(.volt),
                sourceUnit: nil, semantics: semantics
            ))
        }
        func measurement() -> ResolvedMeasurement {
            let table = StandardizedTableDataset(
                loaderFormat: d.loaderFormat, rowCount: 2, columns: columns, diagnostics: [], rawMetadata: nil,
                mappingProvenance: d.mappingProvenance, effectiveContext: d.effectiveContext
            )
            return ResolvedMeasurement(
                table: .standardized(table), identity: input.identity, workflowID: nil, conditions: ["temperature": "10K"],
                effectiveChannels: [.init(id: "file")], isSampleTrashed: false, sourceAvailability: .missing
            )
        }
        for order in [2, 1] {
            add(.voltage, .longitudinal, order, .y, [0, Double(order)])
            add(.voltage, .longitudinal, order, .x, [0, Double(order) * 10])
        }
        #expect(throws: SemanticColumnLookupError.self) { try IngestIVSelectionsUseCase.read(measurement()) }
        add(.current, .sweepAxis, 1, nil, [0, 2])
        let sweep = try IngestIVSelectionsUseCase.read(measurement())
        #expect(sweep.current == [0, 0.002] && sweep.ch1X == [0, 10] && sweep.ch2Y == [0, 2])
        add(.voltage, .longitudinal, 1, .x, [0, 4])
        #expect(throws: SemanticColumnLookupError.self) { try IngestIVSelectionsUseCase.read(measurement()) }
    }
}
