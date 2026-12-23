import SpinLabDomain

/// Whether one analysis can be done with one standard Dataset, judged from its columns only (#644). The confirmed
/// workflow name takes no part: it is for archiving and search. Each workflow states its own needs next to the code that
/// reads them, so the answer and the analysis cannot disagree.
struct DatasetAnalysisOption: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case available
        /// The data does not hold something the analysis needs.
        case missing
        /// The data may hold it, but a person has to confirm something first (`toConfirm`).
        case needsConfirmation
    }

    let analysis: String
    let state: State
    /// What can be analysed: harmonics (`2ω Y`, `3ω`) or channels (`ch1`).
    let signals: [String]
    let missing: [String]
    let toConfirm: [String]
    /// Where the analysis is done.
    let run: String

    init(analysis: String, signals: [String], missing: [String], toConfirm: [String], run: String) {
        self.analysis = analysis
        state = !signals.isEmpty ? .available : missing.isEmpty ? .needsConfirmation : .missing
        self.signals = signals
        self.missing = missing
        self.toConfirm = toConfirm
        self.run = run
    }

    /// The needs of one analysis, checked one by one so that everything missing is named, not only the first.
    struct Check {
        var signals: [String] = []
        var missing: [String] = []
        var toConfirm: [String] = []

        /// Runs one check: a missing thing is reported as missing, an open choice as something to confirm.
        mutating func require(_ missingText: String? = nil, _ body: (inout Check) throws -> Void) {
            do {
                try body(&self)
            } catch let error as SemanticColumnLookupError {
                if case .missingColumn = error { missing.append(missingText ?? error.reason) } else { toConfirm.append(error.reason) }
            } catch {
                missing.append(error.localizedDescription)
            }
        }

        /// A signal that is only on channels nobody confirmed for this Sample.
        mutating func confirmChannels(of columns: [MeasurementColumnSemantics], signal: String) {
            let channels = Set(columns.map(\.channelSlot)).sorted().joined(separator: ", ")
            toConfirm.append("the \(signal) is on channel \(channels), which is not confirmed for this Sample")
        }

        func option(_ analysis: String, run: String) -> DatasetAnalysisOption {
            DatasetAnalysisOption(analysis: analysis, signals: signals, missing: missing, toConfirm: toConfirm, run: run)
        }
    }
}
