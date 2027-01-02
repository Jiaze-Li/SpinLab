import Foundation

/// Makes the results of analysis tools part of a research update. The agent gives only the ids. SpinLab calculates each result again
/// from the kept input and has the check of its tool (`AnalysisToolCheck`) hold every value against its Dataset. What is the same for
/// every tool is checked here, whatever the tool's own check does.
struct AnalysisToolPublication {
    /// Every tool whose results can be published. The one place a new tool is added to.
    static let checks: [any AnalysisToolCheck] = [SymmetryCheck()]

    var store = AnalysisToolResults()
    let library: AnalysisToolLibrary
    var checks = Self.checks

    func results(_ ids: [String]) throws -> (results: [ResearchToolResult], problems: [String]) {
        var results: [ResearchToolResult] = [], problems: [String] = []
        if Set(ids).count < ids.count { problems.append("toolResults names an id twice.") }
        for id in ids {
            do { results.append(try result(id)) } catch let refusal as AnalysisToolRefusal {
                problems.append("Tool result \(id): \(refusal.localizedDescription)")
            }
        }
        return (results, problems)
    }

    private func result(_ id: String) throws -> ResearchToolResult {
        guard let check = checks.first(where: { id.hasPrefix("\($0.idPrefix)-") }) else {
            throw AnalysisToolRefusal("no analysis tool gives an id like this; ids start with \(checks.map { "\($0.idPrefix)-" }.joined(separator: ", "))")
        }
        return try result(id, by: check)
    }

    private func result<Check: AnalysisToolCheck>(_ id: String, by check: Check) throws -> ResearchToolResult {
        let kept: Check.Report
        do { kept = try store.load(id) } catch { throw AnalysisToolRefusal(error.localizedDescription) }
        let report: Check.Report
        do { report = try check.calculatedAgain(kept) } catch { throw AnalysisToolRefusal("the tool does not take its kept input any more: \(error.localizedDescription). Run the tool again and use the new id") }
        guard report == kept else {
            throw AnalysisToolRefusal("the tool gives another answer for the same points today: its version changed, or the kept file was edited. Run the tool again and use the new id")
        }
        let result = try check.checked(report, in: library)
        // A mistake in the check of a tool may not publish a value without its Dataset, or under another tool's name.
        guard result.id == id, result.tool == check.tool, !result.points.isEmpty else { throw AnalysisToolRefusal("the check of \(check.tool) gave the result of something else") }
        for dataset in Set(result.points.map(\.dataset)).sorted(by: { $0.id < $1.id }) {
            guard let entry = try library.entry(dataset.id), entry.sampleUID == result.sampleUID, entry.revision == dataset.revision else {
                throw AnalysisToolRefusal("Dataset \(dataset.id) is not in this Library under Sample \(result.sampleUID) at the revision it was read from")
            }
        }
        return result
    }
}

extension ThreeOmegaResearchEvidence.Filling {
    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String]) {
        try AnalysisToolPublication(store: toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults(), library: .init(rootURL: rootURL, assets: assets)).results(ids)
    }
}
