import Foundation

// MARK: - Run trace

extension AFMProcessingConfiguration {
    /// The channel and processing settings as a run trace records them, under the names a saved manifest uses.
    var runTraceParams: [String: String] {
        [
            "channelID": activeChannelID,
            "surfaceLevel": surfaceLevel.rawValue,
            "lineFlatten": lineFlattenOrder.rawValue,
            "zeroReference": zeroReference.rawValue,
        ]
    }
}

extension AFMWorkspaceStore {
    func buildRunTrace() -> WorkbenchRunTraceProjection? {
        guard !cachedInputFiles.isEmpty else { return nil }
        return WorkbenchRunTraceProjection(
            runID: UUID().uuidString,
            workflowID: workflowID,
            inputFiles: cachedInputFiles,
            axisMapping: WorkbenchAxisMapping(xField: "X (\(CanonicalAFMDataset.xUnit))", yField: "Y (\(CanonicalAFMDataset.yUnit))"),
            semanticParams: warningLog.recorded(in: processingConfiguration.runTraceParams),
            outputImagePath: "",
            generatedAt: Date()
        )
    }

    /// Another channel or processing setting computes a new figure, so the trace follows it.
    /// A display-only change keeps the trace. A figure without one (the first render of a reopened analysis
    /// failed) gets its trace here.
    func commitRunTraceIfReprocessed() {
        let recorded = currentRunTrace?.semanticParams ?? [:]
        if processingConfiguration.runTraceParams.contains(where: { recorded[$0.key] != $0.value }) {
            commitRunTrace()
        }
    }

    /// The channel, the processing settings and what the instrument software had done to that channel.
    /// Settings come from the trace; the instrument's note comes from the dataset, so it is never saved.
    var runTraceDetails: [WorkbenchRunTraceDetail] {
        guard let recorded = currentRunTrace?.semanticParams, let channelID = recorded["channelID"] else { return [] }
        let channel = parsedDataset?.channels.first { $0.id == channelID }
        let planefit = channel?.provenance.planefit.flatMap { $0.isEmpty ? nil : $0 }
        let level = recorded["surfaceLevel"].flatMap(AFMSurfaceLevel.init(rawValue:))
        let flatten = recorded["lineFlatten"].flatMap(AFMLineFlattenOrder.init(rawValue:))
        let zero = recorded["zeroReference"].flatMap(AFMZeroReference.init(rawValue:))
        return [
            WorkbenchRunTraceDetail(label: "Channel", value: channel?.displayLabel ?? channelID),
            WorkbenchRunTraceDetail(label: "Leveling", value: level?.fullName ?? ""),
            WorkbenchRunTraceDetail(label: "Line Flatten", value: flatten?.menuTitle ?? ""),
            WorkbenchRunTraceDetail(label: "Zero", value: zero?.menuTitle ?? ""),
            WorkbenchRunTraceDetail(
                label: "Instrument",
                value: planefit.map { "Leveling in the source file: \($0)" }
                    ?? "The source file does not say whether it was leveled"
            ),
        ]
    }
}
