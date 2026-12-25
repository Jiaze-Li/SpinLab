import Foundation
import SpinLabCore

/// #681: recomputes the numbers of a saved research update (#666) from the Datasets it recorded, with today's code, and
/// lists every number that no longer matches, and every unit and condition of the evidence that is not the Dataset's (#692). Reached as `--inbox-agent analyze recompute`.
///
/// Read-only: it takes no lease and writes nothing in the Library. The Datasets are read and fitted exactly as
/// `analyze figures` reads them (`ThreeOmegaStandardFigureRun.load` and `ThreeOmegaStandardFigureSet.build`, nothing is
/// drawn), so an unchanged Dataset with unchanged code gives the same numbers. A Dataset that moved on to a later revision
/// is recomputed from its current revision and every difference it causes is marked `revisedDataset`; a Dataset that is
/// gone is listed and its numbers are not compared. Nothing is guessed: a number that cannot be matched is listed under
/// `notCompared` with the reason.
enum ThreeOmegaResearchRecompute {
    typealias C = ThreeOmegaStandardFigureContract
    typealias Figures = ThreeOmegaStandardFigureSet

    static let schemaName = "spinlab.research-recompute/v1"
    /// Two numbers are the same when they differ by no more than this, relative to the larger one.
    static let relativeTolerance = 1e-9

    struct DatasetState: Codable, Equatable, Sendable {
        var id: String
        var recordedRevision: Int?
        var currentRevision: Int?
        /// "current", "revised" or "missing".
        var state: String
    }

    struct Change: Codable, Equatable, Sendable {
        /// Where the number is: "evidence e1", "figure <id> sweep <datasetID>", "figure <id> curve <label>", "coverage …".
        var location: String
        var quantity: String
        var datasetID: String?
        var recorded: Double?
        var recomputed: Double?
        var recordedText: String?
        var recomputedText: String?
        /// The largest relative difference (for a curve, over all its points).
        var relativeDifference: Double?
        /// "sameRevision" (the same data gives another number) or "revisedDataset". The same revision means that the computation
        /// changed only for a number SpinLab wrote; `note` says so when an agent entered it.
        var basis: String
        var note: String? = nil
    }

    /// A unit or condition an update states that its Dataset does not have (#692): written wrong, not a change of the computation.
    struct Mismatch: Codable, Equatable, Sendable {
        /// "evidence e1"
        var location: String
        /// "unit", "device", "temperature", "current" or "frequency".
        var item: String
        var datasetID: String
        var recorded: String
        /// What the Dataset has; nil when it does not record it.
        var actual: String?
    }

    struct Checked: Codable, Equatable, Sendable {
        var evidence = 0
        var figures = 0
        var sweeps = 0
        var curves = 0
        var coverageRows = 0
    }

    struct Report: Codable, Sendable {
        var schema = ThreeOmegaResearchRecompute.schemaName
        /// "unchanged" (every number, unit and condition compared is the same), "changed" (at least one number is not),
        /// "mismatched" (the numbers are the same, but a stated unit or condition is not the Dataset's) or "partial" (nothing
        /// differs, but something could not be compared).
        var state: String
        var topicID: String
        var updateID: String
        var recordedAppVersion: String
        var tolerance = ThreeOmegaResearchRecompute.relativeTolerance
        var datasets: [DatasetState]
        var checked = Checked()
        var changes: [Change] = []
        var mismatches: [Mismatch] = []
        var notCompared: [String] = []
    }

    static func run(topicID: String, updateID: String?, rootURL: URL, service: LibraryAssetService) throws -> Report {
        let store = ResearchTopicStore(rootURL: rootURL)
        let (_, updates) = try store.load(topicID)
        let chosen: ResearchUpdate?
        if let updateID { chosen = updates.first { $0.id == updateID } } else { chosen = updates.last }
        guard let update = chosen else {
            throw AppError.validation(updateID.map { "Update \($0) is not an update of topic \(topicID)" } ?? "Topic \(topicID) has no update yet")
        }
        let updateFolder = store.updateURL(topicID: topicID, updateID: update.id)

        // Every Dataset the update names, and where each one stands now.
        var recorded: [String: Int] = [:]
        for ref in update.figures.flatMap(\.datasets) { recorded[ref.id] = ref.revision }
        for ref in update.evidence.flatMap(\.datasets) { recorded[ref.id] = ref.revision }
        var states: [String: DatasetState] = [:]
        for (id, revision) in recorded {
            let now = try service.listMeasurementCatalog(query: .init(datasetID: id), includeSourceOnly: false, rootURL: rootURL).datasets.first?.revision
            let state = now == nil ? "missing" : now == revision ? "current" : "revised"
            states[id] = DatasetState(id: id, recordedRevision: revision, currentRevision: now, state: state)
        }
        var report = Report(
            state: "unchanged", topicID: topicID, updateID: update.id, recordedAppVersion: update.appVersion,
            datasets: states.values.sorted { $0.id < $1.id }
        )
        let readable = states.values.filter { $0.state != "missing" }.map(\.id).sorted()
        for state in report.datasets where state.state == "missing" {
            report.notCompared.append("Dataset \(state.id) is gone from this Library (or its Sample is in the Trash); its numbers are not compared.")
        }
        // A Dataset that drew nothing (one device alone at its temperature) is in no figure and maybe in no evidence, only among the
        // inputs, without its revision. It is read again for the coverage it gave, and named when it was revised after the save.
        let clock = ISO8601DateFormatter()
        let savedAt = clock.date(from: update.createdAt)
        var unrecorded: [String: String] = [:]
        for item in update.inputs.items where item.status == .analyzed {
            guard let id = item.datasetID, states[id] == nil, let uid = item.sampleUID,
                  let entry = try service.listMeasurementCatalog(query: .init(datasetID: id), includeSourceOnly: false, rootURL: rootURL).datasets.first else { continue }
            unrecorded[id] = uid
            guard let text = entry.revisedAt else { continue }
            if let savedAt, let revisedAt = clock.date(from: text), revisedAt <= savedAt { continue }
            report.notCompared.append("Dataset \(id) is in no figure or evidence and was revised after this update was saved (revision \(entry.revision) now); the revision the update rested on is not recorded, so its data may have changed.")
        }
        func basis(_ ids: [String]) -> String { ids.contains { states[$0]?.state == "revised" } ? "revisedDataset" : "sameRevision" }
        func gone(_ ids: [String]) -> String? {
            let missing = ids.filter { states[$0]?.state == "missing" }
            return missing.isEmpty ? nil : missing.joined(separator: ", ")
        }

        var rebuilt = Figures.Output()
        var coverage: [C.CoverageRow] = []
        var reads: [Figures.DatasetRead] = []
        let selected = readable + unrecorded.keys.sorted()
        if !selected.isEmpty {
            let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(datasetIDs: selected), rootURL: rootURL, service: service, extractions: true)
            rebuilt = Figures.build(samples: loaded.samples, reads: loaded.reads, request: Figures.Request(views: Figures.View.allCases, versusTemperature: true))
            coverage = Figures.build(samples: loaded.samples, reads: loaded.reads, request: Figures.Request(views: storedViews(update))).coverage
            reads = loaded.reads
            ThreeOmegaHarmonicReport.attach(to: &rebuilt.figures, reads: loaded.reads)
            for item in loaded.inputs.items where item.status == "failed" {
                report.notCompared.append("Dataset \(item.datasetID ?? "?") could not be read again: \(item.reasons.joined(separator: "; "))")
            }
        }

        // Figures: matched by what they show, so a revised Dataset (a new figure ID) still finds its figure.
        for figure in update.figures {
            let ids = figure.datasets.map(\.id)
            if let missing = gone(ids) {
                report.notCompared.append("Figure \(figure.id): not compared, its Dataset \(missing) is gone.")
                continue
            }
            guard let spec = rebuilt.figures.first(where: { $0.figure.id == figure.id }) ?? rebuilt.figures.first(where: { matches($0.figure, figure) }) else {
                report.notCompared.append("Figure \(figure.id) (\(figure.kind.rawValue), \(figure.view.rawValue)) is not drawn from these Datasets any more.")
                continue
            }
            let stored: C.FigureData
            do {
                stored = try JSONDecoder().decode(C.FigureData.self, from: Data(contentsOf: updateFolder.appending(path: figure.data)))
            } catch {
                report.notCompared.append("Figure \(figure.id): its stored curve values cannot be read (\(error.localizedDescription)).")
                continue
            }
            report.checked.figures += 1
            compare(stored, spec.data, figureID: figure.id, basis: basis(ids), into: &report)
        }

        // Coverage: the state of every row the update recorded.
        for row in update.coverage {
            let rowDatasets = update.figures.filter { row.figures.contains($0.id) }.flatMap(\.datasets).map(\.id)
            guard let now = coverage.first(where: { same($0, row) }) else {
                let what = "Coverage of \(row.sampleUID), \(row.harmonic.map { "\($0)ω" } ?? "?"), \(row.device ?? "?")"
                report.notCompared.append(gone(rowDatasets).map { "\(what): not compared, its Dataset \($0) is gone." } ?? "\(what): no row any more.")
                continue
            }
            report.checked.coverageRows += 1
            if now.state != row.state.rawValue, rowDatasets.isEmpty, unrecorded.values.contains(row.sampleUID) {
                report.notCompared.append("Coverage of \(row.sampleUID), \(row.harmonic.map { "\($0)ω" } ?? "?"): was \(row.state.rawValue), is \(now.state) now; the revision of a Dataset it rests on is not recorded, so whether the data or the computation changed is unknown.")
            } else if now.state != row.state.rawValue {
                report.changes.append(Change(
                    location: "coverage \(row.sampleUID) \(row.temperatureK.map { String(format: "%.3g K", $0) } ?? "no temperature") \(row.harmonic.map { "\($0)ω" } ?? "") \(row.device ?? "")",
                    quantity: "state", datasetID: nil, recorded: nil, recomputed: nil, recordedText: row.state.rawValue, recomputedText: now.state,
                    relativeDifference: nil, basis: basis(rowDatasets)
                ))
            }
        }

        // Evidence: an R_AHE or Hc of one Dataset at one harmonic is the fit's number for that sweep. It is taken from the sweep,
        // not from a fit figure: that figure is not drawn when any of its loops has no HFE, and the other numbers still exist.
        for evidence in update.evidence where evidence.quantity != nil || evidence.value != nil {
            let ids = Array(Set(evidence.datasets.map(\.id))).sorted()
            if let missing = gone(ids) {
                report.notCompared.append("Evidence \(evidence.id): not compared, its Dataset \(missing) is gone.")
                continue
            }
            compare(evidence, datasetIDs: ids, reads: reads, basis: basis(ids), into: &report)
        }

        report.datasets = report.datasets.sorted { $0.id < $1.id }
        report.state = !report.changes.isEmpty ? "changed" : !report.mismatches.isEmpty ? "mismatched" : report.notCompared.isEmpty ? "unchanged" : "partial"
        return report
    }

    // MARK: What the update asked for

    /// The loop views the update was saved with. `fitFailure` exists only when the fit view was asked for, so coverage is
    /// compared as computed for these views and no others. An update whose fit view failed everywhere holds no fit figure;
    /// its `fitFailure` rows say that it was asked for. R_AHE(T) also has the view `fit` but comes from `--with rahe-hc`, so
    /// only loop figures count.
    static func storedViews(_ update: ResearchUpdate) -> [Figures.View] {
        var stored = Set(update.figures.filter { $0.kind == .loopOverlay }.map(\.view.rawValue))
        if update.coverage.contains(where: { $0.state == .fitFailure }) { stored.insert(Figures.View.fit.rawValue) }
        return Figures.View.allCases.filter { stored.contains($0.rawValue) }
    }

    // MARK: Matching

    /// A figure of the old form (one device against the 0° device) is found in the batch figure that shows its Datasets; a batch
    /// figure is found by its own devices and Datasets. Either way the compared curves are those of the stored figure's Datasets.
    static func matches(_ new: C.Figure, _ old: ResearchFigure) -> Bool {
        let oldDevices = old.devices ?? [old.device, old.referenceDevice].compactMap { $0 }
        let sameDevices = old.devices == nil && old.kind == .loopOverlay
            ? oldDevices.allSatisfy { (new.devices ?? []).contains($0) }
            : new.device == old.device && new.referenceDevice == old.referenceDevice && (old.devices == nil || Set(new.devices ?? []) == Set(old.devices ?? []))
        let oldDatasets = Set(old.datasets.map(\.id)), newDatasets = Set(new.datasets.map(\.id))
        let sameDatasets = old.devices == nil && old.kind == .loopOverlay ? oldDatasets.isSubset(of: newDatasets) : oldDatasets == newDatasets
        return new.kind == old.kind.rawValue && new.view == old.view.rawValue && new.sampleUID == old.sampleUID && new.harmonic == old.harmonic
            && sameDevices && near(new.temperatureK, old.temperatureK, by: 0.01)
            && near(new.conditions.currentRmsA, old.conditions?.currentRmsA, by: 1e-9) && sameDatasets
    }

    static func same(_ new: C.CoverageRow, _ old: ResearchCoverage) -> Bool {
        new.sampleUID == old.sampleUID && new.harmonic == old.harmonic && near(new.temperatureK, old.temperatureK, by: 0.01)
            && (old.devices == nil ? (new.devices ?? []).contains(old.device ?? "") || new.device == old.device : Set(new.devices ?? []) == Set(old.devices ?? []))
    }

    static func near(_ a: Double?, _ b: Double?, by tolerance: Double) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x - y) <= tolerance
        default: return false
        }
    }

    // MARK: Comparing

    /// nil when the two are the same number (or both absent); otherwise the relative difference (infinity when one is absent).
    static func difference(recorded: Double?, recomputed: Double?) -> Double? {
        switch (recorded, recomputed) {
        case (nil, nil): return nil
        case let (x?, y?):
            let scale = max(abs(x), abs(y))
            let relative = scale == 0 ? 0 : abs(x - y) / scale
            return relative <= relativeTolerance ? nil : relative
        default: return .infinity
        }
    }

    private static func compareReport(
        _ original: ThreeOmegaHarmonicReport, _ fresh: ThreeOmegaHarmonicReport?,
        figureID: String, basis: String, into report: inout Report
    ) {
        let location = "figure \(figureID) harmonic report"
        guard let fresh, original.schema == fresh.schema, original.component == fresh.component else {
            report.notCompared.append("\(location): the stored component is unavailable.")
            return
        }
        func changed(_ a: [Double], _ b: [Double]) -> Bool {
            guard a.count == b.count else { return true }
            let scale = max(a.map { abs($0) }.max() ?? 0, b.map { abs($0) }.max() ?? 0)
            return zip(a, b).contains { abs($0.0 - $0.1) > scale * relativeTolerance }
        }
        let tracesChanged = original.traces.count != fresh.traces.count || original.traces.contains { trace in
            guard let current = fresh.traces.first(where: { $0.datasetID == trace.datasetID && $0.device == trace.device }) else { return true }
            return changed(trace.fieldT, current.fieldT) || changed(trace.volts, current.volts)
        }
        let metricsChanged = original.pairs.count != fresh.pairs.count || original.pairs.contains { pair in
            guard let current = fresh.pairs.first(where: { $0.devices == pair.devices }) else { return true }
            return pair.passes != current.passes || difference(recorded: pair.mismatch, recomputed: current.mismatch) != nil
                || difference(recorded: pair.correlation, recomputed: current.correlation) != nil
                || difference(recorded: pair.deltaVolts, recomputed: current.deltaVolts) != nil
        }
        // A report saved before the limits were recorded has none to compare.
        let limitsChanged = original.screening != nil && original.screening != fresh.screening
        for (quantity, differs) in [("display voltage traces", tracesChanged), ("screening metrics", metricsChanged), ("screening limits", limitsChanged)] where differs {
            report.changes.append(Change(location: location, quantity: quantity, datasetID: nil, recorded: nil, recomputed: nil,
                                         recordedText: "stored", recomputedText: "changed", relativeDifference: nil, basis: basis))
        }
    }

    static func compare(_ stored: C.FigureData, _ now: C.FigureData, figureID: String, basis: String, into report: inout Report) {
        if let original = stored.harmonicReport {
            compareReport(original, now.harmonicReport, figureID: figureID, basis: basis, into: &report)
        }
        for sweep in stored.sweeps {
            report.checked.sweeps += 1
            guard let fresh = now.sweeps.first(where: { $0.datasetID == sweep.datasetID }) else {
                report.notCompared.append("Figure \(figureID): the sweep of \(sweep.datasetID) is not in it any more.")
                continue
            }
            let pairs: [(String, Double?, Double?)] = [
                ("R_AHE (HFE)", sweep.raheHFEOhm, fresh.raheHFEOhm), ("R_AHE (window average)", sweep.raheWAOhm, fresh.raheWAOhm),
                ("Hc", sweep.hcT, fresh.hcT), ("temperature", sweep.temperatureK, fresh.temperatureK), ("current", sweep.currentRmsA, fresh.currentRmsA),
            ]
            for (index, (name, old, new)) in pairs.enumerated() {
                // A loop figure drawn without extractions (the default) records no R_AHE or Hc: nothing to compare, not a change.
                if index < 3, old == nil, stored.view != "fit" { continue }
                if let relative = difference(recorded: old, recomputed: new) {
                    report.changes.append(Change(
                        location: "figure \(figureID) sweep \(sweep.datasetID)", quantity: name, datasetID: sweep.datasetID,
                        recorded: old, recomputed: new, recordedText: old == nil ? "did not exist" : nil, recomputedText: new == nil ? "does not exist now" : nil,
                        relativeDifference: relative.isFinite ? relative : nil, basis: basis
                    ))
                }
            }
        }
        for curve in stored.curves {
            report.checked.curves += 1
            let location = "figure \(figureID) curve \(curve.label)"
            guard let fresh = now.curves.first(where: {
                $0.datasetID == curve.datasetID && $0.branch == curve.branch && $0.run == curve.run && $0.role == curve.role
            }) else {
                report.changes.append(Change(location: location, quantity: "curve", datasetID: curve.datasetID, recorded: nil, recomputed: nil,
                                             recordedText: "drawn", recomputedText: "not drawn now", relativeDifference: nil, basis: basis))
                continue
            }
            guard fresh.x.count == curve.x.count, fresh.y.count == curve.y.count else {
                report.changes.append(Change(location: location, quantity: "points", datasetID: curve.datasetID, recorded: Double(curve.y.count),
                                             recomputed: Double(fresh.y.count), recordedText: nil, recomputedText: nil, relativeDifference: nil, basis: basis))
                continue
            }
            // A curve is compared point by point against its own scale, so a value near zero does not look changed.
            let scale = max(curve.y.map(abs).max() ?? 0, fresh.y.map(abs).max() ?? 0)
            let xScale = max(curve.x.map(abs).max() ?? 0, fresh.x.map(abs).max() ?? 0)
            var worst = 0.0
            for (a, b) in zip(curve.y, fresh.y) where scale > 0 { worst = max(worst, abs(a - b) / scale) }
            for (a, b) in zip(curve.x, fresh.x) where xScale > 0 { worst = max(worst, abs(a - b) / xScale) }
            if worst > relativeTolerance {
                report.changes.append(Change(location: location, quantity: "curve values", datasetID: curve.datasetID, recorded: nil, recomputed: nil,
                                             recordedText: nil, recomputedText: nil, relativeDifference: worst, basis: basis))
            }
        }
    }
}
