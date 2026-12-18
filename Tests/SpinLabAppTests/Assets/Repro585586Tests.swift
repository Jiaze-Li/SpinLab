import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Temporary reproduction of #585 and #586 on main (synthetic data only). Not merged.
@Suite("Repro 585 586", .rulesGlobalState)
@MainActor
struct Repro585586Tests {
    let plots = ThreeOmegaBatchPlotRunTests()
    var base: ThreeOmegaAutoPlotTests { plots.base }

    func corrupt(_ f: ThreeOmegaAutoPlotTests.Fixture, dataset: String) throws {
        let record = try #require(try f.service.listAssets(forSampleUID: f.uid, rootURL: f.root).first { $0.id == dataset })
        for file in record.files {
            try Data("not a dataset".utf8).write(to: f.root.appending(path: record.storageRelPath + "/" + file.name))
        }
    }

    @Test("585 all unreadable")
    func allUnreadable() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let a = try plots.add(f, device: "0deg"), b = try plots.add(f, device: "30deg")
        _ = try base.applyPreset(f, enabled: false)
        try corrupt(f, dataset: a.dataset); try corrupt(f, dataset: b.dataset)
        let report = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: [a.source, b.source]], rootURL: f.root, service: f.service)
        print("REPRO585-ALL state=\(report.state) detail=\(report.detail ?? "") warnings=\(report.samples.flatMap(\.warnings))")
        #expect(report.state != "nothingToPlot", "a read failure is reported as no data")
    }

    @Test("585 partly unreadable")
    func partlyUnreadable() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let a = try plots.add(f, device: "0deg"), b = try plots.add(f, device: "30deg")
        _ = try base.applyPreset(f, enabled: false)
        try corrupt(f, dataset: b.dataset)
        let report = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: [a.source, b.source]], rootURL: f.root, service: f.service)
        print("REPRO585-PART state=\(report.state) figures=\(plots.figures(report)) details=\(report.samples.flatMap(\.figures).compactMap(\.detail))")
        #expect(report.state != "done", "a read failure ends as done")
        #expect(!report.samples.flatMap(\.figures).contains { $0.device == "30deg" && $0.state == "skipped" }, "a read failure is reported as skipped")
    }

    @Test("586 load failures look like an empty Library")
    func overviewFailures() async throws {
        var missing = LibrarySettings.default
        missing.rootPath = FileManager.default.temporaryDirectory.appending(path: "repro586-missing-\(UUID().uuidString)").path
        let missingRoot = await ThreeOmegaBatchOverviewLoader.load(settings: missing, recentImportSourceIDs: [], requestedScope: nil)

        let f = try base.makeFixture(); defer { base.cleanup(f) }
        var good = LibrarySettings.default
        good.rootPath = f.root.path
        let emptyLibrary = await ThreeOmegaBatchOverviewLoader.load(settings: good, recentImportSourceIDs: [], requestedScope: nil)

        let db = f.root.appending(path: "_spinlab/library.sqlite")
        _ = try plots.add(f, device: "0deg")
        let aside = f.root.appending(path: "_spinlab/aside.sqlite")
        try FileManager.default.moveItem(at: db, to: aside)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: f.root.appending(path: "_spinlab/library.sqlite" + suffix)) }
        let unreadableCatalog = await ThreeOmegaBatchOverviewLoader.load(settings: good, recentImportSourceIDs: [], requestedScope: nil)
        print("REPRO586 missing=\(missingRoot) empty=\(emptyLibrary) catalog=\(unreadableCatalog)")
        #expect(missingRoot != emptyLibrary, "a missing Library folder looks like an empty Library")
        #expect(unreadableCatalog != emptyLibrary, "an unreadable catalog looks like an empty Library")
    }
}
