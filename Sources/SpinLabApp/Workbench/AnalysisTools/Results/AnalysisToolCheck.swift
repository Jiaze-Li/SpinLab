import Foundation

/// The result of an analysis tool as SpinLab keeps it: with its input, so that it can be calculated again, under an id made from both.
protocol AnalysisToolReport: Codable, Equatable {
    var id: String { get }
}

/// What an analysis tool brings with it so that its results can be kept, calculated again and published. `AnalysisToolPublication`
/// does everything that is the same for all tools and knows none of them: a new tool writes this check and adds it to
/// `AnalysisToolPublication.checks`, and nothing else in saving or publishing changes.
protocol AnalysisToolCheck {
    associatedtype Report: AnalysisToolReport
    /// The name of the tool after `tool …`, stored with the result.
    var tool: String { get }
    /// What its ids start with, before the `-`.
    var idPrefix: String { get }

    /// The answer of the tool today for the input the kept report holds.
    func calculatedAgain(_ kept: Report) throws -> Report

    /// The result as a research update stores it, every value compared with the one SpinLab reads today from the Dataset it names.
    /// What cannot be compared, or differs, is refused with the reason (`AnalysisToolRefusal`), never let through with a remark.
    func checked(_ report: Report, in library: AnalysisToolLibrary) throws -> ResearchToolResult
}

/// Why a result may not stand as SpinLab's calculation, in words for the agent that handed it in.
struct AnalysisToolRefusal: LocalizedError, Equatable {
    var errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

/// The Library as a check reads it.
struct AnalysisToolLibrary {
    let rootURL: URL
    let assets: LibraryAssetService

    func entry(_ datasetID: String) throws -> MeasurementCatalogEntry? {
        try assets.listMeasurementCatalog(query: .init(datasetID: datasetID), includeSourceOnly: false, rootURL: rootURL).datasets.first
    }

    /// The one Sample all these Datasets belong to.
    func sample(of datasetIDs: [String]) throws -> String {
        let uids = Set(try Set(datasetIDs).map { try entry($0)?.sampleUID })
        guard uids.count == 1, let first = uids.first, let uid = first else { throw AnalysisToolRefusal("its Datasets are not all in this Library under one Sample") }
        return uid
    }
}
