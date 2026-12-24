// The Sample editor offers a field only for what a Sample edit may change (#840).
import AppKit
import SwiftUI
import Testing
@testable import SpinLabApp

@MainActor
@Suite("Sample editor: read-only Metadata (#840)", .rulesGlobalState)
struct SampleEditReadOnlyMetadataTests {
    private static let sample = LibrarySample(
        id: "PN99|b|STO|111", displayName: "PN99 b", batchId: "PN99",
        substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: ["STO"], substrateTags: [],
        metadata: ["device": "synthetic-device", "生长温度": "synthetic-growth"],
        orderedMetadata: [
            LibraryMetadataItem(key: "device", value: "synthetic-device"),
            LibraryMetadataItem(key: "生长温度", value: "synthetic-growth")
        ],
        numericTags: ["thickness": 12], numericDisplay: ["thickness": "12 nm"],
        updatedAt: Date(timeIntervalSince1970: 0)
    )

    @Test("A draft marks as editable exactly the Metadata that the shared ownership rule lets a Sample change")
    func draftFollowsTheOwnershipRule() throws {
        let service = LibrarySampleEditService()
        var draft = service.makeDraft(from: Self.sample)
        #expect(draft.metadataValues.count == 2)
        for entry in draft.metadataValues {
            #expect(entry.isEditable == (LibraryFieldOwnershipRuleBook.shared.scope(for: entry.key) == .sample))
        }
        let owned = LibrarySampleEditService(fieldOwnership: .init(batchOwnedAliases: [], sampleOwnedAliases: ["device"]))
        #expect(owned.makeDraft(from: Self.sample).metadataValues.filter(\.isEditable).map(\.key) == ["device"])

        // Numeric values can still be changed, and Metadata stays as it was.
        draft.numericValues[0].value = "12.5"
        let saved = try service.apply(draft: draft, to: Self.sample)
        #expect(saved.numericTags["thickness"] == 12.5)
        #expect(saved.metadata == Self.sample.metadata)
    }

    @Test("A Metadata value missing from the ordered list is shown on the page and in the editor")
    func unorderedValueIsShown() {
        var sample = Self.sample
        sample.metadata["remark"] = "synthetic-remark"
        let expected = ["device", "生长温度", "remark"]
        #expect(LibrarySampleEditService().makeDraft(from: sample).metadataValues.map(\.key) == expected)
        let shown = LibraryViewComputationService().makeDetailSections(for: sample).metadataFields
        #expect(shown.map(\.label) == expected)
        #expect(shown.last?.value == "synthetic-remark")
    }

    @Test("The editor has a field for the numeric value and none for Metadata, unless the Sample owns it")
    func editorFieldsFollowTheDraft() throws {
        let shared = try fieldValues(editing: LibrarySampleEditService().makeDraft(from: Self.sample))
        #expect(shared == ["12"])

        let owned = LibrarySampleEditService(fieldOwnership: .init(batchOwnedAliases: [], sampleOwnedAliases: ["device"]))
        #expect(try fieldValues(editing: owned.makeDraft(from: Self.sample)) == ["12", "synthetic-device"])
    }

    @Test("The hint names Growth only where the Batch has a Growth record to change")
    func hintMatchesTheBatch() {
        #expect(LibraryDetailView.readOnlyMetadataHint(isV2Library: true, hasGrowths: true).contains("with Growth on the Batch page"))
        #expect(LibraryDetailView.readOnlyMetadataHint(isV2Library: true, hasGrowths: false).contains("has no Growth record"))
        #expect(LibraryDetailView.readOnlyMetadataHint(isV2Library: false, hasGrowths: false).contains("Edit Batch"))
    }

    /// The values in the input fields of the real Detail page while `draft` is edited.
    private func fieldValues(editing draft: LibrarySampleEditDraft) throws -> [String] {
        let settings = FileManager.default.temporaryDirectory.appending(path: "readonly-metadata-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: settings) }
        let appState = SpinLabAppState(
            environment: .live(), rulesBookSettings: RulesBookSettings(),
            librarySettingsStore: LibrarySettingsStore(settingsURL: settings)
        )
        let library = appState.library
        library.libraryExistingGroups["PN"] = [LibraryPreviewBatchGroup(batchId: "PN99", samples: [Self.sample])]
        library.librarySelectedPrefix = "PN"
        library.librarySelectedBatchId = "PN99"
        library.librarySelectedSampleId = Self.sample.id
        library.libraryActiveSelectionSource = .drawer
        library.currentRoute = .sampleWorkspace(prefix: "PN", batchId: "PN99")
        library.librarySampleEditDraft = draft

        let host = NSHostingView(rootView: LibraryDetailView(state: LibraryWorkspaceState()).environment(\.appContext, appState))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        func fields(in view: NSView) -> [String] {
            if let field = view as? NSTextField, field.isEditable { return [field.stringValue] }
            return view.subviews.flatMap(fields)
        }
        return fields(in: host).sorted()
    }
}
