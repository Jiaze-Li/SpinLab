import AppKit
import SwiftUI

/// Publish area: one place showing Library and Research sync targets, states, failure reasons,
/// retry controls, direct links, person-only authorization confirmation, and held-update release.
struct PublishPrimaryView: View {
    @AppContext private var appState: any PublishAppContext
    @State private var requestPendingConfirmation: ResearchPublishScopeRequest?
    @State private var topicPendingRelease: PublishResearchTopicRow?

    private var publish: PublishFeatureStore { appState.publish }
    private var selectedLibraryPath: String? { appState.library.librarySettings.rootPath }
    private var selectedWebRepoPath: String? { appState.library.librarySettings.webLibraryRepoPath }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                headerSection
                librarySection
                researchAuthorizationSection
                researchTopicsSection
            }
            .padding(.horizontal, AppSpacing.xl)
            .padding(.bottom, AppSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            publish.refreshResearchStatus()
            publish.refreshHold()
        }
        .onChange(of: selectedLibraryPath) { _, _ in
            publish.refreshResearchStatus()
            publish.refreshHold()
        }
        .onChange(of: selectedWebRepoPath) { _, _ in
            publish.refreshResearchStatus()
            publish.refreshHold()
        }
        .sheet(item: $requestPendingConfirmation) { request in
            ConfirmScopeRequestSheet(
                request: request,
                openLibraryID: publish.researchSnapshot.openLibraryID,
                topicRows: publish.researchTopicRows,
                onCancel: { requestPendingConfirmation = nil },
                onConfirm: {
                    requestPendingConfirmation = nil
                    publish.confirmPendingScopeRequest(matching: request)
                }
            )
        }
        .sheet(item: $topicPendingRelease) { topic in
            ReleaseHeldUpdatesSheet(
                topic: topic,
                scope: publish.researchScope,
                onCancel: { topicPendingRelease = nil },
                onRelease: {
                    let ids = topic.heldUpdates.map(\.id)
                    topicPendingRelease = nil
                    publish.releaseHeldUpdates(topicID: topic.id, updateIDs: ids)
                }
            )
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.sm) {
                Text("Publish")
                    .font(AppFontScale.sectionTitle)
                Spacer()
                Text(publish.scriptTemplateVersionDisplay)
                    .font(.callout)
                    .accessibilityIdentifier("Publish.ScriptTemplateVersion")
            }
            Text("Manage where the Library and Research topics are published, what syncs automatically, and who authorized it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Website & Library

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("Website & Library")
                .font(AppFontScale.groupHeader)

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                infoRow(label: "Library", value: displayPath(selectedLibraryPath, emptyLabel: "Not selected (choose in Library)"), id: "Publish.SelectedLibraryPath")
                infoRow(label: "Web Repository", value: displayPath(selectedWebRepoPath, emptyLabel: "Not selected"), id: "Publish.SelectedWebRepoPath")
                infoRow(label: "Website", value: PublishFeatureStore.siteURLString + " (deployment not verified)", id: "Publish.WebsiteTarget")
                infoRow(
                    label: "Automatic sync",
                    value: publish.autoPublishEnabled
                        ? "Library and phone-page option lists sync automatically. This switch never authorizes AI research drafts."
                        : "Automatic Library sync is off. This switch never authorizes AI research drafts.",
                    id: "Publish.LibraryAutoSync"
                )
                if publish.hasPendingWholeLibraryAutoPublish {
                    Text("Automatic Library sync is queued to run shortly.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("Publish.LibraryAutoSyncPending")
                }
                infoRow(label: "Publish Assets", value: publish.scriptTemplateVersionDisplay, id: nil)
                if let preflightWarning = publish.preflightIssue(libraryPath: selectedLibraryPath, webRepoPath: selectedWebRepoPath) {
                    Text(preflightWarning)
                        .font(.callout)
                        .foregroundStyle(Color.orange)
                        .accessibilityIdentifier("Publish.PreflightGuidance")
                }
            }
            .cardStyle()
            .accessibilityIdentifier("Publish.SettingsCard")

            HStack(spacing: AppSpacing.sm) {
                Button("Publish to web") {
                    appState.publish.publishWebLibrary(trigger: .manual)
                }
                .font(.callout)
                .buttonStyle(.borderedProminent)
                .disabled(publish.isRunning)
                .accessibilityIdentifier("Publish.PublishButton")

                Button("Choose Web Repository...") {
                    presentWebRepositoryPanel()
                }
                .font(.callout)
                .buttonStyle(.bordered)
                .disabled(publish.isRunning)
                .accessibilityIdentifier("Publish.ChooseWebRepoButton")

                Button("Refresh status") {
                    publish.refreshResearchStatus()
                    publish.refreshHold()
                }
                .font(.callout)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("Publish.RefreshButton")
            }

            if let hold = publish.hold { holdView(hold) }
            statusView
        }
    }

    /// The update that waits for a person: what is held, why, and what can be done about it.
    private func holdView(_ hold: WebPublishHold) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Image(systemName: "hand.raised")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(hold.title)
                    .font(.callout.weight(.semibold))
                Spacer()
            }
            Text(hold.summary)
                .font(.callout)
                .textSelection(.enabled)
            if let removals = hold.removals {
                ForEach(removals.groups, id: \.label) { group in
                    infoRow(label: group.label, value: PublishPresentation.shortList(group.names), id: nil)
                }
            }
            Text(PublishPresentation.holdAdvice(hold.kind))
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Held since \(hold.heldAt, format: .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))")
                .font(.callout)
                .foregroundStyle(.secondary)
            if hold.kind == .removals {
                Button("Publish anyway") {
                    publish.publishAnyway()
                }
                .font(.callout)
                .buttonStyle(.borderedProminent)
                .disabled(publish.isRunning)
                .accessibilityIdentifier("Publish.PublishAnywayButton")
            }
        }
        .cardStyle()
        .accessibilityIdentifier("Publish.HoldCard")
    }

    @ViewBuilder
    private var statusView: some View {
        if publish.outcome != .idle {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                    Image(systemName: PublishPresentation.iconName(for: publish.outcome))
                        .font(.callout.weight(.semibold))
                    Text(PublishPresentation.title(for: publish.outcome))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(PublishPresentation.isFailure(publish.outcome) ? Color.red : Color.primary)
                    if publish.isRunning {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                }
                if let detail = PublishPresentation.detail(for: publish.outcome) {
                    Text(detail)
                        .font(.callout)
                        .textSelection(.enabled)
                }
                if let trigger = publish.trigger {
                    Text(trigger == .automatic ? "Started automatically after a Library change." : "Started manually.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let libraryRootPath = publish.libraryRootPath {
                    infoRow(label: "Last Library", value: libraryRootPath, id: "Publish.LibraryPath")
                }
                if let webRepoPath = publish.webRepoPath {
                    infoRow(label: "Last Web Repository", value: webRepoPath, id: "Publish.WebRepoPath")
                }
                if let completedAt = publish.completedAt {
                    Text("Finished \(completedAt, format: .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if publish.outcome == .pushedToRemote, let url = URL(string: PublishFeatureStore.siteURLString) {
                    Link(PublishFeatureStore.siteURLString + " (not verified)", destination: url)
                        .font(.callout)
                }
            }
            .cardStyle()
            .accessibilityIdentifier("Publish.StatusCard")
        }
    }

    // MARK: Research Authorization

    private var researchAuthorizationSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("Research Authorization")
                .font(AppFontScale.groupHeader)

            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                if let loadError = publish.researchSnapshot.scopeLoadError {
                    Text(loadError)
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                if let request = publish.pendingScopeRequest {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("Authorization request waiting for your confirmation")
                                .font(.callout.weight(.semibold))
                            Spacer()
                        }
                        infoRow(label: "Site", value: request.site, id: "Publish.PendingRequestSite")
                        infoRow(label: "Repository", value: request.remote, id: nil)
                        infoRow(label: "Branch", value: request.branch, id: nil)
                        infoRow(label: "Audience", value: request.audience, id: nil)
                        infoRow(
                            label: "Topics",
                            value: PublishResearchPresentation.topicsDescription(
                                allTopics: request.allTopics,
                                topicIDs: request.topicIDs,
                                rows: publish.researchTopicRows
                            ),
                            id: nil
                        )
                        Text("Nothing is sent for this request until you confirm it here. Once confirmed, AI drafts inside this scope go online without asking each time, and the web pages needed to show them are updated on that site as well.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: AppSpacing.sm) {
                            Button("Review request...") {
                                requestPendingConfirmation = request
                            }
                            .font(.callout)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("Publish.ReviewRequestButton")

                            Button("Dismiss request") {
                                publish.dismissPendingScopeRequest()
                            }
                            .font(.callout)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("Publish.DismissRequestButton")
                        }
                    }
                }

                if let scope = publish.researchScope {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: scope.isConfirmedByPerson ? "checkmark.shield" : "exclamationmark.shield")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(scope.isConfirmedByPerson ? Color.green : Color.orange)
                            Text(scope.isConfirmedByPerson ? "Authorized by you" : "Not confirmed (nothing will be sent)")
                                .font(.callout.weight(.semibold))
                            Spacer()
                        }
                        infoRow(label: "Site", value: scope.site, id: "Publish.AuthSite")
                        infoRow(label: "Repository", value: scope.remote, id: nil)
                        infoRow(label: "Branch", value: scope.branch, id: nil)
                        infoRow(label: "Audience", value: scope.audience, id: nil)
                        infoRow(
                            label: "Topics",
                            value: PublishResearchPresentation.topicsDescription(
                                allTopics: scope.allTopics,
                                topicIDs: scope.topicIDs,
                                rows: publish.researchTopicRows
                            ),
                            id: nil
                        )
                        if let stamp = PublishResearchPresentation.displayTimestamp(scope.authorizedAt) {
                            infoRow(label: scope.isConfirmedByPerson ? "Confirmed" : "Recorded", value: stamp, id: nil)
                        }
                        Text(scope.isConfirmedByPerson
                            ? "AI drafts inside this scope sync automatically after saving. Publishing writes no Note or Result and adopts nothing. Revoking stops further sending; already published content stays online."
                            : "This older authorization was recorded before confirmation in SpinLab was required. Confirm a new request before anything can be sent.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Revoke authorization", role: .destructive) {
                            publish.revokeResearchAuthorization()
                        }
                        .font(.callout)
                        .buttonStyle(.bordered)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("Publish.RevokeAuthButton")
                    }
                } else if publish.pendingScopeRequest == nil {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: "lock")
                                .font(.callout.weight(.semibold))
                            Text("Not authorized")
                                .font(.callout.weight(.semibold))
                        }
                        Text("Research drafts stay on this Mac until you confirm a site, audience, and scope here. Publishing writes no Note or Result and adopts nothing.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if let actionMessage = publish.researchActionMessage {
                    Text(actionMessage)
                        .font(.callout)
                        .foregroundStyle(publish.researchActionIsError ? Color.red : Color.primary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("Publish.ResearchActionMessage")
                }
            }
            .cardStyle()
            .accessibilityIdentifier("Publish.ResearchAuthCard")
        }
    }

    // MARK: Research Topics

    private var researchTopicsSection: some View {
        let expandedBinding = Binding(
            get: { publish.researchTopicsExpanded },
            set: { publish.setResearchTopicsExpanded($0) }
        )
        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            CollapsibleSectionHeader(
                title: "Research Topics",
                isExpanded: expandedBinding
            ) {
                if !publish.researchTopicRows.isEmpty {
                    Text("\(publish.researchTopicRows.count)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if publish.researchTopicsExpanded {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    if let syncError = publish.researchSnapshot.syncLoadError {
                        Text(syncError)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                    if let libError = publish.researchSnapshot.libraryLoadError {
                        Text(libError)
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if publish.researchTopicRows.isEmpty {
                        Text("No research topics in this Library yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(publish.researchTopicRows) { row in
                            topicRowCard(row)
                        }
                    }
                }
                .padding(.leading, CollapsibleSectionHeader<EmptyView>.contentIndent)
            }
        }
        .accessibilityIdentifier("Publish.ResearchTopicsSection")
    }

    private func topicRowCard(_ row: PublishResearchTopicRow) -> some View {
        let isBusy = publish.activeResearchTopicID == row.id
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Image(systemName: PublishResearchPresentation.stateIcon(for: row.syncState))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(row.isFailure ? Color.orange : Color.primary)
                Text(row.displayTitle)
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(row.stateLabel)
                    .font(.callout)
                    .foregroundStyle(row.isFailure ? Color.red : Color.secondary)
                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            Text(row.pageReadableLabel)
                .font(.callout)
                .foregroundStyle(row.pageReadableStatus == "notReadable" ? Color.red : Color.secondary)

            if let synced = PublishResearchPresentation.displayTimestamp(row.syncedAt) {
                infoRow(label: "Last synced", value: synced, id: nil)
            } else if let attempted = PublishResearchPresentation.displayTimestamp(row.lastAttemptAt) {
                infoRow(label: "Last attempt", value: attempted, id: nil)
            }

            if let reason = row.statusReason, !reason.isEmpty {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(row.isFailure ? Color.red : Color.primary)
                    .textSelection(.enabled)
            }

            if !row.heldUpdates.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text("Kept on this Mac (\(row.heldUpdates.count)):")
                        .font(.callout.weight(.semibold))
                    ForEach(row.heldUpdates) { held in
                        Text("• \(held.title) — \(held.summary) (\(held.reason))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: AppSpacing.sm) {
                Button("Retry") {
                    publish.retryResearchTopic(topicID: row.id)
                }
                .font(.callout)
                .buttonStyle(.bordered)
                .disabled(publish.activeResearchTopicID != nil)
                .accessibilityIdentifier("Publish.RetryTopic.\(row.id)")

                if row.canRelease {
                    Button("Release...") {
                        topicPendingRelease = row
                    }
                    .font(.callout)
                    .buttonStyle(.borderedProminent)
                    .disabled(publish.activeResearchTopicID != nil || publish.researchScope?.isConfirmedByPerson != true)
                    .accessibilityIdentifier("Publish.ReleaseTopic.\(row.id)")
                }

                if let url = row.directLink {
                    Link("Open page", destination: url)
                        .font(.callout)
                }
            }
        }
        .cardStyle()
    }

    private func infoRow(label: String, value: String, id: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
            Text("\(label):")
                .font(.callout.weight(.semibold))
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .accessibilityIdentifier(id ?? "")
        }
    }

    private func displayPath(_ path: String?, emptyLabel: String) -> String {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return emptyLabel
        }
        return trimmed
    }

    private func presentWebRepositoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Web Repository"
        panel.message = "Select the local SpinLab-Web-Library git repository folder."
        if panel.runModal() == .OK, let url = panel.url {
            appState.library.updateWebLibraryRepoPath(to: url)
        }
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding(.vertical, AppSpacing.sm)
            .padding(.horizontal, AppSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
    }
}

/// Plain-language text for a publish outcome.
enum PublishPresentation {
    static func title(for outcome: PublishOutcome) -> String {
        switch outcome {
        case .idle: return "Not published in this session."
        case .running: return "Publishing..."
        case .noChanges: return "No changes to publish."
        case .pushedToRemote: return "Pushed to GitHub."
        case .held: return "Held. Nothing was published."
        case let .failed(stage, _): return "Publish failed (\(stageLabel(stage)))."
        }
    }

    static func detail(for outcome: PublishOutcome) -> String? {
        switch outcome {
        case .pushedToRemote: return PublishFeatureStore.deploymentUnverifiedMessage
        case .noChanges: return "Site is already up to date."
        case let .failed(_, summary): return summary
        case .idle, .running, .held: return nil
        }
    }

    /// What the person can do about a held update.
    static func holdAdvice(_ kind: WebPublishHold.Kind) -> String {
        switch kind {
        case .removals:
            return "The page stays as it is until you decide. Publish anyway if this is what you want; otherwise restore the content in the Library and the update goes out by itself."
        case .conflict:
            return "Nothing was forced. Resolve it in the Web Repository, then press Publish to web."
        case .publish:
            return "SpinLab tries again by itself. If it keeps failing, check the network and the GitHub sign-in of the Web Repository."
        case .export, .validate, .check:
            return "The page stays as it is. SpinLab tries again by itself; Publish to web tries now."
        }
    }

    static func shortList(_ names: [String], limit: Int = 20) -> String {
        let shown = names.prefix(limit).joined(separator: ", ")
        return names.count > limit ? "\(shown) and \(names.count - limit) more" : shown
    }

    static func iconName(for outcome: PublishOutcome) -> String {
        switch outcome {
        case .running: return "arrow.triangle.2.circlepath"
        case .noChanges, .pushedToRemote: return "checkmark.circle"
        case .held: return "hand.raised"
        case .failed: return "exclamationmark.triangle"
        case .idle: return "square.and.arrow.up"
        }
    }

    static func isFailure(_ outcome: PublishOutcome) -> Bool {
        if case .failed = outcome { return true }
        return false
    }

    static func stageLabel(_ stage: PublishFailureStage) -> String {
        switch stage {
        case .export: return "export"
        case .validate: return "validation"
        case .check: return "page check"
        case .conflict: return "Web Repository conflict"
        case .publish: return "git publish"
        case .process: return "script"
        case .launch: return "could not start"
        }
    }
}
