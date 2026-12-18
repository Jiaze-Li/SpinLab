import Foundation

/// Which personal archive folder a measurement's files go to.
///
/// A folder given on the command line (`--archive-root`) serves every measurement. Without it, the Library settings'
/// "batch prefix -> archive folder" list decides, by the prefix of the measurement's batch (`PN117` -> `PN`). A prefix
/// with no folder, a folder that is missing, or one the safety rules refuse (inside or around the Library, inside the
/// input folder, outside the isolated folders in an isolated launch) gives no root: the measurement reports "no archive
/// location" and nothing is guessed.
struct InboxAgentArchiveRouter {
    struct Route {
        var planner: InboxAgentArchivePlanner
        /// The batch prefix the folder was looked up by; nil when the command line decided or no prefix was found.
        var prefix: String?
        /// Why there is no folder, when the lookup had a prefix to report on.
        var detail: String?

        var rootID: String? {
            guard prefix != nil, let root = planner.archiveRoot else { return nil }
            return String(AssetHashing.sha256Hex(Data(root.path.utf8)).prefix(10))
        }
    }

    let inputRoot: URL
    let explicit: URL?
    let libraryRoot: URL?
    let byPrefix: [String: URL]
    let allowed: (URL) -> Bool
    let probe: InboxAgentFileProbe

    init(
        inputRoot: URL, explicit: URL?, libraryRoot: URL?, byPrefix: [String: URL] = [:],
        allowed: @escaping (URL) -> Bool = { _ in true }, probe: InboxAgentFileProbe
    ) {
        self.inputRoot = inputRoot
        self.explicit = explicit
        self.libraryRoot = libraryRoot
        self.byPrefix = Dictionary(byPrefix.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.allowed = allowed
        self.probe = probe
    }

    private func planner(_ root: URL?) -> InboxAgentArchivePlanner {
        InboxAgentArchivePlanner(inputRoot: inputRoot, archiveRoot: root, probe: probe)
    }

    /// The planner for a measurement of `batch`.
    func route(batch: String?) -> Route {
        if explicit != nil { return .init(planner: planner(explicit), prefix: nil, detail: nil) }
        guard !byPrefix.isEmpty else { return .init(planner: planner(nil), prefix: nil, detail: nil) }
        let name = batch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let prefix = NewBatchId.split(name, prefixes: Array(byPrefix.keys))?.prefix.uppercased() else {
            let why = name.isEmpty ? "The measurement's batch is not settled yet, so its archive folder is not known."
                : "No archive folder is set in the Library settings for batch \(name)."
            return .init(planner: planner(nil), prefix: nil, detail: why)
        }
        if let refusal = refusal(forPrefix: prefix) {
            return .init(planner: planner(nil), prefix: prefix, detail: refusal)
        }
        return .init(planner: planner(byPrefix[prefix]), prefix: prefix, detail: nil)
    }

    /// The planner of a plan's measurement, from the prefix its route recorded (apply runs the fresh plan's routes).
    func planner(prefix: String?) -> InboxAgentArchivePlanner {
        guard explicit == nil else { return planner(explicit) }
        guard let prefix, refusal(forPrefix: prefix.uppercased()) == nil else { return planner(nil) }
        return planner(byPrefix[prefix.uppercased()])
    }

    /// The planner for files that belong to no measurement: the command line's folder, or the one folder all placed
    /// measurements share. With several folders there is none, and those files stay in the input folder.
    func otherFilesPlanner(measurements: [InboxAgentPreview.Measurement]) -> InboxAgentArchivePlanner {
        if explicit != nil { return planner(explicit) }
        let prefixes = Set(measurements.filter { $0.personalArchive.plan != "noArchiveRoot" }.compactMap(\.personalArchive.prefix))
        guard prefixes.count == 1, let only = prefixes.first else { return planner(nil) }
        return planner(prefix: only)
    }

    /// Several folders at once: other files cannot be told apart, so the preview says why they stay.
    func usesSeveralFolders(measurements: [InboxAgentPreview.Measurement]) -> Bool {
        explicit == nil && Set(measurements.filter { $0.personalArchive.plan != "noArchiveRoot" }.compactMap(\.personalArchive.prefix)).count > 1
    }

    /// The input folder lies inside a folder that may be the personal archive (the command line's, or any saved one).
    var inputIsInsideArchive: Bool {
        let roots = explicit.map { [$0] } ?? Array(byPrefix.values)
        return roots.contains { InboxAgentArchivePlanner.isInside(inputRoot, of: $0) }
    }

    private func refusal(forPrefix prefix: String) -> String? {
        guard let url = byPrefix[prefix] else { return "No archive folder is set in the Library settings for batch prefix \(prefix)." }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "The archive folder set for batch prefix \(prefix) does not exist."
        }
        if let libraryRoot, InboxAgentArchivePlanner.isInside(url, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: url) {
            return "The archive folder set for batch prefix \(prefix) and the Library may not contain each other."
        }
        // Checked here, not when the folder is saved: the input folder is known only now (#607).
        if InboxAgentArchivePlanner.isInside(url, of: inputRoot) {
            return "The archive folder set for batch prefix \(prefix) is inside the input folder, so the archive would collect itself."
        }
        if !allowed(url) { return "Isolated test mode: the archive folder set for batch prefix \(prefix) is outside the isolated folders." }
        return nil
    }
}
