import Foundation
@testable import SpinLabApp
@testable import SpinLabCore

/// Test-only helpers for Rules-dependent tests.
///
/// The goal is to make every Rules test declare its rule source explicitly:
/// bundled fixture rules, an isolated temporary Rules Book, or no configured
/// Rules Book. This avoids ad-hoc RuleLoader.configure/restore sequences and
/// reduces global singleton/cache ambiguity during debugging.
///
/// These helpers only save/restore the complete loader state around their body. Cross-test
/// exclusivity comes from tagging the enclosing suite with `.rulesGlobalState`
/// (see RulesGlobalStateTrait.swift); a suite that uses them without it can still race.

/// Fixed rules for code that takes a `ruleProvider`. Passing them keeps a test independent of the
/// process-wide rules another suite may have loaded, without waiting for the Rules gate.
enum FixedRules {
    /// The rules shipped with the app, read once from a private copy.
    static let bundled = InlineRuleProvider(loadResult: loadSeededRulesForTest(prefix: "SL-fixed-rules"))
}

@discardableResult
func withBundledRules<T>(
    _ body: (_ provider: InlineRuleProvider) throws -> T
) rethrows -> T {
    let provider = InlineRuleProvider(loadResult: loadSeededRulesForTest())
    return try body(provider)
}

func seedBundledRulesForTest(at paths: RulesConfigPaths) {
    RulesBookSeeding.seedMissingRuleFilesIfNeeded(paths: paths)
    RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)
}

func makeSeededRulesTempDirectory(prefix: String = "SL-seeded-rules") -> (directoryURL: URL, paths: RulesConfigPaths) {
    let directoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    let paths = RulesConfigPaths(configDirectoryURL: directoryURL)
    seedBundledRulesForTest(at: paths)
    return (directoryURL, paths)
}

@discardableResult
func withSeededRulesBook<T>(
    prefix: String = "SL-seeded-rules",
    _ body: (_ paths: RulesConfigPaths, _ provider: InlineRuleProvider) throws -> T
) throws -> T {
    let savedPaths = RuleLoader.currentBookPaths
    let savedInternalPaths = RuleLoader.currentInternalPaths
    return try withTempRulesDirectory(prefix: prefix) { directoryURL, paths in
        seedBundledRulesForTest(at: paths)
        let internalPaths = AppInternalPaths(appSupportDirectoryURL: directoryURL)
        RuleLoader.configure(bookPaths: paths, internalPaths: internalPaths)
        let loadResult = RuleLoader.shared.reloadCached()
        let provider = InlineRuleProvider(loadResult: loadResult)
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternalPaths) }
        return try body(paths, provider)
    }
}

func loadSeededRulesForTest(prefix: String = "SL-seeded-rules") -> RuleLoader.LoadResult {
    try! withTempRulesDirectory(prefix: prefix) { directoryURL, paths in
        RulesBookSeeding.seedMissingRuleFilesIfNeeded(paths: paths)
        RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)
        let internalPaths = AppInternalPaths(appSupportDirectoryURL: directoryURL)
        return RuleLoader().load(from: paths, internalPaths: internalPaths)
    }
}

@discardableResult
func withUnconfiguredRules<T>(
    _ body: () throws -> T
) rethrows -> T {
    let savedPaths = RuleLoader.currentBookPaths
    let savedInternalPaths = RuleLoader.currentInternalPaths
    RuleLoader.configure(bookPaths: nil, internalPaths: AppInternalPaths())
    defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternalPaths) }
    return try body()
}

@discardableResult
func withTempRulesDirectory<T>(
    prefix: String = "SL-rules-dir",
    _ body: (_ directoryURL: URL, _ paths: RulesConfigPaths) throws -> T
) throws -> T {
    let directoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    let paths = RulesConfigPaths(configDirectoryURL: directoryURL)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    return try body(directoryURL, paths)
}

@discardableResult
func withTempRulesBook<T>(
    prefix: String = "SL-rules-book",
    batchPrefix: String = "S",
    supportedExtensions: [String] = ["dat"],
    _ body: (_ paths: RulesConfigPaths, _ provider: InlineRuleProvider) throws -> T
) throws -> T {
    let savedPaths = RuleLoader.currentBookPaths
    let savedInternalPaths = RuleLoader.currentInternalPaths
    return try withTempRulesDirectory(prefix: prefix) { directoryURL, paths in
        try writeMinimalRulesBook(
            to: paths,
            batchPrefix: batchPrefix,
            supportedExtensions: supportedExtensions
        )
        let internalPaths = AppInternalPaths(appSupportDirectoryURL: directoryURL)
        RuleLoader.configure(bookPaths: paths, internalPaths: internalPaths)
        let loadResult = RuleLoader.shared.reloadCached()
        let provider = InlineRuleProvider(loadResult: loadResult)
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternalPaths) }
        return try body(paths, provider)
    }
}

func writeMinimalRulesBook(
    to paths: RulesConfigPaths,
    batchPrefix: String = "S",
    supportedExtensions: [String] = ["dat"]
) throws {
    let encodedExtensions = supportedExtensions
        .map { "\"\($0)\"" }
        .joined(separator: ",")

    try """
    {"version":1,"import":{"supportedFileExtensions":[\(encodedExtensions)],"ignoredFileExtensions":[]}}
    """.data(using: .utf8)!.write(to: paths.importFiltersURL)

    try """
    {"version":1,"tokenization":{"separators":"_","caseFold":"preserve"},"sources":["file"],"channel":{"aliases":{}}}
    """.data(using: .utf8)!.write(to: paths.filenameTokenizationURL)

    try """
    {"version":4,"sampleId":{"batchPrefixes":["\(batchPrefix)"]},"substrate":{"materials":[],"treatments":[],"orientations":[]}}
    """.data(using: .utf8)!.write(to: paths.sampleIdentificationURL)

    try """
    {"version":1,"workflows":[],"measurementTagRules":[]}
    """.data(using: .utf8)!.write(to: paths.workflowURL)
}

extension RuleLoader {
    static var currentInternalPaths: AppInternalPaths { snapshot().internalPaths }

    func load(from bookPaths: RulesConfigPaths?, internalPaths: AppInternalPaths = RuleLoader.currentInternalPaths) -> LoadResult {
        load(bookPaths: bookPaths, internalPaths: internalPaths)
    }

    func load() -> LoadResult {
        let snapshot = Self.snapshot()
        return load(from: snapshot.bookPaths, internalPaths: snapshot.internalPaths)
    }
}
