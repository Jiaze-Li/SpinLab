import SpinLabDomain

/// What an RT curve needs of a standard Dataset, judged from its columns: a temperature sweep axis and the linear (DC or
/// 1ω) longitudinal resistance of a confirmed channel.
extension AnalyzeRTWorkflowUseCase {
    static func option(_ resolved: ResolvedMeasurement) -> DatasetAnalysisOption {
        var check = DatasetAnalysisOption.Check()
        check.require("the data has no temperature sweep axis") { _ in _ = try resolved.requireUniqueColumn(temperatureQuery) }
        if resolved.isSemanticallyMapped {
            var channels: [String] = []
            check.require { c in
                let columns = try resolved.matchingColumns(resistanceQuery(channel: nil)).filter { isLinear($0.semantics.harmonic) }
                guard columns.isEmpty else {
                    channels = Set(columns.map(\.semantics.channelSlot)).sorted()
                    return
                }
                let waiting = resolved.columnsOnUnconfirmedChannels(resistanceQuery(channel: nil)).filter { isLinear($0.harmonic) }
                if waiting.isEmpty { c.missing.append("the data has no DC or 1ω longitudinal resistance (Rxx)") } else { c.confirmChannels(of: waiting, signal: "longitudinal resistance") }
            }
            if check.missing.isEmpty, check.toConfirm.isEmpty {
                for channel in channels {
                    check.require { c in
                        _ = try columns(resolved, channel: channel)
                        c.signals.append(channel)
                    }
                }
            }
        }
        return check.option("RT", run: "the RT page of the Workbench, which lists files confirmed as RT")
    }
}
