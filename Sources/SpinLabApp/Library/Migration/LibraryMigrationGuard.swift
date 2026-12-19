import Foundation
import SpinLabCore

/// The open-path guard of the migration (design-11 §6.4, §6.6.2-3). Only the places that open a Library
/// for the user (opening the app, choosing a root) call it. `LibraryLayoutRouter.resolve`, the asset
/// services and the migration builder do not, or the builder's own writes would be refused.
enum LibraryMigrationGuard {
    /// Why this Library must not be opened for writing, or nil when nothing stands in the way.
    static func blockReason(rootURL: URL, fileManager: FileManager = .default) -> String? {
        if fileManager.fileExists(atPath: MigrationMarkers.sentinelURL(rootURL).path) {
            return "这个 Library 是一次尚未完成的迁移产物，不能写入。请重新运行迁移工具，或删除它。"
        }
        let tombstoneURL = MigrationMarkers.tombstoneURL(rootURL)
        guard fileManager.fileExists(atPath: tombstoneURL.path) else { return nil }
        do {
            let tombstone = try JSONDecoder().decode(MigrationTombstone.self, from: Data(contentsOf: tombstoneURL))
            switch tombstone.direction {
            case .migrated: return "此库已迁移到 \(tombstone.migratedTo)，当前为只读归档。"
            case .rolledBack: return "此库已回退到 \(tombstone.migratedTo)，当前为只读。"
            }
        } catch {
            return "这个 Library 带有一个无法读取的迁移标记（\(error.localizedDescription)），当前为只读。"
        }
    }

    /// `lease.acquire`, then read-only when a marker says so.
    @discardableResult
    static func acquire(_ lease: LibraryWriteLease, rootURL: URL?, as holder: LibraryWriteLease.Holder = .app) -> LibraryWriteLease.State {
        let state = lease.acquire(rootURL: rootURL, as: holder)
        guard let rootURL, let reason = blockReason(rootURL: rootURL) else { return state }
        return lease.restrictToReadOnly(reason: reason)
    }
}
