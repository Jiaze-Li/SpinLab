import AnalysisFramework
import CryptoKit
import Foundation
import SpinLabCore

/// What an analysis answered, as SpinLab keeps and cites it.
struct AnalysisToolResult: Codable, Equatable, Sendable {
    /// Made from everything the answer stands on: the table, the analysis and its version, and for values of the Library the Sample(s), method, and parameter.
    var id: String
    var report: AnalysisReport
    /// For values SpinLab took from the Library itself: whose they are and how they were read. nil for a table somebody handed in.
    var sampleUID: String?
    /// All participating Sample UIDs when the result spans multiple Samples (or was run via a multi-sample analysis).
    var sampleUIDs: [String]?
    var method: String?
    /// The controlled parameter name (`--by`) when the analysis compares across a parameter.
    var parameter: String?

    init(_ report: AnalysisReport, sampleUID: String? = nil, sampleUIDs: [String]? = nil, method: String? = nil, parameter: String? = nil) {
        let sortedUIDs = sampleUIDs.map { Array(Set($0)).sorted() }
        let primaryUID = sampleUID ?? sortedUIDs?.first
        let payload: String
        if let sortedUIDs, !sortedUIDs.isEmpty || parameter != nil {
            payload = "\(report.tool) \(report.toolVersion) \(sortedUIDs.joined(separator: ",")) \(method ?? "") \(parameter ?? "")\n\(report.table.csv)"
        } else if let parameter {
            payload = "\(report.tool) \(report.toolVersion) \(primaryUID ?? "") \(method ?? "") \(parameter)\n\(report.table.csv)"
        } else {
            payload = "\(report.tool) \(report.toolVersion) \(primaryUID ?? "") \(method ?? "")\n\(report.table.csv)"
        }
        let digest = SHA256.hash(data: Data(payload.utf8))
        id = "\(report.tool.prefix(3))-" + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        self.report = report
        self.sampleUID = primaryUID
        self.sampleUIDs = sortedUIDs
        self.method = method
        self.parameter = parameter
    }
}

/// The results of the analyses by id, in `tool-results/` of SpinLab's own data folder, never in the Library.
struct AnalysisToolResults {
    var folder: URL = AppInternalPaths.userDataDirectory(
        in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    ).appending(path: "tool-results", directoryHint: .isDirectory)

    private func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    func keep(_ results: [AnalysisToolResult]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for result in results { try ScreeningRun.encode(result).write(to: file(result.id), options: .atomic) }
    }

    /// An id nobody kept is an error, not an empty answer.
    func load(_ id: String) throws -> AnalysisToolResult {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), FileManager.default.fileExists(atPath: file(id).path) else {
            throw AppError.validation("There is no tool result \(id) on this Mac: a result is kept only where it was calculated. Calculate it again with the tool (tool <name> --sample <name>); the same values give the same id in the same version of SpinLab. What has no result id was not calculated by SpinLab")
        }
        let data = try Data(contentsOf: file(id))
        let result: AnalysisToolResult
        do { result = try JSONDecoder().decode(AnalysisToolResult.self, from: data) } catch is DecodingError {
            throw AppError.validation("Tool result \(id) was kept by another version of SpinLab, which wrote other fields. Calculate it again with the tool and use the new id")
        }
        guard result.id == id else { throw AppError.validation("The file of tool result \(id) holds another one, \(result.id)") }
        return result
    }
}
