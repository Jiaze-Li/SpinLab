import Foundation

/// One titled group of lines in the release confirmation sheet.
struct PublishHeldPreviewSection: Equatable, Identifiable, Sendable {
    let title: String
    let lines: [String]
    var id: String { title }
}

/// One figure that goes online with an update: its picture, its data file and everything said about it.
struct PublishHeldFigureItem: Equatable, Identifiable, Sendable {
    let id: String
    let lines: [String]
    let imageURL: URL?
    let dataURL: URL?
    /// Width divided by height of the picture, when recorded.
    let aspectRatio: Double?
}

/// Everything of a held update that becomes public when it is released (#742). The web copy is the whole `update.json` with
/// its figures, so every field appears here except format names, digests and picture sizes, which say nothing to a reader;
/// a test walks a whole update to prove it.
enum PublishHeldUpdatePreview {
    static func sections(of update: ResearchUpdate) -> [PublishHeldPreviewSection] {
        [
            .init(title: "Record", lines: record(update)),
            .init(title: "Claims in full", lines: update.claims.flatMap(claim)),
            .init(title: "Overall judgement", lines: synthesis(update.synthesis)),
            .init(title: "Evidence", lines: update.evidence.map(evidence)),
            .init(title: "Samples", lines: update.samples.map(sample)),
            .init(title: "Measurements used", lines: inputs(update.inputs)),
            .init(title: "Coverage", lines: update.coverage.map(coverage)),
        ].filter { !$0.lines.isEmpty }
    }

    static func figures(of update: ResearchUpdate, folder: URL?) -> [PublishHeldFigureItem] {
        update.figures.map { figure in
            var ratio: Double?
            if let width = figure.width, let height = figure.height, width > 0, height > 0 { ratio = Double(width) / Double(height) }
            return PublishHeldFigureItem(
                id: figure.id, lines: lines(of: figure),
                imageURL: folder?.appending(path: figure.image), dataURL: folder?.appending(path: figure.data), aspectRatio: ratio
            )
        }
    }

    private static func join(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func labelled(_ label: String, _ values: [String]) -> String? {
        values.isEmpty ? nil : "\(label): \(values.joined(separator: "; "))"
    }

    private static func ref(_ ref: ResearchClaimRef) -> String {
        (ref.updateID.map { "\(ref.claimID) of \($0)" } ?? ref.claimID) + (ref.note.map { " (\($0))" } ?? "")
    }

    private static func datasets(_ refs: [ResearchDatasetRef]) -> String? {
        labelled("Datasets", refs.map { "\($0.id) revision \($0.revision.map(String.init) ?? "not recorded")" })
    }

    private static func parameters(_ values: [String: String]) -> String? {
        labelled("Parameters", values.keys.sorted().map { "\($0) = \(values[$0] ?? "")" })
    }

    private static func record(_ update: ResearchUpdate) -> [String] {
        [
            join(["Update \(update.id)", "Topic \(update.topicID)", update.previousUpdateID.map { "Follows \($0)" }]),
            join(["Author: \(update.author.name) (\(update.author.kind))", "Saved \(update.createdAt)", "SpinLab \(update.appVersion)", "Kind: \(update.kind.rawValue)"]),
            join([update.localOnly.map { "Marked local only: \($0)" }]),
        ].filter { !$0.isEmpty }
    }

    private static func claim(_ claim: ResearchClaim) -> [String] {
        ["\(claim.id): \(claim.text)"] + [
            join(["State: \(claim.state.rawValue)", "Change: \(claim.change.rawValue)", labelled("Against", claim.against.map(ref))]),
            claim.scope.map { "Scope: \($0)" },
            labelled("Limits", claim.limits),
            labelled("Counter-evidence", claim.counterEvidence),
            labelled("Evidence", claim.evidence),
        ].compactMap { $0 }
    }

    private static func synthesis(_ synthesis: ResearchSynthesis) -> [String] {
        [
            labelled("Known", synthesis.known.map(ref)),
            labelled("Uncertain", synthesis.uncertain.map(ref)),
        ].compactMap { $0 }
            + synthesis.conflicts.map { join(["Conflict: \($0.text)", labelled("Claims", $0.claims.map(ref))]) }
            + synthesis.next.map { "Next: \($0)" }
    }

    private static func evidence(_ evidence: ResearchEvidence) -> String {
        join([
            "\(evidence.id): \([evidence.sample, "(\(evidence.sampleUID))"].compactMap { $0 }.joined(separator: " "))",
            evidence.device.map { "Device \($0)" },
            evidence.harmonic.map { "\($0)ω" },
            evidence.temperatureK.map { "\($0) K" },
            evidence.currentRmsA.map { "\($0) A RMS" },
            evidence.frequencyHz.map { "\($0) Hz" },
            "\(evidence.quantity ?? "Value"): \(evidence.value.map { "\($0)" } ?? "none") \(evidence.unit ?? "")".trimmingCharacters(in: .whitespaces),
            evidence.numberSource,
            evidence.method.map { "Method: \($0)" },
            parameters(evidence.parameters),
            datasets(evidence.datasets),
            labelled("Figures", evidence.figures),
        ])
    }

    private static func sample(_ sample: ResearchSample) -> String {
        join([
            [sample.name, "(\(sample.uid))"].compactMap { $0 }.joined(separator: " "),
            sample.batch.map { "Batch \($0)" }, sample.substrate.map { "Substrate \($0)" }, sample.webSampleID.map { "Web page \($0)" },
        ])
    }

    private static func inputs(_ inputs: ResearchInputs) -> [String] {
        ["\(inputs.selected) selected · \(inputs.analyzed) analyzed · \(inputs.excluded) excluded · \(inputs.failed) failed"]
            + inputs.items.map { item in
                join([
                    item.datasetID, item.sourceID.map { "Source \($0)" }, item.sampleUID.map { "Sample \($0)" },
                    item.status.rawValue, labelled("Reasons", item.reasons),
                ])
            }
    }

    private static func coverage(_ row: ResearchCoverage) -> String {
        join([
            row.sampleUID, row.temperatureK.map { "\($0) K" }, row.harmonic.map { "\($0)ω" }, row.device.map { "Device \($0)" },
            row.referenceDevice.map { "Reference \($0)" }, labelled("Devices", row.devices ?? []), row.state.rawValue, row.reason,
            labelled("Figures", row.figures),
        ])
    }

    private static func lines(of figure: ResearchFigure) -> [String] {
        [
            join([
                figure.id, figure.kind.rawValue, figure.view.rawValue, figure.sampleUID.map { "Sample \($0)" },
                figure.harmonic.map { "\($0)ω" }, figure.temperatureK.map { "\($0) K" }, figure.device.map { "Device \($0)" },
                figure.referenceDevice.map { "Reference \($0)" }, labelled("Devices", figure.devices ?? []),
                figure.repeats.map { "\($0) repeats" }, figure.unit.map { "Unit \($0)" }, "Featured: \(figure.featured)",
            ]),
            figure.caption ?? "",
            join([
                figure.conditions?.currentRmsA.map { "\($0) A RMS" }, figure.conditions?.frequencyHz.map { "\($0) Hz" },
                figure.conditions?.method.map { "Method: \($0)" },
            ]),
            join([
                figure.origin.map { "Drawn by \($0.source) (\($0.tool))" }, figure.origin?.method.map { "Method: \($0)" },
                parameters(figure.origin?.parameters ?? [:]),
            ]),
            join([datasets(figure.datasets), "Files: \(figure.image); \(figure.data)"]),
        ].filter { !$0.isEmpty }
    }
}
