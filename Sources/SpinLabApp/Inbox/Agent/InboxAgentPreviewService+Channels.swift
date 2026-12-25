import SpinLabDomain

extension InboxAgentPreviewService {
    /// True when the file's channels belong to different samples, so the channel question decides instead of the sample one.
    func askedAboutChannels(
        _ book: inout QuestionBook, about measurement: inout InboxAgentPreview.Measurement, pending: SpinLabDomain.PendingImport,
        snapshot: SpinLabDomain.PendingRoutingSnapshot, library: LoadedLibrary, answers: InboxAgentAnswers?
    ) -> Bool {
        guard let channels = InboxAgentChannelSamples.named(in: measurement, pending: pending, snapshot: snapshot) else { return false }
        InboxAgentChannelSamples.ask(&book, about: &measurement, channels: channels, library: library, answers: answers) { candidates(near: $0, batch: $1, library: library) }
        return true
    }
}
