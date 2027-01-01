import Foundation
import SpinLabDomain

/// One Workbench workflow that can consume standard (V2) Datasets today (design-11 §3.4).
/// A Dataset whose workflow is not registered never becomes a search hit, so an unadapted Workbench
/// cannot be handed input it does not understand.
struct WorkbenchV2InputRegistration: Sendable {
    let workflowID: String
    let defaultDisplayName: String
    let datasetFormat: String
    /// `true`: the Source must carry a confirmed workflow equal to `workflowID` (a file name is not enough).
    let requiresConfirmedWorkflow: Bool
    /// Where the hit's channel list comes from: the confirmed effective channels of the Source–Sample
    /// link (`true`) or the channels recorded on the Dataset itself (AFM).
    let channelsFromEffectiveChannels: Bool

    func accepts(_ entry: MeasurementCatalogEntry) -> Bool {
        guard entry.datasetFormat == datasetFormat else { return false }
        if requiresConfirmedWorkflow {
            return entry.workflowOrigin.isConfirmed && WorkflowKey.isSame(entry.workflowID, workflowID)
        }
        return true
    }

    /// Unknown effective channels give an empty list: they are never widened to "all channels".
    func channels(of entry: MeasurementCatalogEntry) -> [String] {
        channelsFromEffectiveChannels ? (entry.effectiveChannelIDs ?? []) : entry.datasetChannelIDs
    }
}

enum WorkbenchV2InputRegistry {
    static let registrations: [WorkbenchV2InputRegistration] = [
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.afm.rawValue, defaultDisplayName: "AFM", datasetFormat: AFMDatasetCodec.format,
            requiresConfirmedWorkflow: false, channelsFromEffectiveChannels: false
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.ahe.rawValue, defaultDisplayName: "AHE", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: true
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.threeOmega.rawValue, defaultDisplayName: "3ω", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: true
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.rt.rawValue, defaultDisplayName: "RT", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: true
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.rsm.rawValue, defaultDisplayName: "RSM", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: false
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.iv.rawValue, defaultDisplayName: "IV", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: true
        ),
        WorkbenchV2InputRegistration(
            workflowID: WorkflowKey.xyRotation.rawValue, defaultDisplayName: "XY Rotation", datasetFormat: MeasurementTableCodec.format,
            requiresConfirmedWorkflow: true, channelsFromEffectiveChannels: true
        ),
    ]

    static func registration(for entry: MeasurementCatalogEntry) -> WorkbenchV2InputRegistration? {
        registrations.first { $0.accepts(entry) }
    }

    static func registration(forWorkflowID id: String) -> WorkbenchV2InputRegistration? {
        registrations.first { WorkflowKey.isSame($0.workflowID, id) }
    }
}
