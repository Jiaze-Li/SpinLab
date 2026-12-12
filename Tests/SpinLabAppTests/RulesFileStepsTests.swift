import Foundation
import Testing
@testable import SpinLabApp

@Suite("Rules file steps report failures (area rule R1, #423)")
struct RulesFileStepsTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RulesFileStepsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Removing a failure marker: an existing marker goes, a missing one is not an error")
    func removeFailureMarker() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("migration_failed.json")
        try Data("{}".utf8).write(to: marker)

        RulesFileSteps.removeFailureMarker(marker, fileManager: .default)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        RulesFileSteps.removeFailureMarker(marker, fileManager: .default)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("Legacy file for the backup: read when present, nil when unreadable")
    func readLegacyForBackup() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = dir.appendingPathComponent("measuring_condition.json")
        #expect(RulesFileSteps.readLegacyForBackup(legacy) == nil)
        try Data("{\"a\":1}".utf8).write(to: legacy)
        #expect(RulesFileSteps.readLegacyForBackup(legacy) == Data("{\"a\":1}".utf8))
    }

    @Test("Workflow schema version: missing file and broken file both give nil")
    func workflowSchemaVersion() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(WorkflowRulesMigration.workflowSchemaVersion(in: dir) == nil)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("workflow.json"))
        #expect(WorkflowRulesMigration.workflowSchemaVersion(in: dir) == nil)
        try Data("{\"version\":4}".utf8).write(to: dir.appendingPathComponent("workflow.json"))
        #expect(WorkflowRulesMigration.workflowSchemaVersion(in: dir) == 4)
    }
}
