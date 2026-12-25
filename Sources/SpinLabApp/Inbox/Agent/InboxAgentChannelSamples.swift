import Foundation
import SpinLabDomain

/// Files that hold several samples, one per channel (`ch1_PN32_ch2_PN27_…`): the preview never picks one sample for the
/// whole file. It asks which Library sample each channel belongs to, and the file is stored once for each sample with
/// only its channels.
enum InboxAgentChannelSamples {
    /// The channels the file name lists, each with the sample its part of the name states, when they do not all belong to
    /// one sample the rules can read; nil for every other file.
    static func named(
        in measurement: InboxAgentPreview.Measurement, pending: SpinLabDomain.PendingImport, snapshot: SpinLabDomain.PendingRoutingSnapshot
    ) -> [(channel: String, sample: String?)]? {
        let channels = pending.parsedHints.channelHints.map(\.channel)
        guard Set(channels).count > 1 else { return nil }
        let named = snapshot.scopes.filter { channels.contains($0.scope) }
        guard Set(named.compactMap(\.sampleId)).count > 1 || measurement.sample.match == "unknown" else { return nil }
        return channels.map { channel in (channel, named.first { $0.scope == channel }?.sampleId) }
    }

    static func ask(
        _ book: inout InboxAgentPreviewService.QuestionBook, about measurement: inout InboxAgentPreview.Measurement,
        channels: [(channel: String, sample: String?)], library: InboxAgentPreviewService.LoadedLibrary, answers: InboxAgentAnswers?,
        candidates near: (_ name: String, _ batch: String?) -> [InboxAgentPreview.Candidate]
    ) {
        var candidates: [InboxAgentPreview.Candidate] = []
        for name in channels.compactMap(\.sample) {
            let batch = name.split(separator: " ").first.map(String.init)
            for candidate in near(name, batch) where !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }
        let question = InboxAgentPreview.Question(
            id: "channel-samples:\(measurement.analysisInput)", kind: "channelSamples", subject: measurement.analysisInput,
            why: "The channels of this file belong to different samples: "
                + channels.map { "\($0.channel) \($0.sample ?? "(no sample read)")" }.joined(separator: ", ")
                + ". Name the Library sample of every channel.",
            measurementIDs: [], accepts: ["channelSamples", "sampleUID", "skip"], candidates: candidates
        )
        let answer = book.ask(question, for: &measurement, answers: answers) { answer in
            guard let map = answer.channelSamples else { return answer.sampleUID.flatMap { library.sample(uid: $0) } != nil }
            let samples = map.values.filter { !$0.isEmpty }
            return Set(map.keys) == Set(channels.map(\.channel)) && !samples.isEmpty && samples.allSatisfy { library.sample(uid: $0) != nil }
        }
        if answer?.skip == true {
            measurement.status = "skipped"
            return
        }
        // Without an answer no single sample may be stored for the whole file, whatever the name alone suggested.
        (measurement.sample.match, measurement.sample.sampleUID, measurement.sample.libraryDisplayName) = ("ambiguous", nil, nil)
        guard let answer else { return }
        var targets: [InboxAgentPreview.SampleTarget.ChannelTarget] = []
        for (channel, _) in channels {
            guard let uid = answer.channelSamples?[channel], let sample = library.sample(uid: uid) else { continue }
            if let index = targets.firstIndex(where: { $0.sampleUID == uid }) {
                targets[index].channels.append(channel)
            } else {
                targets.append(.init(sampleUID: uid, libraryDisplayName: sample.displayName, channels: [channel], library: .init(plan: "notChecked", detail: nil)))
            }
        }
        let first = targets.first?.sampleUID ?? answer.sampleUID
        measurement.sample.match = "answered"
        measurement.sample.source = "answer"
        measurement.sample.rule = nil
        measurement.sample.sampleUID = first
        measurement.sample.libraryDisplayName = first.flatMap { library.sample(uid: $0)?.displayName }
        measurement.sample.channelTargets = targets.isEmpty ? nil : targets
    }

    /// Each sample of the file has its own Library plan; the measurement is stored already only when all of them are.
    static func plan(_ measurement: inout InboxAgentPreview.Measurement, with libraryPlan: (InboxAgentPreview.Measurement) -> InboxAgentPreview.LibraryPlan) {
        guard var targets = measurement.sample.channelTargets else { return }
        for index in targets.indices {
            var one = measurement
            one.sample.sampleUID = targets[index].sampleUID
            targets[index].library = libraryPlan(one)
        }
        measurement.sample.channelTargets = targets
        let plans = targets.map(\.library)
        measurement.library = plans.first { !["newSource", "reuseExistingSource"].contains($0.plan) } ?? plans.first { $0.plan == "newSource" } ?? plans[0]
        measurement.library.sourceIDs = plans.compactMap(\.sourceIDs).isEmpty ? nil : plans.flatMap { $0.sourceIDs ?? [] }
    }
}
