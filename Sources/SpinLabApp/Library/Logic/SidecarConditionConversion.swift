import Foundation
import SpinLabCore
import SpinLabDomain

/// One-time conversion of legacy `measuring_condition.json` Condition values in V1 sidecars
/// (`*.spinlab.json`) to workflow-declared typed inputs (`WorkflowInputRecognizer`, #407).
///
/// Each modified sidecar is copied byte-for-byte under `_spinlab/backups/` before it is rewritten,
/// and once every file is done a completion marker stops any later run.
struct SidecarConditionConversion {
    static let completionRelativePath = "_spinlab/migrations/workflow_declared_conditions.json"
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

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let backupFolder = "\(Self.backupsRelativePath)/condition-conversion-\(formatter.string(from: now))"

        let recognizer = WorkflowInputRecognizer()
        let decoder = Self.makeDecoder()
        let encoder = Self.makeEncoder()
        var convertedCount = 0
        var unchangedCount = 0
        var failures: [String] = []

        for url in sidecars {
            let relPath = relativePath(of: url)
            do {
                let originalData = try Data(contentsOf: url)
                let sidecar = try decoder.decode(SpinLabFileSidecar.self, from: originalData)
                let outcome = evaluate(sidecar: sidecar, sidecarURL: url, recognizer: recognizer)
                for ambiguity in outcome.ambiguities {
                    AppLogger.shared.warning(.library, "Sidecar condition conversion notice", metadata: [
                        "path": relPath,
                        "detail": ambiguity
                    ])
                }
                guard outcome.didChange else {
                    unchangedCount += 1
                    continue
                }
                let backupURL = try resolver.absoluteURL(for: "\(backupFolder)/\(relPath)")
                try writer.write(originalData, to: backupURL)
                let encoded = try encoder.encode(outcome.updatedSidecar)
                try writer.write(encoded, to: url)
                convertedCount += 1
            } catch {
                failures.append("\(relPath): \(error.localizedDescription)")
            }
        }

        guard failures.isEmpty else {
            throw AppError.io(failures.joined(separator: "; "))
        }

        let completion: [String: String] = [
            "convertedAt": ISO8601DateFormatter().string(from: now),
            "convertedSidecars": String(convertedCount),
            "unchangedSidecars": String(unchangedCount)
        ]
        let completionData = try JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys])
        try writer.write(completionData, to: completionURL)
    }

    // MARK: - Evaluation

    private struct EvaluationOutcome {
        let updatedSidecar: SpinLabFileSidecar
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

        let measurementFileName = sidecarURL.lastPathComponent.replacingOccurrences(of: ".spinlab.json", with: "")
        let fileStem = URL(fileURLWithPath: measurementFileName).deletingPathExtension().lastPathComponent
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
        var newOverrides: [String: ManualValueOverride] = [:]
        var ambiguities: [String] = []

        for (key, override) in sidecar.userOverrides.conditions {
            let oldSnapValue = oldSnapshotConditions[key]?.value
            if override.value == oldSnapValue, let newSnap = newSnapshotConditions[key] {
                if newSnap.value != override.value {
                    ambiguities.append("Stale override '\(key)=\(override.value)' matched old rule snapshot; cleared in favor of '\(newSnap.value)'.")
                }
            } else if override.value == oldSnapValue, newSnapshotConditions[key] == nil {
                newOverrides[key] = override
                ambiguities.append("Override '\(key)=\(override.value)' matched old rule snapshot, but workflow '\(workflowID)' no longer declares '\(key)'; preserved.")
            } else {
                newOverrides[key] = override
            }
        }

        var updated = sidecar
        updated.ruleSnapshot.fields.conditions = newSnapshotConditions
        updated.userOverrides.conditions = newOverrides

        let didChange = updated.ruleSnapshot.fields.conditions != oldSnapshotConditions
            || updated.userOverrides.conditions != sidecar.userOverrides.conditions

        return EvaluationOutcome(
            updatedSidecar: updated,
            didChange: didChange,
            ambiguities: ambiguities
        )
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
