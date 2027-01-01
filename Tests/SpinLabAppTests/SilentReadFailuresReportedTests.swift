import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #423 and #424: a damaged settings, rules or saved-analysis file is reported, not silently treated as absent.
@Suite("Damaged files are reported", .serialized, .rulesGlobalState)
struct SilentReadFailuresReportedTests {
    private static func tempDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("A damaged Rules Book settings file is named, and choosing a Rules Book clears it")
    @MainActor
    func damagedRulesBookSettings() throws {
        let support = try Self.tempDirectory("SL-423-settings"); defer { try? FileManager.default.removeItem(at: support) }
        let internalPaths = AppInternalPaths(appSupportDirectoryURL: support)
        try Data("{ not json".utf8).write(to: internalPaths.rulesBookSettingsURL)

        let settings = RulesBookSettings(internalPaths: internalPaths)
        #expect(settings.rulesBookURL == nil)
        #expect(settings.loadProblem?.contains("could not be read") == true)
        let store = RulesManagementStore(rulesBookPaths: settings.rulesBookPaths, rulesBookLoadProblem: settings.loadProblem)
        #expect(store.rulesBookState == .notConfigured && store.rulesBookLoadProblem == settings.loadProblem)

        let book = try Self.tempDirectory("SL-423-book"); defer { try? FileManager.default.removeItem(at: book) }
        settings.configure(url: book)
        #expect(settings.loadProblem == nil)
        store.updateRulesBookPaths(settings.rulesBookPaths)
        #expect(store.rulesBookLoadProblem == nil)
    }

    @Test("A saved Rules Book folder that is gone is named; no settings file is not a problem")
    @MainActor
    func missingRulesBookFolder() throws {
        let support = try Self.tempDirectory("SL-423-gone"); defer { try? FileManager.default.removeItem(at: support) }
        let internalPaths = AppInternalPaths(appSupportDirectoryURL: support)
        #expect(RulesBookSettings(internalPaths: internalPaths).loadProblem == nil)

        let gone = support.appendingPathComponent("no-such-book").path
        try JSONEncoder().encode(["rulesBookPath": gone]).write(to: internalPaths.rulesBookSettingsURL)
        let settings = RulesBookSettings(internalPaths: internalPaths)
        #expect(settings.rulesBookURL == nil)
        #expect(settings.loadProblem?.contains("no longer exists") == true)
    }

    @Test("A damaged library_import_rules.json is a load warning; a damaged rule_set_state.json still loads")
    func damagedRuleFiles() throws {
        try withTempRulesDirectory(prefix: "SL-423-rules") { dir, paths in
            seedBundledRulesForTest(at: paths)
            let internalPaths = AppInternalPaths(appSupportDirectoryURL: dir)
            try Data("{ broken".utf8).write(to: paths.libraryImportRulesURL)
            try Data("{ broken".utf8).write(to: internalPaths.ruleSetStateURL)

            let result = RuleLoader().load(from: paths)
            #expect(result.ruleSet.loadWarnings.contains { $0.contains("library_import_rules.json") && $0.contains("registry settings are not used") })
            #expect(try Data(contentsOf: internalPaths.ruleSetStateURL) == Data("{ broken".utf8))
        }
    }

    @Test("Saved analyses that cannot be read are named; the readable ones still load")
    @MainActor
    func damagedAnalysisPacks() throws {
        let library = try Self.tempDirectory("SL-424-vault"); defer { try? FileManager.default.removeItem(at: library) }
        let folder = library.appendingPathComponent("_spinlab/analysis_packs/ahe", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pack = try AnalysisPack(label: "Good", workflowID: "ahe", createdAt: .distantPast, filePaths: [], sampleKeys: [],
                                config: Data(), result: Data())
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(pack).write(to: folder.appendingPathComponent("\(pack.id.uuidString).json"))
        try Data("garbage".utf8).write(to: folder.appendingPathComponent("broken.json"))

        let vault = AnalysisVault()
        vault.configurePersistence(libraryRootPath: library.path)
        #expect(vault.packs(forWorkflow: "ahe").map(\.label) == ["Good"])
        let problem = try #require(vault.loadProblem)
        #expect(problem.hasPrefix("1 saved analysis file(s)") && problem.contains("ahe/broken.json"))

        #expect(AnalysisVault.unreadableSummary([]) == nil)
        #expect(AnalysisVault.unreadableSummary(["a", "b", "c", "d", "e"])?.hasSuffix("a, b, c and 2 more.") == true)
    }
}
