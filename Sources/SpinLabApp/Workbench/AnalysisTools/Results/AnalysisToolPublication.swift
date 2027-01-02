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
            let kept: AnalysisToolResult
            do { kept = try store.load(id) } catch {
                refuse(error.localizedDescription)
                continue
            }
            guard let analysis = analyses.first(where: { $0.name == kept.report.tool }) else { refuse("SpinLab has no analysis called \(kept.report.tool)"); continue }
            let uids = Array(Set(kept.sampleUIDs ?? kept.sampleUID.map { [$0] } ?? [])).sorted()
            guard !uids.isEmpty, let method = kept.method else {
                refuse("its values do not come from a Sample of this Library, so SpinLab cannot stand for them. Run tool \(analysis.name) --sample <name>, or describe the result in the text")
                continue
            }
            var sampleList: [AnalysisOfSamples.Sample] = []
            for uid in uids {
                guard let sample = assets.activeSample(uid, rootURL: rootURL) else {
                    sampleList = []
                    break
                }
                sampleList.append(.init(uid: uid, name: sample.displayName))
            }
            guard !sampleList.isEmpty else {
                refuse("its values do not come from an active Sample of this Library, so SpinLab cannot stand for them. Run tool \(analysis.name) --sample <name>, or describe the result in the text")
                continue
            }
            let key = [analysis.name, uids.joined(separator: ","), method, kept.parameter ?? ""]
            if today[key] == nil {
                today[key] = try AnalysisOfSamples(analysis: analysis, rootURL: rootURL, assets: assets, method: method, parameter: kept.parameter).run(sampleList).kept
            }
            guard let found = today[key]?.first(where: { $0.id == id }) else {
                let names = sampleList.map(\.name).joined(separator: ",")
                let byHint = kept.parameter.map { " --by \($0)" } ?? ""
                refuse("SpinLab does not get this result from the Library today: a Dataset of the Sample was added or corrected, or the analysis has a new version. Run tool \(analysis.name) --sample \(names)\(byHint) and use the new id")
                continue
            }
            results.append(try published(found, of: analysis, samples: sampleList, method: method))
        }
        return (results, problems)
    }

    private func published(_ result: AnalysisToolResult, of analysis: Analysis, samples: [AnalysisOfSamples.Sample], method: String) throws -> ResearchToolResult {
        let report = result.report
        let datasets = try Set(report.table.rows(of: AnalysisTable.source)).sorted().compactMap { id in
            try assets.listMeasurementCatalog(query: .init(datasetID: id), includeSourceOnly: false, rootURL: rootURL).datasets.first.map { ResearchDatasetRef(id: id, revision: $0.revision) }
        }
        let uids = samples.map(\.uid).sorted()
        let sampleNames = samples.map(\.name).joined(separator: ", ")
        return ResearchToolResult(
            id: result.id, tool: analysis.name, title: analysis.title, toolVersion: report.toolVersion,
            sampleUID: uids[0], sampleUIDs: uids.count > 1 ? uids : nil, sample: sampleNames,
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
