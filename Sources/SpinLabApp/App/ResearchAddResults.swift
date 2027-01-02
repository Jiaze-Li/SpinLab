import Foundation

/// `topics submit --tool-result <id,…> --topic <id>`: adds results of analysis tools to a topic as an update of their own, without a
/// judgement. SpinLab writes every word of it and the topic's conclusions and open experiments stay as they are, so nobody restates
/// them to show one result. What the results mean is for a draft.
enum ResearchAddResults {
    static func save(
        _ ids: [String], to topicID: String, service: ResearchTopicService, environment: InboxAgentCommandLine.Environment
    ) throws -> ResearchSaveResult {
        func refused(_ problems: [String]) -> ResearchSaveResult { .init(state: "refused", topicID: topicID, problems: problems) }
        guard !ids.isEmpty else { return refused(["--tool-result names no result."]) }
        guard let topic = try service.show(topicID: topicID) else { return refused(["Topic \(topicID) does not exist."]) }
        // A result the topic shows already is not added twice; when all are there, only the sending is finished.
        func holds(_ id: String) -> ResearchUpdate? { topic.updates.last { $0.toolResults?.contains { $0.id == id } == true } }
        let new = ids.filter { holds($0) == nil }
        guard !new.isEmpty else {
            return .init(state: "alreadyStored", topicID: topicID, updateID: ids.compactMap(holds).last?.id, writer: "command")
        }
        // Checked here first, because the title names what was checked; the save checks everything again.
        let found = try ThreeOmegaResearchEvidence.Filling(toolResultsFolder: environment.toolResultsFolder).toolResults(new, rootURL: service.rootURL, assets: service.assets)
        guard found.problems.isEmpty else { return refused(found.problems) }
        return try InboxAgentCommandLine.saveResearch(
            draft: draft(found.results, topic: topic), figures: nil, libraryRoot: service.rootURL, service: service, environment: environment
        )
    }

    private static func draft(_ results: [ResearchToolResult], topic: ResearchTopicShow) -> ResearchDraft {
        func names(_ of: (ResearchToolResult) -> String) -> String {
            var seen = Set<String>()
            return results.map(of).filter { seen.insert($0).inserted }.joined(separator: ", ")
        }
        let sampleNames: String = {
            var seen = Set<String>()
            let all = results.flatMap { result -> [String] in
                let pointNames = result.points.compactMap(\.sample)
                if !pointNames.isEmpty { return pointNames }
                return [result.sample ?? result.sampleUID]
            }
            return all.filter { seen.insert($0).inserted }.joined(separator: ", ")
        }()
        let what = "\(names { $0.tool.capitalized }): \(sampleNames), \(names { "\($0.quantity)(\($0.harmonic)ω)" }), \(names { String(format: "%g K", ($0.temperatureK * 10).rounded() / 10) })"
        return ResearchDraft(
            topic: .init(id: topic.topic.id, title: nil, question: nil), kind: .recomputation, title: what,
            summary: "\(results.count) result\(results.count == 1 ? "" : "s") calculated by SpinLab and added as \(results.count == 1 ? "it is" : "they are"). No judgement was written and none was changed.",
            author: .init(kind: "spinlab", name: "SpinLab, added by an AI"), claims: [], synthesis: topic.updates.last?.synthesis ?? .init(), evidence: [],
            toolResults: results.map(\.id)
        )
    }
}
