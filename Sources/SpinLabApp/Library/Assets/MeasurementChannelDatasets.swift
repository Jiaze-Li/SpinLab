import Foundation
import SpinLabDomain

// MARK: - specs/03 K7 — one Dataset per channel
//
// Each channel of an RT file measured its own device, so a profile with `datasetPerChannel` makes one
// Dataset per confirmed channel that has data. A channel without any data (nothing connected) makes none
// and is reported. With several channels that have data, each one's device must be stated; it is never
// guessed from the channel number.

/// What one per-channel Dataset is: its identity among its Source's Datasets, and its device.
enum ChannelDataset {
    private static let slicePrefix = "channel="
    /// Measured on the unpatterned piece. The only file-level device that is true of every channel.
    static let wholePieceDevice = "wafer"

    static func sliceKey(_ channelID: String) -> String { slicePrefix + channelID }

    /// The channel of a per-channel Dataset; `nil` for any other Dataset.
    static func channelID(sliceKey: String?) -> String? {
        guard let sliceKey, sliceKey.hasPrefix(slicePrefix) else { return nil }
        return String(sliceKey.dropFirst(slicePrefix.count))
    }

    /// The device of one channel when several have data: its own, or "the whole piece" when the file
    /// says so. A specific device named once for the whole file cannot belong to several channels.
    static func device(of channel: EffectiveChannel, fileDevice: String?) -> String? {
        if let own = channel.device { return own }
        return fileDevice?.lowercased() == wholePieceDevice ? wholePieceDevice : nil
    }

    /// The conditions of that channel's Dataset: the Source's, with the device replaced by the channel's own
    /// when it has one. Without one, the file's device stands: such a Dataset exists only when the file says
    /// "the whole piece" or no other channel has data.
    static func conditions(
        _ source: [String: ContextConditionValue], channel: EffectiveChannel
    ) -> [String: ContextConditionValue] {
        var result = source
        if let own = channel.device {
            result[BuiltInConditionID.device] = ContextConditionValue(value: own, origin: .manual)
        }
        return result
    }
}

extension ChannelDataset {
    /// What a correction of one channel's Dataset changes.
    struct Correction {
        let before: EffectiveChannel
        let after: EffectiveChannel
        /// The Source's complete channel list afterwards.
        let sourceChannels: [EffectiveChannel]
        let changed: [String]
    }

    /// Only the Dataset's own channel and device can be corrected. What all Datasets of the file share
    /// (workflow, temperature, current) cannot be changed through one of them, and it cannot take the
    /// channel of a sibling Dataset.
    static func correction(
        of channelID: String, request: DatasetCorrectionRequest, current: MeasurementMappingContext, siblingChannelIDs: Set<String>
    ) throws -> Correction {
        let channels = current.effectiveChannels ?? []
        guard let old = channels.first(where: { $0.id == channelID }) else {
            throw StandardizationRejected(code: "target_changed", detail: "channel \(channelID) is no longer confirmed for this file")
        }
        let key = BuiltInConditionID.device
        let own = conditions(current.conditions, channel: old)
        let sharedChange = request.conditions.contains { $0.key != key && own[$0.key]?.value != $0.value }
        let workflowChange = request.workflowID.map { $0 != current.workflowID } ?? false
        guard !sharedChange, !workflowChange else {
            throw StandardizationRejected(
                code: "shared_information",
                detail: "this file has one dataset per channel; only the channel and device of a dataset can be corrected"
            )
        }
        if let requested = request.effectiveChannels, requested.count != 1 {
            throw StandardizationRejected(code: "signal_group_count", detail: "this dataset has exactly one channel")
        }
        let requested = request.effectiveChannels?.first
        var new = old
        new.id = requested?.id ?? old.id
        new.device = request.conditions[key] ?? requested?.device ?? old.device
        guard !siblingChannelIDs.contains(new.id) else {
            throw StandardizationRejected(code: "channel_taken", detail: "\(new.id) already has its own dataset from this file")
        }
        var changed: [String] = []
        if new.id != old.id { changed.append("effectiveChannels") }
        if conditions(current.conditions, channel: new)[key]?.value != own[key]?.value { changed.append("condition:\(key)") }
        return Correction(
            before: old, after: new,
            sourceChannels: (channels.filter { $0.id != old.id && $0.id != new.id } + [new]).sorted { $0.id < $1.id },
            changed: changed
        )
    }

    /// The confirmed facts as one channel's Dataset sees them.
    static func view(_ source: MeasurementMappingContext, channel: EffectiveChannel) -> MeasurementMappingContext {
        var result = source
        result.conditions = conditions(source.conditions, channel: channel)
        result.effectiveChannels = [channel]
        return result
    }
}

extension MeasurementStandardizer {
    /// One Dataset per confirmed channel with data; refused as a whole when two or more have data and one of
    /// their devices is not stated.
    static func standardizeChannels(
        measurement: LoadedMeasurement, profile: MeasurementMappingProfile, context: MeasurementMappingContext,
        channels: [EffectiveChannel], appliedAt: String
    ) throws -> [SlicedStandardizedDataset] {
        try MeasurementMappingSelector.preflight(measurement)
        let withData = channels.filter { rowsWithData(channel: $0.id, measurement: measurement, profile: profile) != 0 }
        guard !withData.isEmpty else {
            throw StandardizationRejected(
                code: "missing_required_signal",
                detail: "none of the confirmed channels (\(channels.map(\.id).joined(separator: ", "))) has any data"
            )
        }
        if withData.count > 1 {
            let fileDevice = context.conditions[BuiltInConditionID.device]?.value
            let unknown = withData.filter { ChannelDataset.device(of: $0, fileDevice: fileDevice) == nil }.map(\.id)
            guard unknown.isEmpty else {
                throw StandardizationRejected(
                    code: "channel_device_unknown",
                    detail: "the device measured on \(unknown.joined(separator: ", ")) is not stated"
                )
            }
        }
        return try withData.map {
            try standardizeChannel($0, measurement: measurement, profile: profile, context: context, appliedAt: appliedAt)
        }
    }

    /// The Dataset of one channel, made as if that channel were the Source's only one.
    static func standardizeChannel(
        _ channel: EffectiveChannel, measurement: LoadedMeasurement, profile: MeasurementMappingProfile,
        context: MeasurementMappingContext, appliedAt: String
    ) throws -> SlicedStandardizedDataset {
        let own = ChannelDataset.view(context, channel: channel)
        return SlicedStandardizedDataset(
            sliceKey: ChannelDataset.sliceKey(channel.id),
            dataset: try standardize(measurement: measurement, profile: profile, context: own, appliedAt: appliedAt),
            channelID: channel.id
        )
    }

    /// What the user should look at: a confirmed channel with no data, or with data in only some rows.
    /// Nothing is dropped or judged here.
    static func channelNotices(
        measurement: LoadedMeasurement, profile: MeasurementMappingProfile, context: MeasurementMappingContext
    ) -> [String] {
        guard profile.datasetPerChannel == true else { return [] }
        return (context.effectiveChannels ?? []).compactMap { channel in
            guard let rows = rowsWithData(channel: channel.id, measurement: measurement, profile: profile) else { return nil }
            if rows == 0 { return "\(channel.id) has no data (not connected?), so no dataset was made for it" }
            guard rows < measurement.rowCount else { return nil }
            return "\(channel.id) has data in only \(rows) of \(measurement.rowCount) rows; check the contact"
        }
    }

    /// Rows in which every required bridge column of the channel has a value. `nil` = the file has no such
    /// column, which standardization itself refuses with the column's name.
    private static func rowsWithData(
        channel: String, measurement: LoadedMeasurement, profile: MeasurementMappingProfile
    ) -> Int? {
        guard let number = MeasurementColumnSemantics.bridgeNumber(channelID: channel) else { return nil }
        let names = profile.columnMappings.compactMap { mapping -> String? in
            guard mapping.required, let template = mapping.match.bridgeTemplate else { return nil }
            return template.replacingOccurrences(of: MeasurementMappingProfile.channelPlaceholder, with: String(number))
        }
        let columns = names.compactMap { name in measurement.signals.first { $0.rawLabel == name } }
        guard !names.isEmpty, columns.count == names.count else { return nil }
        return (0..<measurement.rowCount).filter { row in columns.allSatisfy { $0.values[row].isFinite } }.count
    }
}
