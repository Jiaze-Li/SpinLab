import Foundation
import SpinLabDomain

/// The grouping and the coverage of the batch figures. For every Sample, temperature (Datasets at the same temperature, the
/// comparison's tolerance) and harmonic there is one row. A group of loops is every device of the Sample at that temperature
/// and the same excitation current and frequency; it gets a figure when two devices are in it. Nothing is interpolated and
/// loops at other conditions are never overlaid. A combination that is not drawn says why.
extension ThreeOmegaStandardFigureSet {

    /// Draws everything the selection allows and accounts for everything it does not.
    ///
    /// Order of the reasons for one row, because a failure is never reported as something missing (#585): a Dataset that
    /// could not be read, then an ambiguous channel (#398), then a missing harmonic, then no comparable condition. A row with
    /// a failure draws nothing: drawn from the rest it would look complete.
    static func build(
        samples: [C.SampleInfo], reads: [DatasetRead], request: Request = Request(),
        settings: ThreeOmegaSampleComparison.Settings = ThreeOmegaSampleComparison.Settings()
    ) -> Output {
        var output = Output()
        let everyFacts = samples.sorted(by: { $0.uid < $1.uid }).compactMap { sample -> SampleFacts? in
            let own = reads.filter { $0.sampleUID == sample.uid }.sorted { $0.datasetID < $1.datasetID }
            return own.isEmpty ? nil : SampleFacts(sample: sample, reads: own, settings: settings)
        }
        let measured = ThreeOmegaMeasuredCondition.all(of: everyFacts, settings: settings)
        for facts in everyFacts {
            for (index, cluster) in facts.clusters.enumerated() {
                let conditions = (measured[facts.sample.uid] ?? []).filter { $0.cluster == index }
                addRows(for: cluster, conditions: conditions, facts: facts, request: request, settings: settings, into: &output)
            }
            addUnplacedRows(facts: facts, into: &output)
            if request.versusTemperature { addVersusTemperature(facts: facts, settings: settings, into: &output) }
            if facts.zeroDevices.count > 1 {
                output.notes.append("Sample \(facts.sample.name): more than one device is at 0° (\(facts.zeroDevices.joined(separator: ", "))); the first keeps the 0° colour.")
            }
        }
        output.figures.sort { sortKey($0.figure) < sortKey($1.figure) }
        output.coverage.sort { sortKey($0) < sortKey($1) }
        return output
    }

    private static func sortKey(_ f: C.Figure) -> String {
        [f.sampleUID, f.kind, String(f.harmonic), String(format: "%09.3f", f.temperatureK ?? -1), (f.devices ?? [f.device ?? ""]).joined(separator: ","), f.view, f.id].joined(separator: "|")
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
        /// Devices other than the first at 0°, by angle (a device with no readable angle last).
        var others: [String]
        /// Datasets with a known temperature, in clusters of the same temperature (the comparison's tolerance).
        var clusters: [[DatasetRead]]
        var unplaced: [DatasetRead]
        var fieldUnit: String
        var fieldRange: ClosedRange<Double>

        /// The palette slot of a device: the first at 0° is always the first colour, whatever else is measured.
        func colorSlot(_ device: String) -> Int {
            if device == zeroDevices.first { return 0 }
            return 1 + (others.firstIndex(of: device) ?? 0) % 9
        }

        init(sample: C.SampleInfo, reads: [DatasetRead], settings: ThreeOmegaSampleComparison.Settings) {
            self.sample = sample
            self.reads = reads
            let devices = Set(reads.compactMap(\.device))
            zeroDevices = devices.filter(isZeroDegrees).sorted()
            reference = zeroDevices.count == 1 ? zeroDevices[0] : nil
            others = devices.subtracting(zeroDevices.prefix(1)).sorted { (angle(of: $0) ?? .infinity, $0) < (angle(of: $1) ?? .infinity, $1) }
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
        for cluster: [DatasetRead], conditions: [ThreeOmegaMeasuredCondition], facts: SampleFacts, request: Request,
        settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        let temperature = (mean(cluster.compactMap(\.temperatureK)) * 1000).rounded() / 1000
        let devices = Array(Set(cluster.compactMap(\.device))).sorted { (angle(of: $0) ?? .infinity, $0) < (angle(of: $1) ?? .infinity, $1) }
        for harmonic in standardHarmonics {
            var row = C.CoverageRow(
                sampleUID: facts.sample.uid, temperatureK: temperature, harmonic: harmonic, device: nil, referenceDevice: nil,
                devices: devices, state: "", reason: "", figures: []
            )
            judge(&row, cluster: cluster, conditions: conditions, facts: facts, request: request, settings: settings, into: &output)
            output.coverage.append(row)
        }
    }

    private static func judge(
        _ row: inout C.CoverageRow, cluster: [DatasetRead], conditions: [ThreeOmegaMeasuredCondition], facts: SampleFacts, request: Request,
        settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        let h = row.harmonic
        let nHarmonic = "\(h)ω"
        // 1. A Dataset that could not be read, here or at a temperature it could not tell.
        let failed = facts.reads.filter { r in
            guard case .readFailure = r.outcome(h) else { return false }
            return cluster.contains { $0.datasetID == r.datasetID } || r.temperatureK == nil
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
            if case .ambiguous = r.outcome(h) { return true }
            return false
        }
        if !ambiguous.isEmpty {
            row.state = "ambiguous"
            row.reason = ambiguous.map { r in
                if case let .ambiguous(why) = r.outcome(h) { return "\(r.datasetID): \(why)" }
                return r.datasetID
            }.joined(separator: " | ")
            return
        }
        let (named, unnamed) = (cluster.filter { $0.device != nil }, cluster.filter { $0.device == nil })
        let sweeps = named.compactMap { $0.outcome(h).sweep }
        let namedNote = unnamed.isEmpty ? "" : " | not drawn, no device named: " + unnamed.map(\.datasetID).joined(separator: ", ")
        if sweeps.isEmpty {
            row.state = named.isEmpty ? "notComparable" : "missingHarmonic"
            row.reason = named.isEmpty ? "no Dataset at this temperature names a device, so none can be compared" + namedNote
                : "no device records \(nHarmonic) at this temperature: " + missingWhy(named, h)
            return
        }
        // Sweeps are compared only at the same excitation current and frequency (the comparison's tolerances).
        let comparable = conditions.filter { Set($0.only(harmonic: h).sweeps.map(\.device)).count >= 2 }
        let missing = named.filter { $0.outcome(h).sweep == nil }
        guard !comparable.isEmpty else {
            let measured = Array(Set(sweeps.map(\.device))).sorted()
            if measured.count == 1 {
                row.state = missing.isEmpty ? "notComparable" : "missingHarmonic"
                row.reason = missing.isEmpty
                    ? "only one device (\(measured[0])) was measured at this temperature; there is nothing to compare it with" + namedNote
                    : "only \(measured[0]) records \(nHarmonic) at this temperature; the others do not: " + missingWhy(missing, h) + namedNote
            } else {
                row.state = "notComparable"
                row.reason = "the devices differ in excitation current or frequency beyond \(settings.currentRelativeTolerance * 100)% / \(settings.frequencyRelativeTolerance * 100)%, so no loops are overlaid: "
                    + sweeps.map { "\($0.device) \(currentText($0)) \(frequencyText($0))" }.joined(separator: "; ") + namedNote
            }
            return
        }
        var lacking: [String] = []
        for group in comparable {
            let made = loopFigures(of: group, harmonic: h, facts: facts, request: request, fitOverlay: ThreeOmegaStandardFitView.overlay)
            output.figures += made.specs
            row.figures += made.specs.map(\.figure.id)
            lacking += made.withoutFit
        }
        let used = Set(comparable.flatMap { $0.only(harmonic: h).sweeps.map(\.datasetID) })
        let left = sweeps.filter { !used.contains($0.datasetID) }.map { "\($0.datasetID) (\($0.device), \(currentText($0)) \(frequencyText($0)))" }
        var notes: [String] = []
        if !left.isEmpty { notes.append("not drawn, no second device at its current and frequency: " + left.joined(separator: "; ")) }
        if !missing.isEmpty { notes.append("no \(nHarmonic) in: " + missingWhy(missing, h)) }
        if !unnamed.isEmpty { notes.append("not drawn, no device named: " + unnamed.map(\.datasetID).joined(separator: ", ")) }
        if request.views.contains(.fit), !lacking.isEmpty {
            row.state = "fitFailure"
            notes.insert("no high-field extrapolation for " + lacking.sorted().joined(separator: ", ")
                + "; the fit view is not drawn, the window average does not stand in", at: 0)
        } else {
            row.state = "drawn"
        }
        row.reason = notes.joined(separator: " | ")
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
                    referenceDevice: nil, devices: read.device.map { [$0] }, state: "readFailure",
                    reason: "\(read.datasetID): \(why) (its temperature is unknown, so it also holds back every temperature of its device)", figures: []
                ))
            }
        }
    }
}
