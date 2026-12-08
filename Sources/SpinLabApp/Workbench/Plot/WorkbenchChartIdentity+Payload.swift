import Foundation

/// Chart identity of a Workbench plot payload; the key format itself is Library data (`WorkbenchChartIdentity`).
extension WorkbenchChartIdentity {
    static func makeSourceIdentityKey(from payload: WorkbenchPlotPayload) -> String {
        let sourceFiles = payload.series.compactMap(\.sourceRef)
        return makeSourceIdentityKey(
            workflowID: payload.workflowID,
            inputFiles: sourceFiles,
            semanticParams: payload.semanticParams
        )
    }

    static func makeIdentityKey(from payload: WorkbenchPlotPayload) -> String {
        let sourceFiles = payload.series.compactMap(\.sourceRef)
        return makeIdentityKey(
            workflowID: payload.workflowID,
            inputFiles: sourceFiles,
            axisMapping: payload.axisMapping,
            semanticParams: payload.semanticParams
        )
    }
}
