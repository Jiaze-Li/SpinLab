import AnalysisFramework
import CryptoKit
import Foundation
import SpinLabCore

/// What is kept under an id.
protocol KeptToolResult: Codable {
    var id: String { get }
}

/// What an analysis answered, as SpinLab keeps and cites it.
struct AnalysisToolResult: KeptToolResult, Equatable, Sendable {
    /// Made from everything the answer stands on: the table, the analysis and its version, and for values of the Library the Sample and method.
    var id: String
    var report: AnalysisReport
    /// For values SpinLab took from the Library itself: whose they are and how they were read. nil for a table somebody handed in.
    var sampleUID: String?
    var method: String?

    init(_ report: AnalysisReport, sampleUID: String? = nil, method: String? = nil) {
        let digest = SHA256.hash(data: Data("\(report.tool) \(report.toolVersion) \(sampleUID ?? "") \(method ?? "")\n\(report.table.csv)".utf8))
        id = "\(report.tool.prefix(3))-" + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        (self.report, self.sampleUID, self.method) = (report, sampleUID, method)
    }
}

/// The results of the analyses by id, in `tool-results/` of SpinLab's own data folder, never in the Library.
struct AnalysisToolResults {
    var folder: URL = AppInternalPaths.userDataDirectory(
        in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    ).appending(path: "tool-results", directoryHint: .isDirectory)

    private func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    func keep(_ results: [some KeptToolResult]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for result in results { try ScreeningRun.encode(result).write(to: file(result.id), options: .atomic) }
    }

    func load(_ id: String) throws -> AnalysisToolResult { try kept(id) }

    /// An id nobody kept is an error, not an empty answer.
    func kept<Kept: KeptToolResult>(_ id: String) throws -> Kept {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), FileManager.default.fileExists(atPath: file(id).path) else {
            throw AppError.validation("There is no tool result \(id) on this Mac: a result is kept only where it was calculated. Calculate it again with the tool (tool <name> --sample <name>); the same values give the same id in the same version of SpinLab. What has no result id was not calculated by SpinLab")
        }
        let data = try Data(contentsOf: file(id))
        let result: Kept
        do { result = try JSONDecoder().decode(Kept.self, from: data) } catch is DecodingError {
            throw AppError.validation("Tool result \(id) was kept by another version of SpinLab, which wrote other fields. Calculate it again with the tool and use the new id")
        }
        guard result.id == id else { throw AppError.validation("The file of tool result \(id) holds another one, \(result.id)") }
        return result
    }
}
