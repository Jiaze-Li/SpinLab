import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// V5.3.8 — Inbox Detail / Inspector resolution.
///
/// Before this pass, Inbox Detail always rendered a static `InboxInspectorReservedPanel`
/// placeholder, while a fully-implemented `InboxInspectorPanel` (file summary, routing
/// summary, warnings) sat in the codebase with zero runtime call sites. This wires the real
/// inspector into Detail, driven by the same `appState.selectedPendingImport` identity
/// Primary (`InboxOperationPanel`'s List selection) already owns — no second Inbox state
/// model, no new selection/routing/import behavior.
@Suite("V5.3.8 Inbox Detail Inspector", .rulesGlobalState)
struct V538InboxDetailInspectorTests {

    private func pending(_ fileName: String) -> SpinLabDomain.PendingImport {
        SpinLabDomain.PendingImport(
            workflow: .amrPhe, fileName: fileName, sourceFilePath: "/tmp/\(fileName)",
            originalFilePath: "/tmp/\(fileName)", importedAt: .now, status: .needsConfirmation,
            parsedHints: SpinLabDomain.ParsedFilenameHints())
    }

    private func loadSource(_ relativePath: String) throws -> String {
        let base = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SpinLabAppTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        return try String(contentsOf: base.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("Inbox Detail mounts the inspector for the selection Primary drives")
    func detailContentRoutesToInboxDetailView() throws {
        let content = try loadSource("Sources/SpinLabApp/App/AppDetailContent.swift")
        #expect(content.contains("InboxDetailView()"),
                "Inbox Detail must render the real InboxDetailView, not a placeholder")
        let detail = try loadSource("Sources/SpinLabApp/Inbox/UI/InboxDetailView.swift")
        #expect(detail.contains("appState.selectedPendingImport"),
                "InboxDetailView must read the same selectedPendingImport identity Primary drives")
        #expect(detail.contains("InboxInspectorPanel(pending: pending)"),
                "InboxDetailView must mount the real inspector when a pending import is selected")
        let primary = try loadSource("Sources/SpinLabApp/Inbox/UI/InboxOperationPanel.swift")
        #expect(primary.contains("selectedPendingImportID"), "Primary must drive the selection Detail reads")
    }

    @Test("Inbox inspector shows the pending import's warnings")
    func inspectorShowsPendingWarnings() throws {
        let source = try loadSource("Sources/SpinLabApp/Inbox/UI/InboxInspectorPanel.swift")
        #expect(source.contains("appState.pendingDisplayWarningItems(for: pending)"),
                "import warnings must stay visible in the inspector")
    }

    @MainActor
    @Test("selectedPendingImport is a live projection of the selected ID")
    func selectedPendingImportIsProjection() {
        let appState = SpinLabAppState()
        let first = pending("a.dat"), second = pending("b.dat")
        appState.inbox.pendingImports = [first, second]
        appState.inbox.selectedPendingImportID = second.id
        #expect(appState.selectedPendingImport?.id == second.id)
        appState.inbox.pendingImports = [first]
        #expect(appState.selectedPendingImport == nil, "a removed import must not survive as a stale copy")
    }
}
