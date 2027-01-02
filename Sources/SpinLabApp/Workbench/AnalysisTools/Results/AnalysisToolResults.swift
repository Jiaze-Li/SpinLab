import AnalysisCommon
import CryptoKit
import Foundation
import SpinLabCore

/// What an analysis answered, as SpinLab keeps and cites it.
struct AnalysisToolResult: Codable, Equatable, Sendable {
    /// Made from everything the answer depends on: the values with their conditions, the options and the version of the tool.
    var id: String
    var report: AnalysisReport

    init(_ report: AnalysisReport) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let input = Data("\(report.tool) \(report.toolVersion) ".utf8) + (try encoder.encode(report.input))
        id = "\(report.tool.prefix(3))-" + SHA256.hash(data: input).prefix(4).map { String(format: "%02x", $0) }.joined()
        self.report = report
    }
}

/// The results of the analysis tools by id, in `tool-results/` of SpinLab's own data folder, never in the Library. A result
/// holds its input, so it can be calculated again at any time.
struct AnalysisToolResults {
    var folder: URL = AppInternalPaths.userDataDirectory(
        in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    ).appending(path: "tool-results", directoryHint: .isDirectory)

    private func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    @discardableResult
    func keep(_ report: AnalysisReport) throws -> AnalysisToolResult {
        let result = try AnalysisToolResult(report)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ScreeningRun.encode(result).write(to: file(result.id), options: .atomic)
        return result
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
