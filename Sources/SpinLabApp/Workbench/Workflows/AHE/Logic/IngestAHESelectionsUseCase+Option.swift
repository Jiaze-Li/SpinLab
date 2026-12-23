import SpinLabDomain

/// What an AHE analysis needs of a standard Dataset, judged from its columns: a magnetic-field sweep axis and the DC Hall
/// resistance of a confirmed channel.
extension IngestAHESelectionsUseCase {
    static func option(_ resolved: ResolvedMeasurement) -> DatasetAnalysisOption {
        var check = DatasetAnalysisOption.Check()
        check.require("the data has no magnetic-field sweep axis") { _ in
            guard try resolved.requireUniqueColumn(fieldQuery).canonicalUnit == .magneticField(.tesla) else {
                throw LibraryAssetError.invalidPayload("the magnetic field is not in tesla")
            }
        }
        if resolved.isSemanticallyMapped {
            var channels: [String] = []
            check.require { c in
                let columns = try resolved.matchingColumns(hallQuery(channel: nil))
                guard columns.isEmpty else {
                    channels = Set(columns.map(\.semantics.channelSlot)).sorted()
                    return
                }
                let waiting = resolved.columnsOnUnconfirmedChannels(hallQuery(channel: nil))
                if waiting.isEmpty { c.missing.append("the data has no DC Hall resistance (Rxy)") } else { c.confirmChannels(of: waiting, signal: "DC Hall resistance") }
            }
            if check.missing.isEmpty, check.toConfirm.isEmpty {
                for channel in channels {
                    check.require { c in
                        guard try resolved.requireUniqueColumn(hallQuery(channel: channel)).canonicalUnit == .resistance(.ohm) else {
                            throw LibraryAssetError.invalidPayload("the Hall resistance of \(channel) is not in ohm")
                        }
                        c.signals.append(channel)
                    }
                }
            }
        }
        return check.option("AHE", run: "the AHE page of the Workbench, which lists files confirmed as AHE")
    }
}
