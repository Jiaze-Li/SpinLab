import Foundation

/// Blocks reuse of a locator when its stored artifacts cannot be ruled out.
enum LibraryMutationSafetyError: LocalizedError, Equatable {
    /// AC4: Orphan artifact at samples/<sampleKey>/_spinlab or charts prevents re-creating same legacy locator.
    case orphanArtifactCollision(sampleKey: String, path: String)

    var errorDescription: String? {
        switch self {
        case let .orphanArtifactCollision(sampleKey, path):
            return "Orphan artifact detected at '\(path)'. Re-creation of locator '\(sampleKey)' is blocked to prevent inheriting unverified legacy artifacts."
        }
    }
}

enum LibraryMutationSafetyGuard {

    // MARK: - Orphan Artifact Detection (AC4, S3)

    /// Detects whether an orphan artifact exists under samples/<sampleKey>/_spinlab or charts
    /// when NO active sample drawer exists on disk for this key (F004).
    static func detectOrphanArtifact(
        sampleKey: String,
        rootURL: URL,
        fileManager: FileManager = .default
    ) -> (isOrphan: Bool, path: String?) {
        let trimmedKey = sampleKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return (false, nil) }

        let store = LibraryStore(fileManager: fileManager)
        if store.resolveLayout(at: rootURL).isV2 {
            return (false, nil)
        }

        // Do NOT rely on index.samples alone: a stale library_index.json can still contain
        // the old sampleKey while the physical drawer is gone. An orphan artifact at
        // samples/<sampleKey>/_spinlab or charts must still be detected! (F004)
        // We only return false if the physical sample drawer ACTUALLY exists on disk.
        var issues: [String] = []
        let batchDirs = store.discoverBatchDirectories(rootURL: rootURL, issues: &issues)
        for batchDir in batchDirs {
            let sampleDir = batchDir.appending(path: "samples", directoryHint: .isDirectory)
                .appending(path: store.sanitizedPathComponent(trimmedKey), directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: sampleDir.path) {
                // Active sample drawer exists on disk
                return (false, nil)
            }
        }

        // Check for orphan artifact on disk (AC4, S3, R02):
        let layout = LibraryArtifactLayout(libraryRootURL: rootURL)
        let spinlabDir: URL
        let chartsDir: URL
        let workbenchSampleDir: URL
        do {
            let resultsIndexURL = try layout.resultsIndexURL(sampleKey: trimmedKey)
            spinlabDir = resultsIndexURL.deletingLastPathComponent()
            let chartRelPath = layout.singleSampleChartDirectoryRelativePath(sampleKey: trimmedKey)
            chartsDir = try layout.pathResolver.absoluteURL(for: chartRelPath)
            workbenchSampleDir = spinlabDir.deletingLastPathComponent()
        } catch {
            // failure-handled: an unresolved path blocks reuse as an orphan collision.
            return (true, "samples/\(trimmedKey)")
        }

        if fileManager.fileExists(atPath: workbenchSampleDir.path) {
            if store.containsSymbolicLink(workbenchSampleDir, relativeTo: rootURL) {
                return (true, workbenchSampleDir.path)
            }
            do {
                let entries = try fileManager.contentsOfDirectory(at: workbenchSampleDir, includingPropertiesForKeys: nil)
                let nonHidden = entries.filter { !$0.lastPathComponent.hasPrefix(".") }
                let unknownTopLevel = nonHidden.filter { $0.lastPathComponent != "_spinlab" && $0.lastPathComponent != "charts" }
                if !unknownTopLevel.isEmpty {
                    return (true, unknownTopLevel.first?.path ?? workbenchSampleDir.path)
                }
            } catch {
                // failure-handled: an unreadable directory blocks reuse as an orphan collision.
                return (true, workbenchSampleDir.path)
            }
        }

        if fileManager.fileExists(atPath: spinlabDir.path) {
            if store.containsSymbolicLink(spinlabDir, relativeTo: rootURL) {
                return (true, spinlabDir.path)
            }
            do {
                let entries = try fileManager.contentsOfDirectory(at: spinlabDir, includingPropertiesForKeys: nil)
                let nonHidden = entries.filter { !$0.lastPathComponent.hasPrefix(".") }
                if !nonHidden.isEmpty {
                    return (true, spinlabDir.path)
                }
            } catch {
                // failure-handled: an unreadable directory blocks reuse as an orphan collision.
                return (true, spinlabDir.path)
            }
        }

        if fileManager.fileExists(atPath: chartsDir.path) {
            if store.containsSymbolicLink(chartsDir, relativeTo: rootURL) {
                return (true, chartsDir.path)
            }
            do {
                let entries = try fileManager.contentsOfDirectory(at: chartsDir, includingPropertiesForKeys: nil)
                let nonHidden = entries.filter { !$0.lastPathComponent.hasPrefix(".") }
                if !nonHidden.isEmpty {
                    return (true, chartsDir.path)
                }
            } catch {
                // failure-handled: an unreadable directory blocks reuse as an orphan collision.
                return (true, chartsDir.path)
            }
        }

        return (false, nil)
    }
}
