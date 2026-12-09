import Foundation

// MARK: - Task 11 P5b (K10) — a Plot made with a Sample's device dimensions goes out of date when they change
//
// The dimensions are not a Dataset, so the Dataset-revision rule never sees them. A 3ω Plot therefore
// declares the effective dimensions it used in its manifest (`ScienceParameters.declaredInputs`); when the
// Sample's table is written, every Plot of that Sample whose declaration no longer holds is marked stale.
// A stored Snapshot and a written α/β are not touched (K10).

struct LibraryGeometryStaleMarker {
    let service: LibraryAssetService

    /// Marks stale each current Plot of the Sample that declared device dimensions which differ from `geometry`.
    /// Returns the Plot IDs it marked. A Library without an asset database has no Plots.
    @discardableResult
    func mark(sampleUID: String, geometry: SampleDeviceGeometry?, rootURL: URL) throws -> [String] {
        guard try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: service.fileManager) != nil else { return [] }
        let prefix = "geometry:\(sampleUID):"
        var outdated: [String] = []
        for row in try service.listPlots(rootURL: rootURL)
        where row.sampleUIDs.contains(sampleUID) && row.record.format == XYCurvesPlotCodec.format && row.record.liveState == "current" {
            let manifest = try XYCurvesPlotCodec.decodeManifest(try service.readPlotFile(plotID: row.record.id, name: XYCurvesPlotCodec.manifestName, rootURL: rootURL))
            let declared = (manifest.science.declaredInputs ?? [:]).filter { $0.key.hasPrefix(prefix) }
            if declared.contains(where: { SampleDeviceGeometry.declaration(geometry, device: String($0.key.dropFirst(prefix.count))) != $0.value }) {
                outdated.append(row.record.id)
            }
        }
        guard !outdated.isEmpty else { return [] }
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: service.fileManager) else { return [] }
        let now = LibraryAssetService.timestamp()
        for id in outdated {
            try db.execute("UPDATE assets SET live_state = 'stale', updated_at = ? WHERE asset_id = ? AND live_state = 'current';", [.text(now), .text(id)])
        }
        return outdated.sorted()
    }
}
