import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — one derivation of the channels a table Dataset offers (design-11-p2 §4.1)

extension LibraryAssetService {
    /// PPMS-style Datasets offer exactly the channels confirmed on the Source–Sample link (a per-channel
    /// Dataset, whose dependency names its channel, offers only that one). A confirmed
    /// single-device Dataset offers the virtual `file` channel, derived at read time and never stored,
    /// as long as its Source has one unambiguous active owner and no conflicting channels.
    static func resolvedChannelsForDataset(
        storedChannels: [EffectiveChannel]?, datasetChannelIDs: [String], deviceScope: String?, hasExclusiveActiveOwner: Bool
    ) -> [EffectiveChannel]? {
        let storedChannels = storedChannels?.isEmpty == true ? nil : storedChannels
        if deviceScope == MeasurementDeviceScope.channelScoped.rawValue, !datasetChannelIDs.isEmpty {
            let own = storedChannels?.filter { datasetChannelIDs.contains($0.id) }
            return own?.isEmpty == false ? own : nil
        }
        guard deviceScope == MeasurementDeviceScope.singleDevice.rawValue else { return storedChannels }
        let file = [EffectiveChannel(id: measurementFileChannelID)]
        guard hasExclusiveActiveOwner, (storedChannels ?? []).isEmpty || storedChannels?.map(\.id) == [measurementFileChannelID] else {
            return nil
        }
        return file
    }

    /// SQL condition: another Sample actively owns the same bytes as Source row `alias`.
    static func sharedAcrossSamplesSQL(source alias: String, link: String) -> String {
        """
        EXISTS (SELECT 1 FROM assets o JOIN sample_asset_links ol ON ol.asset_id = o.asset_id
                WHERE o.kind = 'source' AND o.status = 'ready' AND o.sha256 = \(alias).sha256 AND o.asset_id != \(alias).asset_id
                  AND ol.ownership_status = 'active' AND ol.sample_uid != \(link).sample_uid)
        """
    }

    func isSharedAcrossSamples(_ db: LibraryAssetDatabase, sourceID: String, sampleUID: String) throws -> Bool {
        try !db.query(
            """
            SELECT 1 AS present FROM assets s JOIN sample_asset_links l ON l.asset_id = s.asset_id
            WHERE s.asset_id = ? AND l.sample_uid = ? AND \(Self.sharedAcrossSamplesSQL(source: "s", link: "l"));
            """,
            [.text(sourceID), .text(sampleUID)]
        ).isEmpty
    }

    /// The channels a table Dataset offers for its owning Sample, from SQLite facts only.
    func datasetChannels(_ db: LibraryAssetDatabase, sourceID: String, datasetChannelIDs: [String]) throws -> [EffectiveChannel]? {
        let scope = try db.query("SELECT device_scope FROM standardization_outcome WHERE source_id = ?;", [.text(sourceID)])
            .first?.string("device_scope")
        let owner = try sourceOwnership(db, sourceID: sourceID)
        var exclusive = false
        if let owner, !owner.isHistorical {
            exclusive = try !isSharedAcrossSamples(db, sourceID: sourceID, sampleUID: owner.sampleUID)
        }
        return Self.resolvedChannelsForDataset(
            storedChannels: try storedChannels(db, sourceID: sourceID), datasetChannelIDs: datasetChannelIDs,
            deviceScope: scope, hasExclusiveActiveOwner: exclusive
        )
    }
}
