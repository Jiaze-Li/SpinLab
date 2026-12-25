import SpinLabDomain

/// What a 3ω field-sweep analysis needs of a standard Dataset, judged from its columns: a magnetic-field sweep axis, the
/// transverse voltage of 2ω (Y) or a higher order (X), the excitation current and a temperature.
extension ThreeOmegaStandardReader {
    static let noFieldSweep = "the data has no magnetic-field sweep axis"
    static let noHigherHarmonic = "no confirmed 2ω (Y) or higher (X) voltage; there is no approved method for 1ω alone"

    static func option(_ resolved: ResolvedMeasurement) -> DatasetAnalysisOption {
        var check = DatasetAnalysisOption.Check()
        check.require(noFieldSweep) { _ in _ = try resolved.requireUniqueColumn(fieldQuery) }
        var orders: [Int] = []
        // A table without mapped columns fails every lookup the same way: say it once.
        if resolved.isSemanticallyMapped {
            check.require { c in
                orders = try availableHarmonics(resolved).filter { $0 >= 2 }
                guard orders.isEmpty else { return }
                let waiting = unconfirmedVoltages(resolved)
                if waiting.isEmpty { c.missing.append(noHigherHarmonic) } else { c.confirmChannels(of: waiting, signal: "2ω or higher voltage") }
            }
            check.require { _ in _ = try excitationRmsAmpere(resolved) }
            check.require { _ in _ = try temperature(resolved) }
        }
        if check.missing.isEmpty, check.toConfirm.isEmpty {
            for n in orders {
                do {
                    _ = try ThreeOmegaStandardReader().read(resolved, harmonic: n)
                    check.signals.append(SignalComponent.signalName(harmonic: n))
                } catch ThreeOmegaStandardReadError.sameHarmonicTwice(let twice) {
                    check.toConfirm.append(ThreeOmegaStandardReadError.sameHarmonicTwice(twice).localizedDescription)
                } catch {
                    check.missing.append("\(n)ω: \((error as? SemanticColumnLookupError)?.reason ?? error.localizedDescription)")
                }
            }
        }
        return check.option("3ω field sweep", run: "analyze run, analyze figures or analyze extract --dataset \(resolved.identity.datasetID)")
    }

    /// Why this Dataset is no lock-in field sweep at all; nil when it is one, even if something else is missing in it.
    static func notAFieldSweep(_ resolved: ResolvedMeasurement) throws -> String? {
        if try resolved.matchingColumns(fieldQuery).isEmpty { return noFieldSweep }
        let recorded = try resolved.matchingColumns(voltageQuery).map(\.semantics) + resolved.columnsOnUnconfirmedChannels(voltageQuery)
        return recorded.contains { if case .order = $0.harmonic { true } else { false } } ? nil : noHigherHarmonic
    }

    /// Why no harmonic of a field sweep can be analysed.
    static func noHarmonicReason(_ resolved: ResolvedMeasurement) -> String {
        let waiting = unconfirmedVoltages(resolved)
        guard !waiting.isEmpty else { return noHigherHarmonic }
        var check = DatasetAnalysisOption.Check()
        check.confirmChannels(of: waiting, signal: "2ω or higher voltage")
        return check.toConfirm[0]
    }

    /// The harmonics (2ω and higher) whose signal is recorded on a channel nobody confirmed for this Sample, ascending.
    static func unconfirmedHarmonics(_ resolved: ResolvedMeasurement) -> [Int] {
        Set(unconfirmedVoltages(resolved).compactMap { if case let .order(n) = $0.harmonic { n } else { nil } }).sorted()
    }

    /// 2ω Y and higher-order X voltages on channels nobody confirmed for this Sample.
    private static func unconfirmedVoltages(_ resolved: ResolvedMeasurement) -> [MeasurementColumnSemantics] {
        resolved.columnsOnUnconfirmedChannels(voltageQuery).filter {
            guard case let .order(n) = $0.harmonic, n >= 2 else { return false }
            return $0.component == .carrying(harmonic: n)
        }
    }
}
