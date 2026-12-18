import Foundation
@testable import SpinLabCore
@testable import SpinLabDomain

/// Keeps every audit call in memory, in order, so a test can check what would be logged without writing a log.
final class RecordingAuditLogger: @unchecked Sendable, AuditLogging {
    struct RuleWrite: Equatable {
        let action: String
        let result: String
        let sourceFilePath: String
        let metadata: [String: String]
    }

    struct ImportEvent {
        let event: AuditEvent
        let libraryRootURL: URL?
    }

    private(set) var importEvents: [ImportEvent] = []
    private(set) var ruleWrites: [RuleWrite] = []

    func logImportEvent(_ event: AuditEvent, libraryRootURL: URL?) {
        importEvents.append(ImportEvent(event: event, libraryRootURL: libraryRootURL))
    }

    func logRuleWriteEvent(action: String, result: String, sourceFilePath: String, metadata: [String: String]) {
        ruleWrites.append(RuleWrite(action: action, result: result, sourceFilePath: sourceFilePath, metadata: metadata))
    }
}
