import SwiftUI

/// Confirmation sheet for a waiting research publish authorization request.
/// Shows site, repository, branch, audience, and topics in plain words before a person confirms.
struct ConfirmScopeRequestSheet: View {
    let request: ResearchPublishScopeRequest
    let openLibraryID: String?
    let topicRows: [PublishResearchTopicRow]
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var libraryMismatchMessage: String? {
        guard let openLibraryID, !openLibraryID.isEmpty else {
            return "No Library is currently open. Open the target Library before confirming this request."
        }
        guard openLibraryID == request.libraryID else {
            return "This request is for a different Library than the one currently open. Nothing can be confirmed here."
        }
        return nil
    }

    var body: some View {
        AdaptiveSheet(minWidth: 480) {
            Text("Confirm Research Publish Authorization")
                .font(AppFontScale.sectionHeader)
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                Text("Review where AI research drafts will be sent. Nothing is authorized until you confirm below.")
                    .font(.callout)

                if let mismatch = libraryMismatchMessage {
                    Text(mismatch)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("Publish.RequestLibraryMismatch")
                }

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: AppSpacing.md, verticalSpacing: AppSpacing.sm) {
                    sheetRow(label: "Site", value: request.site)
                    sheetRow(label: "Repository", value: request.remote)
                    sheetRow(label: "Branch", value: request.branch)
                    sheetRow(label: "Audience", value: request.audience)
                    sheetRow(
                        label: "Topics",
                        value: PublishResearchPresentation.topicsDescription(
                            allTopics: request.allTopics,
                            topicIDs: request.topicIDs,
                            rows: topicRows
                        )
                    )
                    if let requestedAt = PublishResearchPresentation.displayTimestamp(request.requestedAt) {
                        sheetRow(label: "Requested", value: requestedAt)
                    }
                }

                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("What confirming allows:")
                        .font(.callout.weight(.semibold))
                    Text("• AI drafts inside this scope will go online automatically after saving, without asking each time.")
                        .font(.callout)
                    Text("• The web pages needed to show them are updated on that site as well.")
                        .font(.callout)
                    Text("• Publishing writes no Note or Sample Result and adopts nothing.")
                        .font(.callout)
                    Text("• The whole-Library auto-publish switch never authorizes AI drafts.")
                        .font(.callout)
                }
            }
        } actions: {
            HStack(spacing: AppSpacing.sm) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .font(.callout)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("Publish.CancelRequestSheetButton")
                Button("Confirm authorization", action: onConfirm)
                    .font(.callout)
                    .buttonStyle(.borderedProminent)
                    .disabled(libraryMismatchMessage != nil)
                    .accessibilityIdentifier("Publish.ConfirmRequestButton")
            }
        }
    }

    private func sheetRow(label: String, value: String) -> some View {
        GridRow {
            Text(label)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Confirmation sheet for releasing held-back, local-only, or unrecorded updates for one topic.
struct ReleaseHeldUpdatesSheet: View {
    let topic: PublishResearchTopicRow
    let scope: ResearchPublishScope?
    let onCancel: () -> Void
    let onRelease: () -> Void

    var body: some View {
        AdaptiveSheet(minWidth: 480) {
            Text("Release Held-Back Updates")
                .font(AppFontScale.sectionHeader)
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                Text("Review everything that would go online for \"\(topic.displayTitle)\". After release, the topic syncs under the current authorization.")
                    .font(.callout)

                if let question = topic.question, !question.isEmpty {
                    Text("Question: \(question)")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let scope, scope.isConfirmedByPerson {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: AppSpacing.md, verticalSpacing: AppSpacing.xs) {
                        GridRow {
                            Text("Site")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(scope.site)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("Audience")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(scope.audience)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }
                } else {
                    Text("No confirmed authorization is active right now. Confirm an authorization first before releasing.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                if let readError = topic.readError {
                    Text(readError)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LazyVStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Updates to release:")
                        .font(.callout.weight(.semibold))
                    ForEach(topic.heldUpdates) { item in
                        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                            Text(item.title)
                                .font(.callout.weight(.semibold))
                            Text(item.summary)
                                .font(.callout)
                            Text("Judgement: \(item.judgement)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            ForEach(item.claims) { claim in
                                Text("• [\(claim.stateLabel)] \(claim.text)")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("Figures: \(item.figureCount)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text(item.reason)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(item.sections) { section in
                            HeldUpdateSectionView(section: section)
                        }
                        ForEach(item.figures) { figure in
                            HeldUpdateFigureView(figure: figure)
                        }
                    }
                }

                Text("Publishing writes no Note or Sample Result and adopts nothing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } actions: {
            HStack(spacing: AppSpacing.sm) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .font(.callout)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("Publish.CancelReleaseSheetButton")
                Button("Release and sync", action: onRelease)
                    .font(.callout)
                    .buttonStyle(.borderedProminent)
                    .disabled(scope?.isConfirmedByPerson != true || !topic.canRelease)
                    .accessibilityIdentifier("Publish.ConfirmReleaseButton")
            }
        }
    }
}

/// One group of the full content of a held update. Never folded: a person must see it before releasing.
private struct HeldUpdateSectionView: View {
    let section: PublishHeldPreviewSection

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text(section.title)
                .font(.callout.weight(.semibold))
            ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, AppSpacing.xs)
    }
}

/// One figure as it would go online: the picture, what is said about it and its data file.
private struct HeldUpdateFigureView: View {
    let figure: PublishHeldFigureItem
    @State private var image: NSImage?
    @State private var isLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text("Figure \(figure.id)")
                .font(.callout.weight(.semibold))
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel("Figure \(figure.id)")
                } else if isLoaded {
                    Text("This picture could not be read.")
                        .font(.callout)
                        .foregroundStyle(.red)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(figure.aspectRatio.map { CGFloat($0) }, contentMode: .fit)
                }
            }
            ForEach(Array(figure.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let dataURL = figure.dataURL {
                Button("Open data file") { NSWorkspace.shared.open(dataURL) }
                    .font(.callout)
                    .buttonStyle(.bordered)
            }
        }
        .padding(.top, AppSpacing.xs)
        .task(id: figure.imageURL) {
            if let url = figure.imageURL {
                image = await WorkflowThumbnailCache.shared.loadThumbnailAsync(url: url, key: "held-update::\(url.path)", maxPixelSize: 1200)
            }
            isLoaded = true
        }
    }
}
