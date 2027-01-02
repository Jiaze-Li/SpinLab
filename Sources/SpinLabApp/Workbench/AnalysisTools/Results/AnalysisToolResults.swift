import Foundation
import SpinLabCore

/// The results of the analysis tools by id, in `tool-results/` of SpinLab's own data folder, never in the Library. A result
/// holds its input, so it can be calculated again at any time.
struct AnalysisToolResults {
    var folder: URL = AppInternalPaths.userDataDirectory(
        in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    ).appending(path: "tool-results", directoryHint: .isDirectory)

    static func encode(_ report: SymmetryReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report)
    }

    private func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    func keep(_ report: SymmetryReport) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encode(report).write(to: file(report.id), options: .atomic)
    }

    /// An id nobody kept is an error, not an empty answer.
    func load(_ id: String) throws -> SymmetryReport {
        guard id.hasPrefix("sym-"), id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), FileManager.default.fileExists(atPath: file(id).path) else {
            throw AppError.validation("There is no tool result \(id) on this Mac: a result is kept only where it was calculated. Calculate it again, the same values give the same id in the same version of SpinLab: tool symmetry --sample <name> for a Sample of the Library, or --points for other values. A symmetry without a result id was not calculated by SpinLab")
        }
        let data = try Data(contentsOf: file(id))
        let report: SymmetryReport
        do { report = try JSONDecoder().decode(SymmetryReport.self, from: data) } catch is DecodingError {
            throw AppError.validation("Tool result \(id) was kept by another version of SpinLab, which wrote other fields. Calculate it again with the tool and use the new id")
        }
        guard report.id == id else { throw AppError.validation("The file of tool result \(id) holds another one, \(report.id)") }
        return report
    }
}
