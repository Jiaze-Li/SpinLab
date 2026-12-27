import Foundation
import SpinLabCore
import SpinLabDomain

/// One-time conversion of legacy `measuring_condition.json` Condition values in V1 sidecars
/// (`*.spinlab.json`) to workflow-declared typed inputs (`WorkflowInputRecognizer`, #407).
///
/// Each modified sidecar is copied byte-for-byte under `_spinlab/backups/` before it is rewritten,
/// converted paths are recorded incrementally so interrupted runs never overwrite first-run backups,
/// and once every file is done a completion marker stops any later run.
struct SidecarConditionConversion {
    static let completionRelativePath = "_spinlab/migrations/workflow_declared_conditions.json"
    static let convertedPathsRelativePath = "_spinlab/migrations/workflow_declared_conditions_done.json"
    static let backupsRelativePath = "_spinlab/backups"

    let rootURL: URL
    var ruleSet: FilenameRuleSet
    var rulesConfigDirectoryURL: URL?
    var internalPaths: AppInternalPaths = RuleLoader.currentInternalPaths
    var writer: AtomicFileWritingCapability = AtomicFileWriter()
    var now = Date()

    init(
        rootURL: URL,
        ruleSet: FilenameRuleSet = RuleLoader.shared.load().ruleSet,
        rulesConfigDirectoryURL: URL? = RuleLoader.currentBookPaths?.configDirectoryURL,
        internalPaths: AppInternalPaths = RuleLoader.currentInternalPaths,
        writer: AtomicFileWritingCapability = AtomicFileWriter(),
        now: Date = Date()
    ) {
        self.rootURL = rootURL
        self.ruleSet = ruleSet
        self.rulesConfigDirectoryURL = rulesConfigDirectoryURL
        self.internalPaths = internalPaths
        self.writer = writer
        self.now = now
    }

    /// Converts all V1 sidecars once; backs up each modified file under `_spinlab/backups/` first.
    func runIfNeeded() throws {
        if let blocker = validateMigrationPreconditions() {
            AppLogger.shared.warning(.library, "Sidecar condition conversion skipped; preserving measuring_condition.json", metadata: [
                "rootPath": rootURL.path,
                "reason": blocker
            ])
            return
        }

        let fileManager = FileManager.default
        let resolver = LibraryPathResolver(libraryRootURL: rootURL)
        let completionURL = try resolver.absoluteURL(for: Self.completionRelativePath)
        guard !fileManager.fileExists(atPath: completionURL.path) else { return }

        let backupsRootURL = try resolver.absoluteURL(for: Self.backupsRelativePath)
        let existingBackupFolder: String?
        if fileManager.fileExists(atPath: backupsRootURL.path) {
            do {
                existingBackupFolder = try fileManager.contentsOfDirectory(atPath: backupsRootURL.path)
                    .sorted()
                    .first(where: { $0.hasPrefix("condition-conversion-") })
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition conversion failed to inspect backups directory", metadata: [
                    "path": Self.backupsRelativePath,
                    "reason": error.localizedDescription
                ])
                throw error
            }
        } else {
            existingBackupFolder = nil
        }
        let backupFolder: String
        if let existingBackupFolder {
            backupFolder = "\(Self.backupsRelativePath)/\(existingBackupFolder)"
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            backupFolder = "\(Self.backupsRelativePath)/condition-conversion-\(formatter.string(from: now))"
        }

        let sidecars = try enumerateSidecarURLs()
        if sidecars.isEmpty {
            var ioFailures: [String] = []
            removeLegacyMeasuringConditionIfComplete(
                fileManager: fileManager,
                resolver: resolver,
                backupFolder: backupFolder,
                ioFailures: &ioFailures
            )
            var completion: [String: Any] = [
                "convertedAt": ISO8601DateFormatter().string(from: now),
                "convertedSidecars": "0",
                "unchangedSidecars": "0"
            ]
            if !ioFailures.isEmpty {
                completion["failedSidecars"] = ioFailures
                completion["preservedLegacyMeasuringCondition"] = "cleanup_failed"
            }
            let completionData = try JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys])
            try writer.write(completionData, to: completionURL)
            return
        }

        let doneURL = try resolver.absoluteURL(for: Self.convertedPathsRelativePath)
        try fileManager.createDirectory(at: doneURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var donePaths: Set<String> = fileManager.fileExists(atPath: doneURL.path)
            ? try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: doneURL))
            : []

        let recognizer = WorkflowInputRecognizer()
        let decoder = Self.makeDecoder()
        var convertedCount = 0
        var unchangedCount = 0
        var skippedCorruptPaths: [String] = []
        var ioFailures: [String] = []

        for url in sidecars {
            let relPath = relativePath(of: url)
            if donePaths.contains(relPath) {
                unchangedCount += 1
                continue
            }
            let originalData: Data
            let sidecar: SpinLabFileSidecar
            do {
                originalData = try Data(contentsOf: url)
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition conversion failed to read sidecar", metadata: [
                    "path": relPath,
                    "reason": error.localizedDescription
                ])
                ioFailures.append("\(relPath): \(error.localizedDescription)")
                continue
            }
            do {
                sidecar = try decoder.decode(SpinLabFileSidecar.self, from: originalData)
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition conversion skipped undecodable sidecar", metadata: [
                    "path": relPath,
                    "reason": error.localizedDescription
                ])
                skippedCorruptPaths.append(relPath)
                continue
            }

            do {
                let outcome = evaluate(sidecar: sidecar, sidecarURL: url, recognizer: recognizer)
                for key in outcome.retainedKeys.sorted() {
                    AppLogger.shared.warning(.library, "Condition conversion kept an existing value without a replacement", metadata: [
                        "path": relPath, "condition": key
                    ])
                }
                for ambiguity in outcome.ambiguities {
                    AppLogger.shared.warning(.library, "Sidecar condition conversion notice", metadata: [
                        "path": relPath,
                        "detail": ambiguity
                    ])
                }
                guard outcome.didChange else {
                    unchangedCount += 1
                    donePaths.insert(relPath)
                    continue
                }
                let updatedData = try rewriteSidecarJSON(
                    originalData: originalData,
                    newSnapshotConditions: outcome.newSnapshotConditions,
                    clearedOverrideKeys: outcome.clearedOverrideKeys
                )
                let backupURL = try resolver.absoluteURL(for: "\(backupFolder)/\(relPath)")
                if !fileManager.fileExists(atPath: backupURL.path) {
                    try writer.write(originalData, to: backupURL)
                }
                try writer.write(updatedData, to: url)
                donePaths.insert(relPath)
                try writer.write(JSONEncoder().encode(donePaths.sorted()), to: doneURL)
                convertedCount += 1
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition conversion failed to update sidecar", metadata: [
                    "path": relPath,
                    "reason": error.localizedDescription
                ])
                ioFailures.append("\(relPath): \(error.localizedDescription)")
            }
        }

        do {
            try writer.write(JSONEncoder().encode(donePaths.sorted()), to: doneURL)
        } catch {
            AppLogger.shared.error(.library, "Sidecar condition conversion failed to persist progress", metadata: [
                "path": Self.convertedPathsRelativePath,
                "reason": error.localizedDescription
            ])
            ioFailures.append("\(Self.convertedPathsRelativePath): \(error.localizedDescription)")
        }

        let conversionComplete = ioFailures.isEmpty && skippedCorruptPaths.isEmpty
        var preservedReason: String?
        if conversionComplete {
            removeLegacyMeasuringConditionIfComplete(
                fileManager: fileManager,
                resolver: resolver,
                backupFolder: backupFolder,
                ioFailures: &ioFailures
            )
            if !ioFailures.isEmpty {
                preservedReason = "cleanup_failed"
            }
        } else {
            preservedReason = "conversion_incomplete"
            AppLogger.shared.warning(.library, "Preserving measuring_condition.json because sidecar condition conversion was incomplete", metadata: [
                "skippedCorruptCount": String(skippedCorruptPaths.count),
                "ioFailureCount": String(ioFailures.count)
            ])
        }

        var completion: [String: Any] = [
            "convertedAt": ISO8601DateFormatter().string(from: now),
            "convertedSidecars": String(convertedCount),
            "unchangedSidecars": String(unchangedCount)
        ]
        if !skippedCorruptPaths.isEmpty {
            completion["skippedCorruptSidecars"] = skippedCorruptPaths
        }
        if !ioFailures.isEmpty {
            completion["failedSidecars"] = ioFailures
        }
        if let preservedReason {
            completion["preservedLegacyMeasuringCondition"] = preservedReason
        }
        let completionData = try JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys])
        try writer.write(completionData, to: completionURL)
    }

    private func removeLegacyMeasuringConditionIfComplete(
        fileManager: FileManager,
        resolver: LibraryPathResolver,
        backupFolder: String,
        ioFailures: inout [String]
    ) {
        guard let configDir = rulesConfigDirectoryURL else { return }
        let legacyURL = configDir.appendingPathComponent("measuring_condition.json")
        guard fileManager.fileExists(atPath: legacyURL.path) else { return }

        do {
            let legacyData = try Data(contentsOf: legacyURL)
            let backupURL = try resolver.absoluteURL(for: "\(backupFolder)/measuring_condition.json")
            if !fileManager.fileExists(atPath: backupURL.path) {
                try writer.write(legacyData, to: backupURL)
            }
            try fileManager.removeItem(at: legacyURL)
            AppLogger.shared.info(.library, "Removed legacy measuring_condition.json after sidecar condition conversion completed", metadata: [
                "path": legacyURL.path
            ])
        } catch {
            AppLogger.shared.error(.library, "Failed to back up or remove legacy measuring_condition.json", metadata: [
                "path": legacyURL.path,
                "reason": error.localizedDescription
            ])
            ioFailures.append("measuring_condition.json: \(error.localizedDescription)")
        }
    }

    // MARK: - Evaluation & JSON Patch

    struct EvaluationOutcome {
        let newSnapshotConditions: [String: SourcedValue]
        let retainedKeys: Set<String>
        let clearedOverrideKeys: Set<String>
        let didChange: Bool
        let ambiguities: [String]
    }

    func evaluate(
        sidecar: SpinLabFileSidecar,
        sidecarURL: URL,
        recognizer: WorkflowInputRecognizer
    ) -> EvaluationOutcome {
        let workflowID = sidecar.resolvedWorkflow
        let declaredInputs = ruleSet.declaredInputs(forWorkflowID: workflowID)

        let measurementFileURL: URL
        if !sidecar.sourceFilePath.isEmpty {
            measurementFileURL = URL(fileURLWithPath: sidecar.sourceFilePath)
        } else {
            let sidecarName = sidecarURL.lastPathComponent
            let stripped = sidecarName.hasSuffix(".spinlab.json")
                ? String(sidecarName.dropLast(".spinlab.json".count))
                : sidecarName
            measurementFileURL = URL(fileURLWithPath: stripped)
        }
        let fileStem = measurementFileURL.deletingPathExtension().lastPathComponent
        let folderLayers = folderTokens(fromSourceFilePath: sidecar.sourceFilePath)

        let recognition = recognizer.recognize(
            fileStem: fileStem,
            folderTokensByLayer: folderLayers,
            declaredInputs: declaredInputs,
            separators: ruleSet.tokenization.separators
        )

        let scope = workflowID.isEmpty ? "shared" : workflowID
        var newSnapshotConditions: [String: SourcedValue] = [:]
        for (id, typed) in recognition.typedValues {
            newSnapshotConditions[id] = SourcedValue(
                value: typed.displayText,
                source: "workflow:\(scope).\(id)"
            )
        }

        let oldSnapshotConditions = sidecar.ruleSnapshot.fields.conditions
        var clearedOverrideKeys: Set<String> = []
        var ambiguities: [String] = []

        for (key, override) in sidecar.userOverrides.conditions {
            if let newSnap = newSnapshotConditions[key] {
                // AHE/MR have only just gained a temperature declaration. A match
                // with their old estimate is not proof that a human override is stale.
                let keepTemperature = key == "temperature" && ["ahe", "mr"].contains(workflowID.lowercased())
                if !keepTemperature, oldSnapshotConditions[key]?.value == override.value {
                    clearedOverrideKeys.insert(key)
                } else if newSnap.value != override.value {
                    ambiguities.append("Manual override '\(key)=\(override.value)' differs from new workflow input '\(newSnap.value)'; preserved.")
                }
            }
        }

        // Sidecars do not prove that the instrument recorded a substitute. Preserve
        // both the value and its original source. Never clear an override on a carry-over.
        var retainedKeys = Set<String>()
        for (key, value) in oldSnapshotConditions where newSnapshotConditions[key] == nil {
            if key == "shift", recognition.typedValues["phiOffset"] != nil { continue }
            newSnapshotConditions[key] = value
            retainedKeys.insert(key)
        }

        let didChange = newSnapshotConditions != oldSnapshotConditions || !clearedOverrideKeys.isEmpty

        return EvaluationOutcome(
            newSnapshotConditions: newSnapshotConditions,
            retainedKeys: retainedKeys,
            clearedOverrideKeys: clearedOverrideKeys,
            didChange: didChange,
            ambiguities: ambiguities
        )
    }

    /// Patches `ruleSnapshot.fields.conditions` (and removes any cleared stale entries from
    /// `userOverrides.conditions`) in the raw JSON dictionary so unmodeled sidecar fields and
    /// remaining manual overrides are preserved verbatim.
    private func rewriteSidecarJSON(
        originalData: Data,
        newSnapshotConditions: [String: SourcedValue],
        clearedOverrideKeys: Set<String>
    ) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: originalData) as? [String: Any] else {
            throw AppError.io("Sidecar root is not a JSON object.")
        }

        let encoder = Self.makeEncoder()
        let encodedConditions = try JSONSerialization.jsonObject(with: encoder.encode(newSnapshotConditions))

        var ruleSnapshot = (root["ruleSnapshot"] as? [String: Any]) ?? [:]
        var fields = (ruleSnapshot["fields"] as? [String: Any]) ?? [:]
        fields["conditions"] = encodedConditions
        ruleSnapshot["fields"] = fields
        root["ruleSnapshot"] = ruleSnapshot

        if !clearedOverrideKeys.isEmpty,
           var userOverrides = root["userOverrides"] as? [String: Any],
           var overrideConditions = userOverrides["conditions"] as? [String: Any] {
            for key in clearedOverrideKeys {
                overrideConditions.removeValue(forKey: key)
            }
            userOverrides["conditions"] = overrideConditions
            root["userOverrides"] = userOverrides
        }

        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    private func folderTokens(fromSourceFilePath path: String) -> [[String]] {
        guard !path.isEmpty else { return [] }
        let fileURL = URL(fileURLWithPath: path)
        let parent = fileURL.deletingLastPathComponent().lastPathComponent
        let grandparent = fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        var layers: [[String]] = []
        for name in [parent, grandparent] where !name.isEmpty && name != "/" {
            layers.append(SampleTokenization.split(name, separators: ruleSet.tokenization.separators))
        }
        return layers
    }

    func enumerateSidecarURLs() throws -> [URL] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "_spinlab" {
                enumerator.skipDescendants()
                continue
            }
            guard url.lastPathComponent.hasSuffix(".spinlab.json") else { continue }
            urls.append(url)
        }
        return urls.sorted { $0.path < $1.path }
    }

    func relativePath(of url: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
