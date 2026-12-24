import Foundation

/// Pure interpretation of a finished publish script run.
enum PublishOutcomeResolver {
    static let noChangesMarker = "No web snapshot changes"

    static let heldExitCode: Int32 = 4
    private static let heldPrefix = "HELD "
    private static let conflictPrefix = "[publish-web] Conflict: "

    static func resolve(exitCode: Int32, outputLines: [PublishOutputLine]) -> PublishOutcome {
        if exitCode == 0 {
            let hasNoChanges = outputLines.contains { $0.line.contains(noChangesMarker) }
            return hasNoChanges ? .noChanges : .pushedToRemote
        }
        if exitCode == heldExitCode, let removals = outputLines.lazy.compactMap(heldRemovals).first { return .held(removals) }
        if let conflict = outputLines.last(where: { $0.line.hasPrefix(conflictPrefix) }) {
            return .failed(stage: .conflict, summary: String(conflict.line.dropFirst(conflictPrefix.count)))
        }
        return .failed(stage: failureStage(outputLines: outputLines), summary: failureSummary(exitCode: exitCode, outputLines: outputLines))
    }

    private static func heldRemovals(_ entry: PublishOutputLine) -> WebPublishRemovals? {
        guard entry.kind == .stdout, entry.line.hasPrefix(heldPrefix) else { return nil }
        return try? JSONDecoder().decode(WebPublishRemovals.self, from: Data(entry.line.dropFirst(heldPrefix.count).utf8))
    }

    static func failureStage(outputLines: [PublishOutputLine]) -> PublishFailureStage {
        for entry in outputLines.reversed() {
            let line = entry.line
            guard line.hasPrefix("[publish-web] ") else { continue }
            if line.contains("Exporting") { return .export }
            if line.contains("Validating") { return .validate }
            if line.contains("Checking") { return .check }
            if line.contains("Publishing") { return .publish }
        }
        return .process
    }

    static func failureSummary(exitCode: Int32, outputLines: [PublishOutputLine]) -> String {
        if let stderrLine = outputLines.reversed().first(where: { $0.kind == .stderr })?.line.trimmingCharacters(in: .whitespacesAndNewlines),
           !stderrLine.isEmpty {
            return stderrLine
        }
        if let lastLine = outputLines.last?.line.trimmingCharacters(in: .whitespacesAndNewlines), !lastLine.isEmpty {
            return lastLine
        }
        return "Publish script exited with code \(exitCode)."
    }
}
