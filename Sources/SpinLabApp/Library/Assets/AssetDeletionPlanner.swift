import Foundation

/// Computes deletion previews and commit-time checks from the caller's current database.
struct AssetDeletionPlanner {
    private let db: LibraryAssetDatabase
    private let assets: [String: AssetRecord]
    private let deps: [(consumer: String, upstream: String, kind: String)]

    init(db: LibraryAssetDatabase) throws {
        self.db = db
        deps = try db.query("SELECT consumer_asset_id, upstream_asset_id, dependency_kind FROM asset_dependencies;")
            .compactMap { row -> (consumer: String, upstream: String, kind: String)? in
                guard let c = row.string("consumer_asset_id"), let u = row.string("upstream_asset_id"),
                      let k = row.string("dependency_kind") else { return nil }
                return (c, u, k)
            }
        var assets: [String: AssetRecord] = [:]
        for row in try db.query("SELECT * FROM assets;") {
            let record = try AssetRecord(row: row)
            assets[record.id] = record
        }
        self.assets = assets
    }

    static func emptyPlan(sampleUIDs: [String]) -> PermanentDeletionPlan {
        PermanentDeletionPlan(
            sampleUIDs: sampleUIDs, assetsToDelete: [], deleteMeasurementCount: 0,
            retainedAssets: [], deleteFileCount: 0, retainedFileCount: 0,
            staleLiveAssetIDs: [], fingerprint: AssetHashing.sha256Hex(Data("empty|\(sampleUIDs.joined(separator: ","))".utf8))
        )
    }

    /// Reference closure across one or more samples being deleted together: starts from
    /// their active owned Sources, derives downstream Datasets and Plots/Snapshots, and retains
    /// anything another non-deleting sample or retained consumer still uses. Retained Sources
    /// of deleted samples keep their unique Sample UID marked as `historical`.
    func plan(sampleUIDs: [String]) throws -> PermanentDeletionPlan {
        let uids = Array(Set(sampleUIDs)).sorted()
        let deletingUIDs = Set(uids)

        let links = try db.query("SELECT sample_uid, asset_id, ownership_status FROM sample_asset_links;")
            .compactMap { row -> (sampleUID: String, assetID: String, status: String)? in
                guard let sample = row.string("sample_uid"), let asset = row.string("asset_id") else { return nil }
                return (sample, asset, row.string("ownership_status") ?? "active")
            }

        let activeOutsideSources = Set(
            links.filter { $0.status == "active" && !deletingUIDs.contains($0.sampleUID) }.map(\.assetID)
        )
        let activeOutsideDatasets = Set(
            deps.filter { $0.kind == "dataset_source" && activeOutsideSources.contains($0.upstream) }.map(\.consumer)
        )
        let activeOutsideAssets = activeOutsideSources.union(activeOutsideDatasets)
        let activeOwnedSources = Set(
            links.filter { $0.status == "active" && deletingUIDs.contains($0.sampleUID) }.map(\.assetID)
        )

        var candidates = activeOwnedSources
        var frontier = Array(activeOwnedSources)
        while let current = frontier.popLast() {
            for dep in deps where dep.upstream == current && !candidates.contains(dep.consumer) {
                if assets[dep.consumer] != nil {
                    candidates.insert(dep.consumer)
                    frontier.append(dep.consumer)
                }
            }
        }
        // Also pull in any non-outside-active upstreams of candidate derived assets (e.g. historical Sources/Datasets
        // whose only remaining consumer was a cross-sample Plot now being deleted with the last active Sample).
        var upstreamFrontier = Array(candidates)
        while let current = upstreamFrontier.popLast() {
            for dep in deps where dep.consumer == current && !candidates.contains(dep.upstream) {
                if !activeOutsideAssets.contains(dep.upstream), assets[dep.upstream] != nil {
                    candidates.insert(dep.upstream)
                    upstreamFrontier.append(dep.upstream)
                }
            }
        }

        var deleting = candidates
        var retained = Set<String>()
        var changed = true
        while changed {
            changed = false
            for asset in deleting.sorted() {
                let kind = assets[asset]?.kind
                let usedByOutsideSample = (kind == "source") && activeOutsideSources.contains(asset)
                let datasetMissingSource = (kind == "dataset") && deps.contains {
                    $0.consumer == asset && $0.kind == "dataset_source" && !deleting.contains($0.upstream)
                }
                let derivedHasOutsideInput = (kind == "plot" || kind == "snapshot") && deps.contains {
                    $0.consumer == asset && !deleting.contains($0.upstream)
                }
                let usedByRetainedConsumer = deps.contains { $0.upstream == asset && !deleting.contains($0.consumer) }
                if usedByOutsideSample || datasetMissingSource || derivedHasOutsideInput || usedByRetainedConsumer {
                    deleting.remove(asset)
                    retained.insert(asset)
                    changed = true
                }
            }
        }

        let photos = try SampleAttachmentService.ownerRows(db).filter { deletingUIDs.contains($0.sampleUID) && assets[$0.id] != nil }
        deleting.formUnion(photos.map(\.id))
        let stale = retained.intersection(candidates).filter { assets[$0]?.liveState != nil }.sorted()
        var lines: [String] = uids.map { "sample|\($0)" } + photos.map(\.fingerprintLine)
        for link in links where candidates.contains(link.assetID) || deletingUIDs.contains(link.sampleUID) {
            lines.append("L|\(link.sampleUID)|\(link.assetID)|\(link.status)")
        }
        return makePlan(
            sampleUIDs: uids, deleting: deleting, retained: retained, stale: stale,
            photoCount: photos.count, involved: candidates, fingerprintLines: lines
        )
    }

    func plan(target: AssetDeletionTarget) throws -> PermanentDeletionPlan {
        guard let targetRecord = assets[target.assetID] else {
            throw LibraryAssetError.assetNotFound(target.assetID)
        }

        let candidates: Set<String>
        let retained: Set<String>
        switch target {
        case let .plot(plotID):
            guard targetRecord.kind == "plot", targetRecord.status == "ready" else {
                throw LibraryAssetError.invalidPayload("expected a ready plot '\(plotID)'")
            }
            candidates = Set([plotID])
            retained = Set(deps.filter { $0.consumer == plotID }.map(\.upstream))
        case let .attachment(id):
            try SampleAttachmentService.requireTrashedPhoto(id, record: targetRecord, db: db)
            candidates = [id]; retained = []
        case let .source(sourceID):
            guard targetRecord.kind == "source" else {
                throw LibraryAssetError.invalidPayload("expected source asset '\(sourceID)'")
            }
            let datasets = deps.filter { $0.upstream == sourceID && $0.kind == "dataset_source" }.map(\.consumer)
            candidates = Set([sourceID] + datasets.filter { assets[$0] != nil })
            retained = []
        case let .dataset(datasetID):
            guard targetRecord.kind == "dataset" else {
                throw LibraryAssetError.invalidPayload("expected dataset asset '\(datasetID)'")
            }
            guard let sourceID = deps.first(where: { $0.consumer == datasetID && $0.kind == "dataset_source" })?.upstream else {
                throw LibraryAssetError.databaseCorrupt("dataset '\(datasetID)' is missing its source link")
            }
            let siblingDatasets = deps.filter { $0.upstream == sourceID && $0.kind == "dataset_source" && assets[$0.consumer] != nil }
            if siblingDatasets.count <= 1 {
                throw LibraryAssetError.lastDatasetDeletionRejected(datasetID: datasetID, sourceID: sourceID)
            }
            candidates = Set([datasetID])
            let survivingSiblings = siblingDatasets.map(\.consumer).filter { $0 != datasetID }
            retained = Set([sourceID] + survivingSiblings)
        }

        let externalConsumers = Set(
            deps.filter { candidates.contains($0.upstream) && !candidates.contains($0.consumer) && assets[$0.consumer] != nil }
                .map(\.consumer)
        )
        if !externalConsumers.isEmpty {
            let kinds = externalConsumers.compactMap { assets[$0]?.kind }
            throw LibraryAssetError.assetInUse(
                assetID: target.assetID,
                dependentCount: externalConsumers.count,
                dependentKinds: Array(Set(kinds))
            )
        }

        return makePlan(
            sampleUIDs: [], deleting: candidates, retained: retained, stale: [],
            photoCount: candidates.filter { assets[$0]?.kind == "attachment" }.count,
            involved: candidates, fingerprintLines: ["target|\(target.assetID)"]
        )
    }

    private func makePlan(
        sampleUIDs: [String], deleting: Set<String>, retained: Set<String>, stale: [String],
        photoCount: Int, involved: Set<String>, fingerprintLines: [String]
    ) -> PermanentDeletionPlan {
        var lines = fingerprintLines
        for dep in deps where involved.contains(dep.consumer) || involved.contains(dep.upstream) {
            lines.append("D|\(dep.consumer)|\(dep.upstream)|\(dep.kind)")
        }
        // Sample plans already include retained assets in their closure. Independent
        // plans fingerprint retained inputs separately, without following their edges.
        func appendAssets(_ ids: Set<String>, role: String) {
            for id in ids {
                guard let record = assets[id] else { continue }
                lines.append("\(role)|\(id)|\(record.status)|\(record.currentRevision)|\(record.liveState ?? "-")")
            }
        }
        appendAssets(involved, role: "A")
        if sampleUIDs.isEmpty { appendAssets(retained, role: "R") }

        func fileCount(_ ids: Set<String>) -> Int {
            ids.reduce(0) { $0 + (assets[$1]?.files.count ?? 0) }
        }
        return PermanentDeletionPlan(
            sampleUIDs: sampleUIDs, assetsToDelete: deleting.sorted(),
            deleteMeasurementCount: deleting.filter { assets[$0]?.kind == "source" }.count,
            retainedAssets: retained.sorted(), deleteFileCount: fileCount(deleting),
            retainedFileCount: fileCount(retained), staleLiveAssetIDs: stale,
            fingerprint: AssetHashing.sha256Hex(Data(lines.sorted().joined(separator: "\n").utf8)),
            deletePhotoCount: photoCount
        )
    }
}
