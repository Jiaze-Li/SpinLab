import AnalysisFramework
import AnalysisList
import Foundation

/// Makes the results of analyses part of a research update, in the same way for every analysis. The agent gives only the ids. SpinLab runs
/// the analysis on the Library once more and takes what comes out today: a result that does not come out again, or whose values somebody
/// typed, is refused.
struct AnalysisToolPublication {
    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService

    func results(_ ids: [String]) throws -> (results: [ResearchToolResult], problems: [String]) {
        var results: [ResearchToolResult] = [], problems: [String] = []
        var today: [[String]: [AnalysisToolResult]] = [:]
        if Set(ids).count < ids.count { problems.append("toolResults names an id twice.") }
        for id in ids {
            func refuse(_ why: String) { problems.append("Tool result \(id): \(why)") }
            // The one calculation that is not in the package yet (#1175).
            if id.hasPrefix("cmp-") {
                do { results.append(try CompareCheck(rootURL: rootURL, assets: assets).result(store.kept(id))) } catch { refuse(error.localizedDescription) }
                continue
            }
            let kept: AnalysisToolResult
            do { kept = try store.load(id) } catch {
                refuse(error.localizedDescription)
                continue
            }
            guard let analysis = analyses.first(where: { $0.name == kept.report.tool }) else { refuse("SpinLab has no analysis called \(kept.report.tool)"); continue }
            guard let uid = kept.sampleUID, let method = kept.method, let sample = assets.activeSample(uid, rootURL: rootURL) else {
                refuse("its values do not come from a Sample of this Library, so SpinLab cannot stand for them. Run tool \(analysis.name) --sample <name>, or describe the result in the text")
                continue
            }
            let key = [analysis.name, uid, method]
            if today[key] == nil { today[key] = try AnalysisOfSamples(analysis: analysis, rootURL: rootURL, assets: assets, method: method).run([.init(uid: uid, name: sample.displayName)]).kept }
            guard let found = today[key]?.first(where: { $0.id == id }) else {
                refuse("SpinLab does not get this result from the Library today: a Dataset of the Sample was added or corrected, or the analysis has a new version. Run tool \(analysis.name) --sample \(sample.displayName) and use the new id")
                continue
            }
            results.append(try published(found, of: analysis, sampleUID: uid, sample: sample.displayName, method: method))
        }
        return (results, problems)
    }

    private func published(_ result: AnalysisToolResult, of analysis: Analysis, sampleUID: String, sample: String, method: String) throws -> ResearchToolResult {
        let report = result.report
        let datasets = try Set(report.table.rows(of: AnalysisTable.source)).sorted().compactMap { id in
            try assets.listMeasurementCatalog(query: .init(datasetID: id), includeSourceOnly: false, rootURL: rootURL).datasets.first.map { ResearchDatasetRef(id: id, revision: $0.revision) }
        }
        return ResearchToolResult(
            id: result.id, tool: analysis.name, title: analysis.title, toolVersion: report.toolVersion, sampleUID: sampleUID, sample: sample,
            quantity: AnalysisLibraryTable.quantity(for: analysis), method: method, conditions: report.conditions, state: report.state, summary: report.summary,
            sources: report.methods.map { "\($0.formula)（\($0.paper)，doi:\($0.doi)）" }, table: report.table.csv, datasets: datasets
        )
    }
}

extension ThreeOmegaResearchEvidence.Filling {
    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String]) {
        try AnalysisToolPublication(store: toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults(), rootURL: rootURL, assets: assets).results(ids)
    }
}
