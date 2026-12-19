import Foundation
import SpinLabDomain

/// The coverage of the standard figure set: one row for every Sample × temperature × harmonic × device other than 0°.
extension ThreeOmegaStandardFigureSet {

    /// Draws everything the selection allows and accounts for everything it does not.
    ///
    /// Order of the reasons for one row, because a failure is never reported as something missing (#585): a Dataset that
    /// could not be read, then an ambiguous channel (#398), then a missing reference, a missing harmonic, no
    /// comparable condition. A row with a failure draws nothing: drawn from the rest it would look complete.
    static func build(
        samples: [C.SampleInfo], reads: [DatasetRead], views: [View] = View.allCases,
        settings: ThreeOmegaSampleComparison.Settings = ThreeOmegaSampleComparison.Settings()
    ) -> Output {
        var output = Output()
        for sample in samples.sorted(by: { $0.uid < $1.uid }) {
            let own = reads.filter { $0.sampleUID == sample.uid }.sorted { $0.datasetID < $1.datasetID }
            guard !own.isEmpty else { continue }
            let facts = SampleFacts(sample: sample, reads: own, settings: settings)
            for cluster in facts.clusters { addRows(for: cluster, facts: facts, views: views, settings: settings, into: &output) }
            addUnplacedRows(facts: facts, into: &output)
            addVersusTemperature(facts: facts, settings: settings, into: &output)
            if facts.referenceIsAmbiguous {
                output.notes.append("Sample \(sample.name): more than one device is at 0° (\(facts.zeroDevices.joined(separator: ", "))); none is picked as the reference.")
            }
        }
        output.figures.sort { sortKey($0.figure) < sortKey($1.figure) }
        output.coverage.sort { sortKey($0) < sortKey($1) }
        return output
    }

    private static func sortKey(_ f: C.Figure) -> String {
        [f.sampleUID, f.kind, String(f.harmonic), String(format: "%09.3f", f.temperatureK ?? -1), f.device ?? "", f.view, f.id].joined(separator: "|")
    }

    private static func sortKey(_ r: C.CoverageRow) -> String {
        [r.sampleUID, String(format: "%09.3f", r.temperatureK ?? -1), String(r.harmonic), r.device ?? ""].joined(separator: "|")
    }

    /// What one Sample's Datasets say about devices and temperatures.
    struct SampleFacts: Sendable {
        var sample: C.SampleInfo
        var reads: [DatasetRead]
        var zeroDevices: [String]
        /// The one device at exactly 0°; nil when there is none or more than one.
        var reference: String?
        /// Devices other than 0°, by angle (a device with no readable angle last).
        var others: [String]
        /// Datasets with a known temperature, in clusters of the same temperature (the comparison's tolerance).
        var clusters: [[DatasetRead]]
        var unplaced: [DatasetRead]
        var fieldUnit: String
        var fieldRange: ClosedRange<Double>

        var referenceIsAmbiguous: Bool { zeroDevices.count > 1 }

        /// The palette slot of a device: 0° is always the first.
        func colorSlot(_ device: String) -> Int {
            if isZeroDegrees(device) { return 0 }
            return 1 + (others.firstIndex(of: device) ?? 0) % 9
        }

        init(sample: C.SampleInfo, reads: [DatasetRead], settings: ThreeOmegaSampleComparison.Settings) {
            self.sample = sample
            self.reads = reads
            let devices = Set(reads.compactMap(\.device))
            zeroDevices = devices.filter(isZeroDegrees).sorted()
            reference = zeroDevices.count == 1 ? zeroDevices[0] : nil
            others = devices.subtracting(zeroDevices).sorted { (angle(of: $0) ?? .infinity, $0) < (angle(of: $1) ?? .infinity, $1) }
            let placed = reads.filter { $0.temperatureK != nil }
            clusters = ThreeOmegaSampleComparison.clusterByCondition(placed, settings: settings) {
                .init(temperatureK: $0.temperatureK ?? 0, currentA: 0, frequencyHz: nil, tieBreaker: $0.datasetID)
            }.sorted { mean($0.compactMap(\.temperatureK)) < mean($1.compactMap(\.temperatureK)) }
            unplaced = reads.filter { $0.temperatureK == nil }
            let fields = reads.flatMap { $0.outcomes.values.compactMap(\.sweep).flatMap(\.field) }
            let unit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(values: fields, sourceUnit: .tesla)
            fieldUnit = unit.symbol
            let shown = WorkbenchDisplayUnitSettings.convert(fields, for: .externalMagneticField, to: unit.symbol)
            fieldRange = (shown.min() ?? -1)...(shown.max() ?? 1)
        }
    }

    // MARK: One temperature

    private static func addRows(
        for cluster: [DatasetRead], facts: SampleFacts, views: [View],
        settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        let temperature = (mean(cluster.compactMap(\.temperatureK)) * 1000).rounded() / 1000
        // A Sample with only a 0° device has nothing to compare: its own device gets the rows, so it is accounted for.
        let alone: [String?] = facts.others.isEmpty ? [facts.reference].filter { $0 != nil } : []
        let devices: [String?] = facts.others.map { Optional($0) } + alone + (cluster.contains { $0.device == nil } ? [nil] : [])
        for harmonic in standardHarmonics {
            for device in devices {
                var row = C.CoverageRow(
                    sampleUID: facts.sample.uid, temperatureK: temperature, harmonic: harmonic, device: device,
                    referenceDevice: facts.reference, state: "", reason: "", figures: []
                )
                judge(&row, cluster: cluster, facts: facts, views: views, settings: settings, into: &output)
                output.coverage.append(row)
            }
        }
    }

    private static func judge(
        _ row: inout C.CoverageRow, cluster: [DatasetRead], facts: SampleFacts, views: [View],
        settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        let h = row.harmonic, device = row.device
        let nHarmonic = "\(h)ω"
        // Every device that takes part: the reference (or each device at 0° when that is ambiguous) and the compared one.
        let roles: Set<String?> = Set([facts.reference, device] + (facts.referenceIsAmbiguous ? facts.zeroDevices : []))
        func plays(_ r: DatasetRead) -> Bool { roles.contains(r.device) }

        // 1. A Dataset that could not be read, here or at a temperature it could not tell.
        let failed = facts.reads.filter { r in
            guard case .readFailure = r.outcome(h) else { return false }
            let here = cluster.contains { $0.datasetID == r.datasetID } || r.temperatureK == nil
            // A Dataset that names no device could be any of them.
            return here && (r.device == nil || plays(r))
        }
        if !failed.isEmpty {
            row.state = "readFailure"
            row.reason = failed.map { r in
                if case let .readFailure(why) = r.outcome(h) { return "\(r.datasetID): \(why)" }
                return r.datasetID
            }.joined(separator: " | ")
            return
        }
        // 2. Two columns could be the signal (#398).
        let ambiguous = cluster.filter { r in
            guard plays(r), case .ambiguous = r.outcome(h) else { return false }
            return true
        }
        if !ambiguous.isEmpty {
            row.state = "ambiguous"
            row.reason = ambiguous.map { r in
                if case let .ambiguous(why) = r.outcome(h) { return "\(r.datasetID): \(why)" }
                return r.datasetID
            }.joined(separator: " | ")
            return
        }
        if facts.referenceIsAmbiguous {
            row.state = "ambiguous"
            row.reason = "more than one device is at 0° (\(facts.zeroDevices.joined(separator: ", "))); none is picked as the reference"
            return
        }
        if let device, device == facts.reference {
            judgeAlone(&row, device: device, cluster: cluster, facts: facts, views: views, settings: settings, into: &output)
            return
        }
        if device == nil {
            row.state = "notComparable"
            row.reason = "a Dataset at this temperature names no device, so it cannot be compared with 0°"
            return
        }
        guard let reference = facts.reference, let device else {
            row.state = "missingReference"
            row.reason = "this Sample has no device at 0°; no other device is used as the reference"
            return
        }
        let ref = cluster.filter { $0.device == reference }
        let other = cluster.filter { $0.device == device }
        if ref.isEmpty {
            row.state = "missingReference"
            row.reason = "the 0° device (\(reference)) was not measured at this temperature; no other device is used as the reference"
            return
        }
        let refSweeps = ref.compactMap { $0.outcome(h).sweep }
        if refSweeps.isEmpty {
            row.state = "missingHarmonic"
            row.reason = "the 0° device (\(reference)) records no \(nHarmonic) at this temperature: " + missingWhy(ref, h)
            return
        }
        if other.isEmpty {
            row.state = "notComparable"
            row.reason = "\(device) was not measured at this temperature, within \(settings.temperatureToleranceK) K of the 0° device"
            return
        }
        let otherSweeps = other.compactMap { $0.outcome(h).sweep }
        if otherSweeps.isEmpty {
            row.state = "missingHarmonic"
            row.reason = "\(device) records no \(nHarmonic) at this temperature: " + missingWhy(other, h)
            return
        }
        // Sweeps are compared only at the same excitation current and frequency (the comparison's tolerances).
        let groups = ThreeOmegaSampleComparison.clusterByCondition(refSweeps + otherSweeps, settings: settings) {
            .init(temperatureK: 0, currentA: $0.currentRmsA, frequencyHz: $0.frequencyHz, tieBreaker: $0.datasetID)
        }.filter { g in g.contains { $0.device == reference } && g.contains { $0.device == device } }
        guard !groups.isEmpty else {
            row.state = "notComparable"
            row.reason = "the 0° and \(device) sweeps differ in excitation current or frequency beyond \(settings.currentRelativeTolerance * 100)% / \(settings.frequencyRelativeTolerance * 100)%: "
                + (refSweeps + otherSweeps).map { "\($0.device) \(currentText($0)) \(frequencyText($0))" }.joined(separator: "; ")
            return
        }
        var lacking: [String] = []
        for group in groups {
            let made = loopFigures(
                group: group, reference: reference, device: device, harmonic: h, facts: facts, views: views, settings: settings
            )
            output.figures += made.specs
            row.figures += made.specs.map(\.figure.id)
            lacking += made.withoutFit
        }
        let used = Set(groups.flatMap { $0.map(\.datasetID) })
        let left = (refSweeps + otherSweeps).filter { !used.contains($0.datasetID) }.map { "\($0.datasetID) (\($0.device), \(currentText($0)) \(frequencyText($0)))" }
        let skipped = (ref + other).filter { read in
            if case .sweep = read.outcome(h) { return false }
            return true
        }.map { "\($0.datasetID): \(missingWhy([$0], h))" }
        var notes: [String] = []
        if !left.isEmpty { notes.append("not drawn, at another current or frequency: " + left.joined(separator: "; ")) }
        if !skipped.isEmpty { notes.append("no \(nHarmonic) in: " + skipped.joined(separator: "; ")) }
        if views.contains(.fit), !lacking.isEmpty {
            row.state = "fitFailure"
            notes.insert("no high-field extrapolation for " + lacking.sorted().joined(separator: ", ")
                + " (too few high-field points); raw and processed are drawn, the fit view is not, and the window average does not stand in", at: 0)
        } else {
            row.state = "drawn"
        }
        row.reason = notes.joined(separator: " | ")
    }

    /// The only device of a Sample is at 0°: draw its loops alone, in the same views, and say plainly that nothing was compared.
    private static func judgeAlone(
        _ row: inout C.CoverageRow, device: String, cluster: [DatasetRead], facts: SampleFacts, views: [View],
        settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        let h = row.harmonic
        let mine = cluster.filter { $0.device == device }
        let sweeps = mine.compactMap { $0.outcome(h).sweep }
        guard !sweeps.isEmpty else {
            row.state = "missingHarmonic"
            row.reason = "the 0° device (\(device)) records no \(h)ω at this temperature: " + missingWhy(mine, h)
            return
        }
        let groups = ThreeOmegaSampleComparison.clusterByCondition(sweeps, settings: settings) {
            .init(temperatureK: 0, currentA: $0.currentRmsA, frequencyHz: $0.frequencyHz, tieBreaker: $0.datasetID)
        }
        for group in groups {
            let made = loopFigures(group: group, reference: device, device: device, harmonic: h, facts: facts, views: views, settings: settings)
            output.figures += made.specs
            row.figures += made.specs.map(\.figure.id)
        }
        row.state = "notComparable"
        row.reason = "only the 0° device (\(device)) was measured; there is nothing to compare it with. Its loops are drawn alone."
    }

    private static func missingWhy(_ reads: [DatasetRead], _ harmonic: Int) -> String {
        reads.map { r -> String in
            switch r.outcome(harmonic) {
            case let .missingHarmonic(why): return "\(r.datasetID): \(why)"
            case let .ambiguous(why), let .readFailure(why): return "\(r.datasetID): \(why)"
            case .sweep: return "\(r.datasetID): read"
            }
        }.joined(separator: " | ")
    }

    static func currentText(_ s: Sweep) -> String { String(format: "%.4g mA", s.currentRmsA * 1000) }
    static func frequencyText(_ s: Sweep) -> String { s.frequencyHz.map { String(format: "%.4g Hz", $0) } ?? "frequency not recorded" }

    // MARK: Datasets that could not be placed

    /// A Dataset that could not be read and has no temperature cannot be put under one: it is its own row per harmonic,
    /// so it is never counted as a measurement that is merely missing.
    private static func addUnplacedRows(facts: SampleFacts, into output: inout Output) {
        for read in facts.unplaced {
            for harmonic in standardHarmonics {
                guard case let .readFailure(why) = read.outcome(harmonic) else { continue }
                output.coverage.append(C.CoverageRow(
                    sampleUID: facts.sample.uid, temperatureK: nil, harmonic: harmonic, device: read.device,
                    referenceDevice: facts.reference, state: "readFailure",
                    reason: "\(read.datasetID): \(why) (its temperature is unknown, so it also holds back every temperature of its device)", figures: []
                ))
            }
        }
    }
}
