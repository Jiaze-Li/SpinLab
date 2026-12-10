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
    var writer: AtomicFileWritingCapability = AtomicFileWriter()
    var now = Date()

    init(
        rootURL: URL,
        ruleSet: FilenameRuleSet = RuleLoader.shared.load().ruleSet,
        writer: AtomicFileWritingCapability = AtomicFileWriter(),
        now: Date = Date()
    ) {
        self.rootURL = rootURL
        self.ruleSet = ruleSet
        self.writer = writer
        self.now = now
    }

    /// Converts all V1 sidecars once; backs up each modified file under `_spinlab/backups/` first.
    func runIfNeeded() throws {
        guard !ruleSet.workflowDeclaredInputs.isEmpty else { return }

        let fileManager = FileManager.default
        let resolver = LibraryPathResolver(libraryRootURL: rootURL)
        let completionURL = try resolver.absoluteURL(for: Self.completionRelativePath)
        guard !fileManager.fileExists(atPath: completionURL.path) else { return }

        let sidecars = try enumerateSidecarURLs()
        guard !sidecars.isEmpty else { return }

        let doneURL = try resolver.absoluteURL(for: Self.convertedPathsRelativePath)
        try fileManager.createDirectory(at: doneURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var donePaths: Set<String> = fileManager.fileExists(atPath: doneURL.path)
            ? try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: doneURL))
            : []

        let existingBackupFolder = try? fileManager.contentsOfDirectory(atPath: resolver.absoluteURL(for: Self.backupsRelativePath).path)
            .sorted()
            .first(where: { $0.hasPrefix("condition-conversion-") })
        let backupFolder: String
        if let existingBackupFolder {
            backupFolder = "\(Self.backupsRelativePath)/\(existingBackupFolder)"
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            backupFolder = "\(Self.backupsRelativePath)/condition-conversion-\(formatter.string(from: now))"
        }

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
                    newSnapshotConditions: outcome.newSnapshotConditions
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

        try? writer.write(JSONEncoder().encode(donePaths.sorted()), to: doneURL)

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
        let completionData = try JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys])
        try writer.write(completionData, to: completionURL)
    }

    // MARK: - Evaluation & JSON Patch

    private struct EvaluationOutcome {
        let newSnapshotConditions: [String: SourcedValue]
        let didChange: Bool
        let ambiguities: [String]
    }

    private func evaluate(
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
        var ambiguities: [String] = []

        for (key, override) in sidecar.userOverrides.conditions {
            if let newSnap = newSnapshotConditions[key], newSnap.value != override.value {
                ambiguities.append("Manual override '\(key)=\(override.value)' differs from new workflow input '\(newSnap.value)'; preserved.")
            }
        }

        let didChange = newSnapshotConditions != oldSnapshotConditions

        return EvaluationOutcome(
            newSnapshotConditions: newSnapshotConditions,
            didChange: didChange,
            ambiguities: ambiguities
        )
    }

    /// Patches only `ruleSnapshot.fields.conditions` in the raw JSON dictionary so any unmodeled
    /// sidecar fields and manual overrides are preserved verbatim.
    private func rewriteSidecarJSON(
        originalData: Data,
        newSnapshotConditions: [String: SourcedValue]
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

    private func enumerateSidecarURLs() throws -> [URL] {
        let batchesURL = rootURL.appending(path: "batches", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: batchesURL.path) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: batchesURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasSuffix(".spinlab.json") else { continue }
            urls.append(url)
        }
        return urls.sorted { $0.path < $1.path }
    }

    private func relativePath(of url: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    private static func makeDecoder() -> JSONDecoder {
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
