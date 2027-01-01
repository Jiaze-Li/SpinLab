import Foundation

/// Headless CLI entry point (`--export-web-library`) that runs `WebLibrarySnapshotExporter` without launching the GUI.
enum WebLibraryExportCommand {
    static let flag = "--export-web-library"

    static func launch(arguments: [String]) -> Int32 {
        var libraryRoot: String?
        var outputDir: String?
        var rulesBookDir: String?
        var schemaPath: String?
        var exportedAt: String?
        var force = false

        var i = 2
        while i < arguments.count {
            let arg = arguments[i]
            func nextValue() -> String? {
                guard i + 1 < arguments.count else { return nil }
                i += 1
                return arguments[i]
            }
            switch arg {
            case "--library-root": libraryRoot = nextValue()
            case "--output-dir": outputDir = nextValue()
            case "--rules-book-dir": rulesBookDir = nextValue()
            case "--schema-path": schemaPath = nextValue()
            case "--exported-at": exportedAt = nextValue()
            case "--force": force = true
            default:
                fputs("[spinlab-export] unknown argument: \(arg)\n", stderr)
                return 2
            }
            i += 1
        }

        guard let libraryRoot, !libraryRoot.isEmpty, let outputDir, !outputDir.isEmpty else {
            fputs("[spinlab-export] usage: SpinLabApp --export-web-library --library-root <dir> --output-dir <dir> [--rules-book-dir <dir>] [--schema-path <file>] [--exported-at <iso>] [--force]\n", stderr)
            return 2
        }

        do {
            let result = try WebLibrarySnapshotExporter.export(
                libraryRoot: URL(fileURLWithPath: (libraryRoot as NSString).expandingTildeInPath),
                outputDir: URL(fileURLWithPath: (outputDir as NSString).expandingTildeInPath),
                rulesBookDir: rulesBookDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) },
                schemaURL: schemaPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) },
                force: force,
                exportedAt: exportedAt
            )
            return result.fatal ? 1 : 0
        } catch {
            fputs("[spinlab-export] failed: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }
}
