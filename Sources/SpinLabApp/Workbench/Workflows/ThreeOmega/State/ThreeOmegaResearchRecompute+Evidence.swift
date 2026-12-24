import Foundation

/// The evidence part of `analyze recompute` (#692): number, unit, device, temperature, current and frequency of one item against
/// the Dataset it names, with the numbers a save would fill in (`ThreeOmegaResearchEvidence.number`).
extension ThreeOmegaResearchRecompute {
    typealias Evidence = ThreeOmegaResearchEvidence

    /// The names of the window average in evidence: `WA` (the `method` column of `analyze extract`) or its full name.
    static func isWindowAverage(_ method: String?) -> Bool { ["wa", "window average"].contains(method?.lowercased()) }

    static func compare(_ evidence: ResearchEvidence, datasetIDs ids: [String], reads: [Figures.DatasetRead], basis: String, into report: inout Report) {
        let location = "evidence \(evidence.id)"
        // An item without a value records no number; its conditions are still checked when SpinLab can read them.
        func notCompared(_ text: String) { if evidence.value != nil { report.notCompared.append(text) } }
        guard let quantity = evidence.quantity.flatMap(Evidence.Quantity.init(rawValue:)), let harmonic = evidence.harmonic else {
            notCompared("Evidence \(evidence.id): \(evidence.quantity ?? "no quantity") is not a number SpinLab recomputes (R_AHE or Hc of one harmonic).")
            return
        }
        guard ids.count == 1, let datasetID = ids.first else {
            notCompared("Evidence \(evidence.id) combines \(ids.count) Datasets; how they were combined is not recorded, so it is not recomputed.")
            return
        }
        let byWindowAverage = isWindowAverage(evidence.method)
        guard evidence.method == nil || evidence.method == "HFE" || (byWindowAverage && quantity == .rahe) else {
            notCompared("Evidence \(evidence.id) gives \(quantity.rawValue) by method \(evidence.method ?? ""); only HFE numbers and the window average of R_AHE are recomputed.")
            return
        }
        let method: Evidence.Method? = quantity == .hc ? nil : byWindowAverage ? .wa : .hfe
        let label = "\(quantity.rawValue)(\(harmonic)ω)" + (byWindowAverage ? " (window average)" : "")
        // What an agent typed may be a slip of the pen or the number of another run; only SpinLab's own number shows a changed computation.
        let note = evidence.computed == nil && basis == "sameRevision"
            ? "The agent entered this number, so it may have been copied wrong; this does not show that the computation changed." : nil
        func changed(_ what: String, _ recorded: Double?, _ now: Double?, _ recordedText: String? = nil, _ nowText: String? = nil, note: String? = nil) {
            let relative = recorded == nil && now == nil ? nil : difference(recorded: recorded, recomputed: now)
            report.changes.append(Change(
                location: location, quantity: what, datasetID: datasetID, recorded: recorded, recomputed: now, recordedText: recordedText,
                recomputedText: nowText, relativeDifference: relative.flatMap { $0.isFinite ? $0 : nil }, basis: basis, note: note
            ))
        }

        let number: Evidence.Number
        switch Evidence.number(quantity, method: method, harmonic: harmonic, read: reads.first { $0.datasetID == datasetID }) {
        case let .notComputable(why):
            notCompared("Evidence \(evidence.id): not a number SpinLab computes (\(why)).")
            return
        case let .absent(why):
            report.checked.evidence += 1
            if let value = evidence.value { changed(label, value, nil, nil, "does not exist now: \(why)", note: note) }
            return
        case let .number(found): number = found
        }
        report.checked.evidence += 1

        // Unit and value. A known multiple (mΩ, mT) is converted; the bare number is never compared as if it were in Ω or T.
        func mismatch(_ item: String, _ recorded: String, _ actual: String?) {
            report.mismatches.append(.init(location: location, item: item, datasetID: datasetID, recorded: recorded, actual: actual))
        }
        if let value = evidence.value {
            let sameBareNumber = difference(recorded: value, recomputed: number.value) == nil
            switch (evidence.unit, evidence.unit.flatMap { factor($0, to: quantity) }) {
            case (nil, _):
                report.notCompared.append("Evidence \(evidence.id): no unit is recorded, so its value (\(value)) cannot be compared with \(number.value) \(number.unit).")
            case let (unit?, factor?):
                let converted = value * factor
                if difference(recorded: converted, recomputed: number.value) == nil { break }
                if factor != 1, sameBareNumber {
                    mismatch("unit", unit, number.unit)
                } else {
                    var why = note
                    if let twin = other(quantity, method: method, harmonic: harmonic, equalTo: converted, not: datasetID, in: reads) {
                        why = [note, "It is the number of Dataset \(twin)."].compactMap { $0 }.joined(separator: " ")
                    }
                    changed(label, converted, number.value, factor == 1 ? nil : "\(value) \(unit)", note: why)
                }
            case let (unit?, nil):
                mismatch("unit", unit, number.unit)
                if !sameBareNumber { report.notCompared.append("Evidence \(evidence.id): its value (\(value) \(unit)) cannot be compared with \(number.value) \(number.unit).") }
            }
        }

        // Conditions. SpinLab wrote them exactly and an agent may have rounded them. After a revision they are the new data's.
        for wrong in Evidence.conditions(evidence, number, exact: evidence.computed != nil) {
            let name = wrong.what.replacingOccurrences(of: "the ", with: "")
            if wrong.now == nil, evidence.computed == nil {
                report.notCompared.append("Evidence \(evidence.id): \(wrong.what) (\(wrong.recorded)) cannot be checked, the Dataset does not record it.")
            } else if evidence.computed != nil || basis == "revisedDataset" {
                changed(name, wrong.recordedNumber, wrong.nowNumber, wrong.recorded, wrong.now ?? "not recorded")
            } else {
                mismatch(name, wrong.recorded, wrong.now)
            }
        }
        if let signal = evidence.computed?.signal, signal != number.computed.signal { changed("signal", nil, nil, signal, number.computed.signal) }
    }

    /// Another Dataset of the update that gives this very number: the item then names the wrong one of two repeats.
    private static func other(
        _ quantity: Evidence.Quantity, method: Evidence.Method?, harmonic: Int, equalTo value: Double, not datasetID: String, in reads: [Figures.DatasetRead]
    ) -> String? {
        reads.first { read in
            guard read.datasetID != datasetID, case let .number(number) = Evidence.number(quantity, method: method, harmonic: harmonic, read: read) else { return false }
            return difference(recorded: value, recomputed: number.value) == nil
        }?.datasetID
    }

    /// What a value in `unit` is multiplied by to be in Ω or T; nil for a unit that is not one of the quantity.
    static func factor(_ unit: String, to quantity: Evidence.Quantity) -> Double? {
        let plain = unit.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "µ", with: "μ").replacingOccurrences(of: "\u{2126}", with: "Ω")
        let known: [String: Double] = switch quantity {
        case .rahe: ["Ω": 1, "ohm": 1, "Ohm": 1, "mΩ": 1e-3, "mohm": 1e-3, "mOhm": 1e-3, "μΩ": 1e-6, "uΩ": 1e-6, "uohm": 1e-6, "uOhm": 1e-6, "nΩ": 1e-9, "kΩ": 1e3]
        case .hc: ["T": 1, "mT": 1e-3, "μT": 1e-6, "uT": 1e-6, "Oe": 1e-4, "kOe": 0.1, "G": 1e-4, "kG": 0.1]
        }
        return known[plain]
    }
}
