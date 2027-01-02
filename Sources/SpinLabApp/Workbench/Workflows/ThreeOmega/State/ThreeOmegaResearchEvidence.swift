import Foundation
import SpinLabDomain

/// #692: the 3ω numbers of a research update, computed from the Dataset an evidence item names. The one place that turns "this
/// Dataset, this harmonic, R_AHE by HFE or WA, or Hc" into a number with its unit and measured conditions: a save fills the
/// evidence with it (`Filling`) and `analyze recompute` compares a stored update with it. The Datasets are read and the loops
/// extracted exactly as `analyze extract` does (`ThreeOmegaStandardFigureRun.load`); there is no calculation here.
enum ThreeOmegaResearchEvidence {
    typealias Figures = ThreeOmegaStandardFigureSet

    enum Quantity: String, Sendable {
        case rahe = "R_AHE", hc = "Hc"
        var unit: String { self == .rahe ? "Ω" : "T" }
    }

    enum Method: String, Sendable { case hfe = "HFE", wa = "WA" }

    struct Number: Equatable, Sendable {
        var value: Double
        var unit: String
        var device: String?
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var revision: Int
        var computed: ResearchEvidenceComputation
    }

    enum Answer: Equatable, Sendable {
        case number(Number)
        /// The number is one SpinLab computes, and this Dataset does not give it.
        case absent(String)
        /// SpinLab has no approved calculation for it.
        case notComputable(String)
    }

    // MARK: One number

    /// `method` is for R_AHE only. HFE never stands in for WA or the reverse.
    static func number(_ quantity: Quantity, method: Method?, harmonic: Int, read: Figures.DatasetRead?) -> Answer {
        if let other = scope(read, harmonic: harmonic) { return other }
        guard let read else { return .notComputable(notASweep) }
        guard Figures.standardHarmonics.contains(harmonic) else {
            return read.declaredHarmonics.contains(harmonic)
                ? .notComputable("\(quantity.rawValue)(\(harmonic)ω) is above the harmonics SpinLab computes (1ω, 2ω, 3ω)")
                : .absent(Figures.DatasetRead.noSignal(harmonic: harmonic, declared: read.declaredHarmonics))
        }
        let sweep: Figures.Sweep
        switch read.outcome(harmonic) {
        case let .sweep(found): sweep = found
        case let .missingHarmonic(why): return .absent(read.unconfirmedHarmonics.contains(harmonic) ? waiting([harmonic]) : why)
        case let .ambiguous(why), let .readFailure(why): return .absent(why)
        }
        guard let extraction = sweep.extraction else { return .absent("the loop was not extracted") }
        let (value, tool): (Double?, ThreeOmegaLoopExtraction.Outcome)
        switch (quantity, method) {
        case (.hc, _): (value, tool) = (extraction.hcT, extraction.outcomes.hc)
        case (.rahe, .wa): (value, tool) = (extraction.raheWAOhm, extraction.outcomes.wa)
        case (.rahe, _): (value, tool) = (extraction.raheHFEOhm, extraction.outcomes.hfe)
        }
        guard let value else { return .absent(tool.reason ?? "the value is not finite") }
        return .number(Number(
            value: value, unit: quantity.unit, device: sweep.device.isEmpty ? nil : sweep.device, temperatureK: sweep.temperatureK,
            currentRmsA: sweep.currentRmsA, frequencyHz: sweep.frequencyHz, revision: sweep.revision,
            computed: .init(signal: signal(quantity, sweep: sweep), algorithm: ThreeOmegaAlgorithm.version)
        ))
    }

    private static let notASweep = "the Dataset is not a 3ω field sweep"

    private static func waiting(_ harmonics: [Int]) -> String {
        "\(harmonics.map(SignalComponent.signalName).joined(separator: ", ")) is recorded on a channel that is not confirmed for this Sample; confirm the channel in the Library first"
    }

    /// Why nothing can be said about any number of this Dataset; nil when it is a sweep SpinLab analyses. Without a harmonic it
    /// speaks for the whole Dataset.
    static func scope(_ read: Figures.DatasetRead?, harmonic: Int?) -> Answer? {
        guard let read, !read.isOtherMeasurement else { return .notComputable(notASweep) }
        if let failure = read.failure { return .absent("the Dataset cannot be read: \(failure)") }
        guard !read.declaredHarmonics.contains(where: { $0 >= 2 }) else { return nil }
        if !read.unconfirmedHarmonics.isEmpty { return .absent(waiting(read.unconfirmedHarmonics)) }
        guard read.declaredHarmonics.contains(1) else { return .absent(ThreeOmegaStandardReader.noHigherHarmonic) }
        // Only 1ω is recorded: there is no approved method for it alone. A higher harmonic is simply not there.
        guard let harmonic, harmonic != 1 else { return .notComputable(ThreeOmegaStandardReader.noHigherHarmonic) }
        return .absent(Figures.DatasetRead.noSignal(harmonic: harmonic, declared: read.declaredHarmonics))
    }

    /// The signal a number was read from. R_AHE(1ω) reads the Hall resistance of the instrument when the file has one; Hc(1ω)
    /// always reads the voltage.
    private static func signal(_ quantity: Quantity, sweep: Figures.Sweep) -> String {
        if quantity == .rahe, sweep.hallFromInstrument { return "1ω Rxy (instrument)" }
        return "\(sweep.harmonic)ω \(SignalComponent.carrying(harmonic: sweep.harmonic).rawValue.uppercased())"
    }

    // MARK: Names

    /// Other spellings of the two quantities, without case, spaces and punctuation. A fixed list: such a name is refused with the
    /// right one, so a number SpinLab computes cannot pass as one it does not.
    private static let aliases: [String: Quantity] = {
        let rahe = ["rahe", "ahe", "rah", "rxyahe", "raherxy", "rahehfe", "rahewa", "anomaloushallresistance", "anomaloushall", "ahr"]
        let hc = ["hc", "coercivefield", "coercivity", "coercive", "mu0hc", "u0hc", "hcoercive"]
        var out: [String: Quantity] = [:]
        for (names, quantity) in [(rahe, Quantity.rahe), (hc, .hc)] {
            for name in names {
                out[name] = quantity
                for n in 1...3 { for mark in ["ω", "w", "omega"] { out["\(name)\(n)\(mark)"] = quantity; out["\(n)\(mark)\(name)"] = quantity } }
            }
        }
        return out
    }()

    static func alias(_ name: String) -> Quantity? {
        let plain = name.lowercased().replacingOccurrences(of: "µ", with: "u").replacingOccurrences(of: "μ", with: "u").replacingOccurrences(of: "₀", with: "0")
        return aliases[String(plain.filter { $0.isLetter || $0.isNumber })]
    }

    // MARK: Filling a draft

    /// What a save asks (`ResearchEvidenceFilling`): each item filled, refused with every reason, or left as not computed here.
    struct Filling: ResearchEvidenceFilling {
        /// Where the results of the analysis tools are kept (nil: SpinLab's own data folder).
        var toolResultsFolder: URL?

        func outcomes(for evidence: [ResearchEvidence], rootURL: URL, assets: LibraryAssetService) throws -> [ResearchEvidenceOutcome] {
            // Only the Datasets of items that name one of the quantities are read, all of them once.
            let asked = Set(evidence.filter { Self.named($0) != nil }.compactMap(Self.oneDataset))
            var reads: [String: Figures.DatasetRead] = [:]
            var unreadable: [String: String] = [:]
            if !asked.isEmpty {
                let loaded = try ThreeOmegaStandardFigureRun.load(
                    selection: .init(datasetIDs: asked.sorted()), rootURL: rootURL, service: assets, extractions: true
                )
                for read in loaded.reads { reads[read.datasetID] = read }
                for item in loaded.inputs.items where item.status == "failed" {
                    if let id = item.datasetID, reads[id] == nil { unreadable[id] = item.reasons.joined(separator: "; ") }
                }
            }
            return evidence.map { item in
                guard Self.named(item) != nil, let datasetID = Self.oneDataset(item) else { return .notComputable }
                if let why = unreadable[datasetID] { return .refused(["the Dataset cannot be read: \(why)"]) }
                return Self.outcome(item, read: reads[datasetID])
            }
        }

        private static func oneDataset(_ item: ResearchEvidence) -> String? {
            let ids = Set(item.datasets.map(\.id))
            return ids.count == 1 ? ids.first : nil
        }

        private static func named(_ item: ResearchEvidence) -> Quantity? {
            item.quantity.flatMap { Quantity(rawValue: $0) ?? ThreeOmegaResearchEvidence.alias($0) }
        }

        static func outcome(_ item: ResearchEvidence, read: Figures.DatasetRead?) -> ResearchEvidenceOutcome {
            guard let name = item.quantity, let quantity = named(item) else { return .notComputable }
            switch scope(read, harmonic: item.harmonic) {
            case .notComputable: return .notComputable
            case let .absent(why): return .refused([why])
            case .number, nil: break
            }
            var problems: [String] = []
            if name != quantity.rawValue { problems.append("quantity \"\(name)\" is written \(quantity.rawValue)") }
            var method: Method?
            switch quantity {
            case .rahe:
                method = item.method.flatMap(Method.init(rawValue:))
                if method == nil {
                    problems.append((item.method.map { "method \"\($0)\" is not one SpinLab computes" } ?? "R_AHE needs its method") + ": write HFE (high-field extrapolation) or WA (window average)")
                }
            case .hc:
                if let given = item.method { problems.append("Hc has one method (the midpoint crossing), so leave method out (it says \"\(given)\")") }
            }
            if item.harmonic == nil { problems.append("the harmonic is missing: write 1, 2 or 3") }
            guard problems.isEmpty, let harmonic = item.harmonic else { return .refused(problems) }
            let label = "\(quantity.rawValue)(\(harmonic)ω)" + (method.map { " by \($0.rawValue)" } ?? "")
            switch number(quantity, method: method, harmonic: harmonic, read: read) {
            case .notComputable: return .notComputable
            case let .absent(why): return .refused(["\(label) does not exist: \(why)"])
            case let .number(number):
                let wrong = disagreements(item, with: number, label: label)
                guard wrong.isEmpty else { return .refused(wrong) }
                return .filled(filled(item, with: number))
            }
        }

        private static func filled(_ item: ResearchEvidence, with number: Number) -> ResearchEvidence {
            var item = item
            (item.value, item.unit, item.device) = (number.value, number.unit, number.device)
            (item.temperatureK, item.currentRmsA, item.frequencyHz) = (number.temperatureK, number.currentRmsA, number.frequencyHz)
            item.datasets = item.datasets.map { .init(id: $0.id, revision: number.revision) }
            item.computed = number.computed
            return item
        }

        /// What the draft says that SpinLab reads differently, each with both values. A field the draft leaves out is no disagreement.
        private static func disagreements(_ item: ResearchEvidence, with number: Number, label: String) -> [String] {
            var out: [String] = []
            func differs(_ what: String, _ written: String, _ read: String) {
                out.append("\(what) is \(written) in the draft and \(read) in SpinLab; correct it or leave it out, SpinLab writes it")
            }
            if let unit = item.unit, unit != number.unit { differs("the unit of \(label)", unit, number.unit) }
            if let value = item.value, !ResearchEvidenceTolerance.sameValue(value, number.value) {
                differs(label, "\(value) \(item.unit ?? "(no unit)")", "\(number.value) \(number.unit)")
            }
            for ref in item.datasets { if let revision = ref.revision, revision != number.revision { differs("the revision of Dataset \(ref.id)", "\(revision)", "\(number.revision)") } }
            for wrong in conditions(item, number, exact: false) { differs(wrong.what, wrong.recorded, wrong.now ?? "not recorded") }
            return out
        }
    }

    // MARK: Conditions

    struct Disagreement: Equatable, Sendable {
        var what: String
        var recorded: String
        /// nil when the Dataset does not record it.
        var now: String?
        var recordedNumber: Double?
        var nowNumber: Double?
    }

    static func device(_ name: String) -> String { SampleDeviceKey(conditionText: name)?.canonical ?? name }

    /// The device, temperature, current and frequency an item states and the Dataset does not have. `exact` is for conditions
    /// SpinLab wrote itself; what an agent wrote may be rounded (`ResearchEvidenceTolerance`).
    static func conditions(_ item: ResearchEvidence, _ number: Number, exact: Bool) -> [Disagreement] {
        typealias Same = (Double, Double) -> Bool
        var out: [Disagreement] = []
        if let device = item.device, number.device.map({ Self.device($0) == Self.device(device) }) != true {
            out.append(.init(what: "the device", recorded: device, now: number.device))
        }
        func check(_ what: String, _ recorded: Double?, _ now: Double?, _ unit: String, _ same: Same) {
            guard let recorded else { return }
            if let now, same(recorded, now) { return }
            func text(_ value: Double) -> String { (exact ? "\(value)" : String(format: "%.6g", value)) + " \(unit)" }
            out.append(.init(what: what, recorded: text(recorded), now: now.map(text), recordedNumber: recorded, nowNumber: now))
        }
        let temperature: Same = exact ? ResearchEvidenceTolerance.sameValue : ResearchEvidenceTolerance.sameTemperature
        let condition: Same = exact ? ResearchEvidenceTolerance.sameValue : ResearchEvidenceTolerance.sameCondition
        check("the temperature", item.temperatureK, number.temperatureK, "K", temperature)
        check("the current", item.currentRmsA, number.currentRmsA, "A", condition)
        check("the frequency", item.frequencyHz, number.frequencyHz, "Hz", condition)
        return out
    }
}
