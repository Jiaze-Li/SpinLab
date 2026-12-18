import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V2.7.0 Audit Logger")
struct V270AuditLoggerTests {
    @Test("import apply event is written to app support and library sinks")
    func writesDualSinksWithSameEventPayload() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-audit-\(UUID().uuidString)", isDirectory: true)
        let appSupport = root.appendingPathComponent("app_support", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logger = AuditLogger(
            fileManager: .default,
            appSupportBaseURL: appSupport,
            maxLogFileBytes: 4096
        )
        let event = AuditEvent(
            eventID: UUID().uuidString,
            timestamp: "2026-04-03T00:00:00.000Z",
            action: "apply_import",
            sourceFileName: "PN20_RT.dat",
            sourceFilePath: "/tmp/PN20_RT.dat",
            targetDrawers: ["batches/PN20/sample/measurements/RT"],
            result: "applied",
            metadata: ["copiedTargetCount": "1"]
        )

        logger.logImportEvent(event, libraryRootURL: libraryRoot)

        let appSupportLog = appSupport
            .appendingPathComponent("SpinLab", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("import_audit.log")
        let libraryLog = libraryRoot
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("import_audit.log")

        let appSupportLines = logger.readLines(at: appSupportLog)
        let libraryLines = logger.readLines(at: libraryLog)
        #expect(appSupportLines.count == 1)
        #expect(libraryLines.count == 1)

        let decoder = JSONDecoder()
        let appSupportEvent = try decoder.decode(AuditEvent.self, from: Data(appSupportLines[0].utf8))
        let libraryEvent = try decoder.decode(AuditEvent.self, from: Data(libraryLines[0].utf8))
        #expect(appSupportEvent == event)
        #expect(libraryEvent == event)
    }

    @Test("a full log moves to the next numbered archive and no earlier archive is replaced or deleted")
    func rotationKeepsEveryArchive() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-audit-rotation-\(UUID().uuidString)", isDirectory: true)
        let appSupport = root.appendingPathComponent("app_support", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryLogs = libraryRoot.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryLogs, withIntermediateDirectories: true)
        // An archive left by the earlier one-archive rotation stays the oldest one.
        let legacyArchive = libraryLogs.appendingPathComponent("import_audit.log.1")
        try Data("legacy\n".utf8).write(to: legacyArchive)

        // Every log over 1 byte is full, so each later event starts a new file.
        let logger = AuditLogger(fileManager: .default, appSupportBaseURL: appSupport, maxLogFileBytes: 1)
        let events = (1...4).map { index in
            AuditEvent(
                eventID: "event-\(index)", timestamp: "2026-12-18T00:00:0\(index).000Z", action: "apply_import",
                sourceFileName: "PN120_001_0deg_3w.csv", sourceFilePath: "/tmp/PN120_001_0deg_3w.csv",
                targetDrawers: ["PN120_001"], result: "applied", metadata: [:]
            )
        }
        for event in events {
            logger.logImportEvent(event, libraryRootURL: libraryRoot)
        }

        func eventIDs(in url: URL) throws -> [String] {
            try logger.readLines(at: url).map { try JSONDecoder().decode(AuditEvent.self, from: Data($0.utf8)).eventID }
        }
        #expect(logger.readLines(at: legacyArchive) == ["legacy"])
        #expect(try eventIDs(in: libraryLogs.appendingPathComponent("import_audit.log.2")) == ["event-1"])
        #expect(try eventIDs(in: libraryLogs.appendingPathComponent("import_audit.log.3")) == ["event-2"])
        #expect(try eventIDs(in: libraryLogs.appendingPathComponent("import_audit.log.4")) == ["event-3"])
        #expect(try eventIDs(in: libraryLogs.appendingPathComponent("import_audit.log")) == ["event-4"])

        let appLogs = appSupport.appendingPathComponent("SpinLab/logs", isDirectory: true)
        let appLogNames = try FileManager.default.contentsOfDirectory(atPath: appLogs.path).sorted()
        #expect(appLogNames == ["import_audit.log", "import_audit.log.1", "import_audit.log.2", "import_audit.log.3"])
        var allAppEventIDs: [String] = []
        for name in appLogNames.dropFirst() + ["import_audit.log"] {
            allAppEventIDs += try eventIDs(in: appLogs.appendingPathComponent(name))
        }
        #expect(allAppEventIDs == events.map(\.eventID))
    }

    @Test("without an open Library an event goes to the App Support log only")
    func eventWithoutLibraryGoesToAppSupportOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-audit-nolib-\(UUID().uuidString)", isDirectory: true)
        let appSupport = root.appendingPathComponent("app_support", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let logger = AuditLogger(fileManager: .default, appSupportBaseURL: appSupport)
        let event = AuditEvent(
            eventID: "save-1", timestamp: "2026-12-18T00:00:00.000Z", action: "save_draft",
            sourceFileName: "PN120_001_0deg_3w.csv", sourceFilePath: "/tmp/PN120_001_0deg_3w.csv",
            targetDrawers: [], result: "saved", metadata: [:]
        )

        logger.logImportEvent(event, libraryRootURL: nil)

        let lines = logger.readLines(at: appSupport.appendingPathComponent("SpinLab/logs/import_audit.log"))
        #expect(try lines.map { try JSONDecoder().decode(AuditEvent.self, from: Data($0.utf8)) } == [event])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["app_support"])
    }

    @Test("a Rules Book write event names the rule file it wrote")
    func ruleWriteEventNamesTheFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-audit-rules-\(UUID().uuidString)", isDirectory: true)
        let appSupport = root.appendingPathComponent("app_support", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let logger = AuditLogger(fileManager: .default, appSupportBaseURL: appSupport)

        logger.logRuleWriteEvent(
            action: "save_rules_section", result: "saved", sourceFilePath: "/tmp/book/workflow.json",
            metadata: ["section": "workflow"]
        )

        let lines = logger.readLines(at: appSupport.appendingPathComponent("SpinLab/logs/import_audit.log"))
        let event = try JSONDecoder().decode(AuditEvent.self, from: Data(try #require(lines.first).utf8))
        #expect(lines.count == 1)
        #expect(event.action == "save_rules_section")
        #expect(event.sourceFileName == "workflow.json")
        #expect(event.sourceFilePath == "/tmp/book/workflow.json")
        #expect(event.result == "saved")
        #expect(event.metadata == ["section": "workflow"])
    }
}
