import Foundation
import SpinLabCore

enum LibraryRootAccessStatus: Sendable, Equatable {
    case available(rootURL: URL)
    case missingBookmark
    case staleBookmark(rootURL: URL)
    case fallback(rootURL: URL)
}

/// Injectable seam for `LibraryRootAccess`, so callers (e.g. `SearchWorkflowMeasurementsUseCase`)
/// can be tested with a fake that proves security-scoped access stays active for the duration of
/// a filesystem read, without touching real sandbox/bookmark state.
protocol LibraryRootAccessCapability {
    func resolveRootURL(settings: LibrarySettings, sandboxed: Bool) -> LibraryRootAccessStatus
    func withAccess<T>(settings: LibrarySettings, sandboxed: Bool, _ body: (URL) throws -> T) rethrows -> T
}

/// Central access helper for traversing the Library Root.
///
/// The helper resolves the stored bookmark first. In sandboxed builds,
/// bookmark failure is treated as a hard access problem so the UI can ask
/// the user to reselect the Library Root. In non-sandbox/dev runs, it falls
/// back to the raw path with a warning.
struct LibraryRootAccess: Sendable, LibraryRootAccessCapability {
    func resolveRootURL(
        settings: LibrarySettings,
        sandboxed: Bool = Self.isSandboxed()
    ) -> LibraryRootAccessStatus {
        guard let rootPath = settings.rootPath, !rootPath.isEmpty else {
            return .missingBookmark
        }

        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)

        guard let bookmarkData = settings.rootBookmarkData, !bookmarkData.isEmpty else {
            return sandboxed ? .missingBookmark : .fallback(rootURL: rootURL)
        }

        var stale = false
        do {
            let resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            if stale {
                return sandboxed ? .staleBookmark(rootURL: resolvedURL) : .fallback(rootURL: resolvedURL)
            }
            return .available(rootURL: resolvedURL)
        } catch {
            AppLogger.shared.warning(.library, "Failed to resolve Library root bookmark", metadata: [
                "sandboxed": String(sandboxed), "error": error.localizedDescription
            ])
            return sandboxed ? .missingBookmark : .fallback(rootURL: rootURL)
        }
    }

    func withAccess<T>(
        settings: LibrarySettings,
        sandboxed: Bool = Self.isSandboxed(),
        _ body: (URL) throws -> T
    ) rethrows -> T {
        switch resolveRootURL(settings: settings, sandboxed: sandboxed) {
        case .available(let rootURL), .staleBookmark(let rootURL), .fallback(let rootURL):
            let started = rootURL.startAccessingSecurityScopedResource()
            defer {
                if started {
                    rootURL.stopAccessingSecurityScopedResource()
                }
            }
            return try body(rootURL)
        case .missingBookmark:
            return try body(URL(fileURLWithPath: settings.rootPath ?? "", isDirectory: true))
        }
    }

    static func isSandboxed() -> Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }
}

func isSymbolicLinkReportingErrors(at url: URL, fileManager: FileManager, logger: AppLogger) -> Bool {
    do {
        let attrs = try fileManager.attributesOfItem(atPath: url.path)
        return attrs[.type] as? FileAttributeType == .typeSymbolicLink
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        return false
    } catch {
        logger.warning(.library, "Failed to inspect path attributes during symlink check", metadata: [
            "path": url.path, "error": error.localizedDescription
        ])
        return true
    }
}
