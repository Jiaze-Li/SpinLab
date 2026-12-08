import Foundation

package struct AuditEvent: Codable, Equatable {
    package var eventID: String
    package var timestamp: String
    package var action: String
    package var sourceFileName: String
    package var sourceFilePath: String
    package var targetDrawers: [String]
    package var result: String
    package var metadata: [String: String]

    package init(
        eventID: String,
        timestamp: String,
        action: String,
        sourceFileName: String,
        sourceFilePath: String,
        targetDrawers: [String],
        result: String,
        metadata: [String: String]
    ) {
        self.eventID = eventID
        self.timestamp = timestamp
        self.action = action
        self.sourceFileName = sourceFileName
        self.sourceFilePath = sourceFilePath
        self.targetDrawers = targetDrawers
        self.result = result
        self.metadata = metadata
    }
}
