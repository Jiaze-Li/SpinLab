import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp

/// #497: a Detail-pane section wider than the pane stretches the whole column and pushes the header
/// actions (Edit, Add Photos…) off-screen. #498: the move-photo sheet listed Batches with no target.
@MainActor
@Suite("Library Detail pane fit and move-photo targets (#497, #498)", .rulesGlobalState)
struct LibraryDetailPaneFitTests {
    /// Pane widths minus the Detail view's side insets (16 + 12 each side): default and narrowest pane.
    private static let contentWidths: [CGFloat] = [
        WorkspaceLayoutDefaults.standard.rightIdeal - 56,
        WorkspaceLayoutDefaults.standard.rightMin - 56
    ]

    private func fittedWidth(_ view: some View, proposing width: CGFloat) async throws -> CGFloat {
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(NSSize(width: width, height: 900))
        // Sections load their rows in `.task`.
        try await Task.sleep(for: .milliseconds(300))
        controller.view.layoutSubtreeIfNeeded()
        return controller.sizeThatFits(in: CGSize(width: width, height: 10_000)).width
    }

    @Test("Device dimensions, photos and measurements fit the default and narrowest Detail pane")
    func sectionsFitThePane() async throws {
        let s = try AssetTestSupport.makeScenario()
        let settings = s.root.deletingLastPathComponent().appending(path: s.root.lastPathComponent + "-settings.json")
        defer {
            try? FileManager.default.removeItem(at: s.root)
            try? FileManager.default.removeItem(at: settings)
        }
        let appState = SpinLabAppState(
            environment: .live(), rulesBookSettings: RulesBookSettings(),
            librarySettingsStore: LibrarySettingsStore(settingsURL: settings)
        )
        appState.updateLibraryRoot(to: s.root)
        var sample = s.sampleA
        sample.deviceGeometry = SampleDeviceGeometry(
            defaults: .init(lxxUm: 100, lxyUm: 50, thicknessNm: 10),
            devices: [.init(angleDeg: 45, number: 2, lxxUm: 100, lxyUm: 50, thicknessNm: 10)]
        )

        for width in Self.contentWidths {
            let sections: [(String, AnyView)] = [
                ("devices", AnyView(SampleDeviceGeometrySection(sample: sample))),
                ("photos", AnyView(SampleAttachmentsSection(sample: sample))),
                ("measurements", AnyView(LibraryV2AssetsSection(sample: sample)))
            ]
            for (name, section) in sections {
                let fitted = try await fittedWidth(section.environment(\.appContext, appState), proposing: width)
                #expect(fitted <= width, "\(name) needs \(fitted) pt of \(width) pt")
            }
        }
    }

    @Test("A Batch whose only Sample already owns the photo, or that has no Sample, is not offered")
    func moveTargetsSkipEmptyBatches() throws {
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let groups = [("PN501", [s.sampleA]), ("PN502", [s.sampleB]), ("PN503", [])]
            .map { (batchId: $0.0, samples: $0.1) }

        let targets = MovePhotoSheet.targetGroups(groups, excluding: s.uidA)

        #expect(targets.map(\.batchId) == ["PN502"])
        #expect(targets.flatMap(\.samples).map(\.id) == [s.sampleB.id])
    }

    private static let exportKey = "SPINLAB_DETAIL_GUI_EXPORT_DIR"

    /// Not a check: writes the Library that `scripts/gui_validation/library_detail_fit_flow.js` runs on.
    @Test("Export the two-Batch GUI fixture", .enabled(if: ProcessInfo.processInfo.environment[exportKey] != nil, "\(exportKey) not set"))
    func exportGUIFixture() throws {
        let destination = try #require(ProcessInfo.processInfo.environment[Self.exportKey])
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        _ = try SampleAttachmentService(assets: s.service).add(
            SampleAttachmentRequest(
                sampleUID: s.uidA, data: SampleAttachmentTests.jpeg(), originalFilename: "synthetic.jpg",
                caption: nil, takenAt: nil, originOperationID: nil
            ),
            operationID: UUID().uuidString, rootURL: s.root
        )
        _ = try s.store.syncIndexFromFilesystem(rootURL: s.root)
        try FileManager.default.copyItem(at: s.root, to: URL(fileURLWithPath: destination, isDirectory: true))
    }
}
