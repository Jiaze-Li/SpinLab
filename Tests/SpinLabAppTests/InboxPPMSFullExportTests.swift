import Foundation
import Testing
@testable import SpinLabApp

/// #450: a PPMS run folder holds `<name>.csv` (core columns) and `details/<name>_full.csv` (every column).
/// Only the full CSV is imported when both are dropped in.
@Suite("Inbox PPMS full CSV")
struct InboxPPMSFullExportTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test("a run folder imports the full CSV and leaves out the slim CSV")
    func runFolderImportsFullCSVOnly() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "PN120_001_0deg_3w_FT_100K-5K"
        let run = root.appendingPathComponent(name, isDirectory: true)
        try write("slim", to: run.appendingPathComponent("\(name).csv"))
        try write("full", to: run.appendingPathComponent("details/\(name)_full.csv"))
        try write("log", to: run.appendingPathComponent("details/\(name).log"))
        try write("png", to: run.appendingPathComponent("\(name)_plots_snapshot.png"))

        let imported = InboxImportFilterService().scanMeasurementSourceFiles(
            from: [root],
            allowedFileExtensions: ["csv", "dat", "lvm", "txt", "ibw"]
        )

        #expect(imported.map(\.lastPathComponent) == ["\(name)_full.csv"])
    }

    @Test("a slim CSV without its full CSV is still imported")
    func slimCSVAloneIsKept() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "PN120_110_0deg_3w_FT_100K-5K"
        try write("slim", to: root.appendingPathComponent("\(name)/\(name).csv"))

        let imported = InboxImportFilterService().scanMeasurementSourceFiles(from: [root], allowedFileExtensions: ["csv"])

        #expect(imported.map(\.lastPathComponent) == ["\(name).csv"])
    }

    @Test("several runs: each keeps only its own full CSV")
    func severalRunsEachKeepFullCSV() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["PN120_001_0deg_3w_FT", "PN120_001_30deg_3w_FT"]
        for name in names {
            try write("slim-\(name)", to: root.appendingPathComponent("\(name)/\(name).csv"))
            try write("full-\(name)", to: root.appendingPathComponent("\(name)/details/\(name)_full.csv"))
        }
        // A CSV that only looks like a slim copy of a different run stays.
        try write("other", to: root.appendingPathComponent("PN120_001_0deg_3w_FT/notes.csv"))

        let imported = InboxImportFilterService().scanMeasurementSourceFiles(from: [root], allowedFileExtensions: ["csv"])

        #expect(Set(imported.map(\.lastPathComponent)) == Set(names.map { "\($0)_full.csv" } + ["notes.csv"]))
    }

    @Test("full CSV path is derived from the slim CSV's folder and name")
    func fullExportPathDerivation() {
        let slim = URL(fileURLWithPath: "/data/PN120/run/run.csv")
        #expect(InboxImportFilterService.fullExportPath(forSlim: slim) == "/data/PN120/run/details/run_full.csv")
    }
}
