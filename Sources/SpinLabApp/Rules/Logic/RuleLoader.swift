import Foundation
import CryptoKit
import SpinLabCore
import SpinLabDomain

struct RuleLoader {
    static let shared = RuleLoader()
    private static var cached: LoadResult?
    private static var configuredBookPaths: RulesConfigPaths?
    private static var configuredInternalPaths: AppInternalPaths = AppInternalPaths()
    private static let cacheLock = NSLock()
    /// Bumped by every `configure`. A load only publishes its result into `cached` if the
    /// generation it started under is still current, so a load that raced a Rule Book switch
    /// can never write the old Rule Book's result back over the new configuration.
    private static var configurationGeneration = 0
    private let logger = AppLogger.shared

    static func configure(bookPaths: RulesConfigPaths?, internalPaths: AppInternalPaths) {
        withCacheLock {
            configuredBookPaths = bookPaths
            configuredInternalPaths = internalPaths
            configurationGeneration += 1
            cached = nil
        }
    }

    /// The configuration a load starts under; `generation` decides whether its result may be cached.
    struct ConfigurationSnapshot {
        var generation: Int
        var bookPaths: RulesConfigPaths?
        var internalPaths: AppInternalPaths
        var cached: LoadResult?
    }

    static func snapshot() -> ConfigurationSnapshot {
        withCacheLock {
            ConfigurationSnapshot(
                generation: configurationGeneration,
                bookPaths: configuredBookPaths,
                internalPaths: configuredInternalPaths,
                cached: cached
            )
        }
    }

    /// Publishes `result` only if no `configure` happened since `generation` was captured.
    /// Returns whether the cache was updated.
    @discardableResult
    static func storeCached(_ result: LoadResult, ifGeneration generation: Int) -> Bool {
        withCacheLock {
            guard configurationGeneration == generation else { return false }
            cached = result
            return true
        }
    }

    static var currentBookPaths: RulesConfigPaths? {
        withCacheLock { configuredBookPaths }
    }

    static var currentInternalPaths: AppInternalPaths {
        withCacheLock { configuredInternalPaths }
    }

    func load(from bookPaths: RulesConfigPaths?, internalPaths: AppInternalPaths = RuleLoader.currentInternalPaths) -> LoadResult {
        load(bookPaths: bookPaths, internalPaths: internalPaths)
    }

    struct RuleMetadata {
        var schemaVersion: Int
        var sourceLabel: String
        var sourcePath: String
        var contentHash: String

        var fingerprint: String {
            "v\(schemaVersion):\(contentHash)"
        }

        var contentHashPrefix8: String {
            String(contentHash.prefix(8))
        }
    }

    struct LoadResult {
        /// `ruleSet.loadWarnings` says what went wrong while loading.
        var ruleSet: FilenameRuleSet
        var metadata: RuleMetadata
        var ruleSetVersion: Int

        var ruleSetFingerprint: String { metadata.fingerprint }

        init(
            ruleSet: FilenameRuleSet,
            metadata: RuleMetadata,
            ruleSetVersion: Int = 1
        ) {
            self.ruleSet = ruleSet
            self.metadata = metadata
            self.ruleSetVersion = ruleSetVersion
        }
    }

    func load() -> LoadResult {
        let snapshot = Self.snapshot()
        return load(from: snapshot.bookPaths, internalPaths: snapshot.internalPaths)
    }

    private func load(bookPaths: RulesConfigPaths?, internalPaths: AppInternalPaths) -> LoadResult {
        var warnings: [String] = []
        let ruleSetVersion = readRuleSetVersion(from: internalPaths.ruleSetStateURL)

        guard let paths = bookPaths else {
            return notConfiguredResult(ruleSetVersion: ruleSetVersion)
        }

        if var result = tryLoadFromDirectory(paths, label: "RulesBook", warnings: &warnings) {
            result.ruleSetVersion = ruleSetVersion
            return result
        }

        warnings.append("Rules could not be loaded from Rules Book at \(paths.configDirectoryURL.path).")
        logger.error(.import, "Rule loading failed — rule-dependent behavior unavailable", metadata: ["reasons": warnings.joined(separator: " | ")])
        // Deliberately FilenameRuleSet.empty(), not .fallback(): a broken/undecodable Rule Book
        // must fail closed in normal production runtime, never silently continue import/parse/
        // route decisions using built-in default rule content the user never configured.
        var unavailable = FilenameRuleSet.empty()
        unavailable.loadWarnings = warnings
        return LoadResult(
            ruleSet: unavailable,
            metadata: RuleMetadata(
                schemaVersion: unavailable.version,
                sourceLabel: "Fallback",
                sourcePath: "builtin:fallback",
                contentHash: hashHex(for: Data("fallback".utf8))
            ),
            ruleSetVersion: ruleSetVersion
        )
    }

    private func notConfiguredResult(ruleSetVersion: Int) -> LoadResult {
        logger.warning(.import, "RuleLoader: no Rules Book configured — rule-dependent behavior unavailable")
        // See load()'s failure path above: empty, not fallback() — no Rule Book configured
        // means rule-dependent production behavior stays unavailable, not silently defaulted.
        var unavailable = FilenameRuleSet.empty()
        unavailable.loadWarnings = ["No Rules Book configured."]
        return LoadResult(
            ruleSet: unavailable,
            metadata: RuleMetadata(
                schemaVersion: unavailable.version,
                sourceLabel: "NotConfigured",
                sourcePath: "not-configured",
                contentHash: hashHex(for: Data("not-configured".utf8))
            ),
            ruleSetVersion: ruleSetVersion
        )
    }

    func loadCached() -> LoadResult {
        let snapshot = Self.snapshot()
        if let cached = snapshot.cached,
           !shouldReloadCached(cached, bookPaths: snapshot.bookPaths) {
            return cached
        }
        let reloaded = load(bookPaths: snapshot.bookPaths, internalPaths: snapshot.internalPaths)
        Self.storeCached(reloaded, ifGeneration: snapshot.generation)
        return reloaded
    }

    func reloadCached() -> LoadResult {
        let snapshot = Self.snapshot()
        let loaded = load(bookPaths: snapshot.bookPaths, internalPaths: snapshot.internalPaths)
        Self.storeCached(loaded, ifGeneration: snapshot.generation)
        return loaded
    }

    // MARK: - Cache

    private static func withCacheLock<T>(_ action: () -> T) -> T {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return action()
    }

    private func shouldReloadCached(_ cached: LoadResult, bookPaths: RulesConfigPaths?) -> Bool {
        let path = cached.metadata.sourcePath
        guard !path.hasPrefix("builtin:") && path != "not-configured" else { return false }

        guard let paths = bookPaths else { return true }
        let hashes = compositeHash(paths: paths)
        let changed = hashes != cached.metadata.contentHash
        if changed {
            logger.info(.import, "Rule cache invalidated (schema file changed)", metadata: [
                "cachedFingerprint": cached.metadata.fingerprint
            ])
        }
        return changed
    }

    // MARK: - Loading

    private func tryLoadFromDirectory(_ paths: RulesConfigPaths, label: String, warnings: inout [String]) -> LoadResult? {
        guard FileManager.default.fileExists(atPath: paths.importFiltersURL.path) else {
            return nil
        }

        do {
            var ruleSet = try assembleRuleSet(from: paths, label: label, warnings: &warnings)
            let compileWarnings = ruleSet.compile()
            if !compileWarnings.isEmpty {
                warnings.append(contentsOf: compileWarnings.map { "\(label) compile warning: \($0)" })
            }
            ruleSet.loadWarnings = warnings
            let hash = compositeHash(paths: paths)
            let metadata = RuleMetadata(
                schemaVersion: ruleSet.version,
                sourceLabel: label,
                sourcePath: paths.importFiltersURL.path,
                contentHash: hash
            )
            logger.info(.import, "Rules loaded", metadata: [
                "source": label,
                "sampleIdPrefixCount": "\(ruleSet.sampleId.matches.count)",
                "ruleVersion": "\(ruleSet.version)",
                "fingerprint": metadata.fingerprint
            ])
            return LoadResult(ruleSet: ruleSet, metadata: metadata)
        } catch {
            warnings.append("\(label) rule assembly failed: \(error.localizedDescription)")
            logger.error(.import, "Rule assembly failed", metadata: ["source": label, "reason": error.localizedDescription])
            return nil
        }
    }

    // MARK: - Assembly

    private func assembleRuleSet(from paths: RulesConfigPaths, label: String, warnings: inout [String]) throws -> FilenameRuleSet {
        // D11: fail-fast — any missing file throws immediately
        let requiredFiles: [(URL, String)] = [
            (paths.importFiltersURL, "import_filters.json"),
            (paths.filenameTokenizationURL, "filename_tokenization.json"),
            (paths.sampleIdentificationURL, "sample_identification.json"),
            (paths.workflowURL, "workflow.json"),
        ]
        for (url, name) in requiredFiles where !FileManager.default.fileExists(atPath: url.path) {
            throw NSError(domain: "RuleLoader", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(label) \(name) missing at \(url.path)"])
        }

        let importFiltersFile = try loadAndDecode(ImportFiltersFile.self, from: paths.importFiltersURL, label: label)
        let tokenizationFile = try loadAndDecode(FilenameTokenizationFile.self, from: paths.filenameTokenizationURL, label: label)
        let sampleIdentFile = try loadAndDecode(SampleIdentificationFile.self, from: paths.sampleIdentificationURL, label: label)
        let workflowFile = try loadAndDecode(WorkflowFile.self, from: paths.workflowURL, label: label)

        var ruleSet = FilenameRuleSet(
            version: sampleIdentFile.version,
            tokenization: tokenizationFile.tokenization,
            sources: tokenizationFile.sources,
            sampleId: sampleIdentFile.sampleId,
            measurementNameRules: workflowFile.measurementNameRules,
            measurementTagRules: workflowFile.measurementTagRules,
            channel: tokenizationFile.channel,
            registry: nil,
            importRules: importFiltersFile.importRules,
            substrateConfig: sampleIdentFile.substrateConfig,
            workflowDeclaredInputs: workflowFile.declaredInputsByWorkflowID
        )

        // library_import_rules.json: registry only (optional)
        if FileManager.default.fileExists(atPath: paths.libraryImportRulesURL.path) {
            do {
                ruleSet.registry = try loadAndDecode(LibraryImportRulesFile.self, from: paths.libraryImportRulesURL, label: label).registry
            } catch {
                // failure-handled: an optional file; the reason goes into the load warnings the user sees
                warnings.append("\(error.localizedDescription). Its registry settings are not used.")
            }
        }

        let schemaWarnings = migrateRuleSetSchemaIfNeeded(ruleSet: &ruleSet, sourceLabel: label)
        warnings.append(contentsOf: schemaWarnings)
        return ruleSet
    }

    // MARK: - Decode helpers

    private func loadAndDecode<T: Decodable>(_ type: T.Type, from url: URL, label: String) throws -> T {
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw NSError(domain: "RuleLoader", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to decode \(url.lastPathComponent) from \(label): \(error.localizedDescription)"])
        }
    }

    // MARK: - Schema migration

    private func migrateRuleSetSchemaIfNeeded(
        ruleSet: inout FilenameRuleSet,
        sourceLabel: String
    ) -> [String] {
        return []
    }

    // MARK: - Hash

    private func compositeHash(paths: RulesConfigPaths) -> String {
        var parts: [Data] = []
        for url in paths.allSchemaFileURLs {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                logger.warning(.import, "RuleLoader: schema file unreadable; left out of the rules hash", metadata: [
                    "file": url.lastPathComponent, "reason": error.localizedDescription
                ])
                continue
            }
            parts.append(Data(url.lastPathComponent.utf8))
            parts.append(data)
        }
        return hashHex(for: parts.reduce(into: Data(), { $0.append($1) }))
    }

    private func hashHex(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - RuleSetState IO (§1.4)

    private struct RuleSetState: Codable {
        var version: Int = 1
        var ruleSetVersion: Int
        var updatedAt: Date
    }

    private func readRuleSetState(from url: URL) -> RuleSetState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return RuleSetState(ruleSetVersion: 1, updatedAt: Date())
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(RuleSetState.self, from: Data(contentsOf: url))
        } catch {
            // failure-handled: logged; the count restarts at 1 so rules stay usable
            logger.error(.import, "rule_set_state.json could not be read; the rules version count restarts at 1",
                         metadata: ["path": url.path, "reason": error.localizedDescription])
            return RuleSetState(ruleSetVersion: 1, updatedAt: Date())
        }
    }

    private func readRuleSetVersion(from url: URL) -> Int {
        readRuleSetState(from: url).ruleSetVersion
    }

    /// Increments ruleSetVersion by 1 and atomically persists to rule_set_state.json.
    /// Call after a successful Rules Panel save (single section or Save All).
    @discardableResult
    func bumpRuleSetVersion() -> Result<Int, Error> {
        let url = Self.withCacheLock { Self.configuredInternalPaths }.ruleSetStateURL
        var state = readRuleSetState(from: url)
        state.ruleSetVersion += 1
        state.updatedAt = Date()
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error(.import, "rule_set_state.json write failed",
                         metadata: ["error": error.localizedDescription])
            return .failure(error)
        }
        let newVersion = state.ruleSetVersion
        Self.withCacheLock { Self.cached?.ruleSetVersion = newVersion }
        logger.info(.import, "ruleSetVersion bumped",
                    metadata: ["version": "\(newVersion)"])
        return .success(newVersion)
    }
}

// MARK: - Per-file Decodable types

private struct ImportFiltersFile: Decodable {
    let version: Int
    let `import`: ImportSection

    var importRules: FilenameRuleSet.ImportRules {
        FilenameRuleSet.ImportRules(
            supportedFileExtensions: `import`.supportedFileExtensions,
            ignoredFileExtensions: `import`.ignoredFileExtensions
        )
    }

    struct ImportSection: Decodable {
        let supportedFileExtensions: [String]
        let ignoredFileExtensions: [String]
    }
}

private struct FilenameTokenizationFile: Decodable {
    let version: Int
    let tokenization: FilenameRuleSet.Tokenization
    let sources: [FilenameRuleSet.Source]
    let channel: FilenameRuleSet.ChannelRules
}

private struct SampleIdentificationFile: Decodable {
    let version: Int
    let sampleId: FilenameRuleSet.SampleIdRules
    let substrateConfig: FilenameRuleSet.SubstrateConfig?

    private enum TopKeys: String, CodingKey { case version, sampleId, substrate }
    private enum SubstrateKeys: String, CodingKey { case materials }

    // v3 material/treatment/orientation intermediate types for inline conversion
    private struct V3Material: Decodable {
        var id: String
        var tokens: [String]
        var aliases: [String]
        var displayName: String
    }
    private struct V3Treatment: Decodable {
        var id: String
        var displayName: String
        var keywords: [String]
        var standaloneTokens: [String]
        var containsTokens: [String]
    }
    private struct V3OrientationConfig: Decodable {
        struct Row: Decodable {
            var id: String
            var tokens: [String]
            var aliases: [String]
        }
        var rows: [Row]
    }
    private struct V3SubstrateSection: Decodable {
        var materials: [V3Material]
        var treatments: [V3Treatment]
        var orientations: V3OrientationConfig
    }

    init(from decoder: Decoder) throws {
        let top = try decoder.container(keyedBy: TopKeys.self)
        version = try top.decode(Int.self, forKey: .version)
        sampleId = try top.decodeIfPresent(FilenameRuleSet.SampleIdRules.self, forKey: .sampleId) ?? .init()
        let sub = try top.nestedContainer(keyedBy: SubstrateKeys.self, forKey: .substrate)

        if version >= 4 {
            // v4: materials/treatments/orientations as SubstrateEntry[]
            substrateConfig = try FilenameRuleSet.SubstrateConfig(from: top.superDecoder(forKey: .substrate))
        } else if sub.contains(.materials) {
            // v3: structured substrate — convert inline to v4
            let v3 = try V3SubstrateSection(from: top.superDecoder(forKey: .substrate))
            substrateConfig = Self.convertV3ToV4(v3)
        } else {
            substrateConfig = nil
        }
    }

    private static func convertV3ToV4(_ v3: V3SubstrateSection) -> FilenameRuleSet.SubstrateConfig {
        let materials: [FilenameRuleSet.SubstrateEntry] = v3.materials.map { m in
            var matches: [FilenameRuleSet.MatchSpec] = []
            for token in m.tokens where token.uppercased() != m.displayName.uppercased() {
                matches.append(.init(type: .equals, value: token))
            }
            for alias in m.aliases {
                matches.append(.init(type: .equals, value: alias))
            }
            return FilenameRuleSet.SubstrateEntry(displayName: m.displayName, matches: matches)
        }
        let treatments: [FilenameRuleSet.SubstrateEntry] = v3.treatments.map { t in
            var matches: [FilenameRuleSet.MatchSpec] = []
            for token in t.standaloneTokens {
                matches.append(.init(type: .equals, value: token))
            }
            for token in t.containsTokens {
                matches.append(.init(type: .contains, value: token))
            }
            for kw in t.keywords
            where !t.standaloneTokens.contains(kw) && !t.containsTokens.contains(kw) {
                matches.append(.init(type: .contains, value: kw))
            }
            return FilenameRuleSet.SubstrateEntry(displayName: t.displayName, matches: matches)
        }
        let orientations: [FilenameRuleSet.SubstrateEntry] = v3.orientations.rows.map { row in
            var matches: [FilenameRuleSet.MatchSpec] = []
            for token in row.tokens where token != row.id {
                matches.append(.init(type: .equals, value: token))
            }
            for alias in row.aliases {
                matches.append(.init(type: .equals, value: alias))
            }
            return FilenameRuleSet.SubstrateEntry(displayName: row.id, matches: matches)
        }
        return FilenameRuleSet.SubstrateConfig(
            materials: materials,
            treatments: treatments,
            orientations: orientations
        )
    }
}

private struct WorkflowFile: Decodable {
    let version: Int
    let sharedInputs: [WorkflowDeclaredInput]?
    let workflows: [WorkflowEntry]
    let measurementTagRules: [FilenameRuleSet.MapRule]

    var measurementNameRules: [FilenameRuleSet.MapRule] {
        workflows.flatMap { wf in
            wf.matchRules.map { spec in FilenameRuleSet.MapRule(match: spec, value: wf.id) }
        }
    }

    var declaredInputsByWorkflowID: [String: [WorkflowDeclaredInput]] {
        let shared = sharedInputs ?? WorkflowFileDraft.defaultSharedInputs
        var map: [String: [WorkflowDeclaredInput]] = [:]
        for wf in workflows {
            let usesShared = wf.usesSharedInputs ?? ["device"]
            let sharedForWF = shared.filter { usesShared.contains($0.id) }
            map[wf.id] = sharedForWF + (wf.inputs ?? [])
        }
        return map
    }

    struct WorkflowEntry: Decodable {
        let id: String
        let matchRules: [FilenameRuleSet.MatchSpec]
        let usesSharedInputs: [String]?
        let inputs: [WorkflowDeclaredInput]?
    }
}

struct LibraryImportRulesFile: Decodable {
    let version: Int
    let registry: FilenameRuleSet.RegistryRules?
    let `import`: ImportSection?

    var importRules: FilenameRuleSet.ImportRules? {
        guard let imp = `import` else { return nil }
        return FilenameRuleSet.ImportRules(
            supportedFileExtensions: imp.supportedFileExtensions,
            ignoredFileExtensions: imp.ignoredFileExtensions
        )
    }

    struct ImportSection: Decodable {
        let supportedFileExtensions: [String]
        let ignoredFileExtensions: [String]
    }
}


// Load the configured Rules Book for commands that start before the app.
extension RuleLoader {
    static func configureRulesLikeTheApp() -> String {
        MainActor.assumeIsolated {
            let settings = RulesBookSettings()
            guard let paths = settings.rulesBookPaths else {
                if let problem = settings.loadProblem { return "\(problem). Table files stay Source-only." }
                return "No Rules Book is configured on this Mac: table files stay Source-only."
            }
            RuleLoader.configure(bookPaths: paths, internalPaths: settings.internalPaths)
            _ = RuleLoader.shared.reloadCached()
            return "Rules Book in use: \(paths.configDirectoryURL.path)"
        }
    }
}
