import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp

/// Current Controls Surface replacement for the retired v5.5.7 source-inspection guards.
/// The Workbench has no title controls and draws no title; all Plot Modes reuse shared Axes and typography.
@MainActor
@Suite("Shared Controls Surface — Title and range reset", .rulesGlobalState)
struct V557StandardXYSharedTypographyTitleTests {
    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadSource(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot().appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("No Plot Mode offers a title control; shared Common holds only the background toggle (specs/06 CS-9)")
    func noTitleControls() throws {
        let surface = try loadSource("Sources/SpinLabApp/Workbench/Plot/ControlsSurface/WorkbenchControlsSurface.swift")
        let common = try loadSource("Sources/SpinLabApp/Workbench/Plot/ControlsSurface/WorkbenchCommonControls.swift")
        #expect(surface.contains("WorkbenchCommonControls(model: descriptor.common)"))
        #expect(common.contains("SharedPlotTransparentBackgroundToggle("))
        for file in ["WorkbenchCommonControls.swift", "CartesianXYPlotControls.swift", "DualAxisPlotControls.swift", "HeatmapPlotControls.swift"] {
            let src = try loadSource("Sources/SpinLabApp/Workbench/Plot/ControlsSurface/" + file)
            #expect(!src.contains("Show Title") && !src.contains("Plot title"), "\(file) must offer no title control")
            if file != "WorkbenchCommonControls.swift" {
                #expect(!src.contains("WorkbenchCommonControls("), "\(file) must not mount a second Common")
            }
        }
    }

    @Test("The Workbench draws no title on Cartesian or dual-axis plots")
    func workbenchDrawsNoTitle() {
        let appState = SpinLabAppState()
        let ahe = appState.workbench.aheWorkspace
        #expect(ahe.tabs.activeState.showTitle == false)
        let omega = appState.workbench.threeOmegaWorkspace
        omega.temperatureDependenceDisplayState.showTitle = true   // as an old Pack may hold it
        #expect(omega.temperatureDependenceDisplayState.workbenchSnapshot().showTitle == false)
    }

    @Test("Range reset is owned by shared Axes and wired from both Cartesian and dual-axis adapters")
    func resetRangesSharedWiring() throws {
        let root = "Sources/SpinLabApp/"
        let axes = try loadSource(root + "Workbench/Plot/ControlsSurface/PlotAxesControls.swift")
        #expect(axes.contains("PlotRangeResetControl(hasActiveOverride: model.hasRangeOverride, onReset: model.onResetRanges, alwaysPresent: true)"))
        for name in ["CartesianXYPlotControls.swift", "DualAxisPlotControls.swift"] {
            let src = try loadSource(root + "Workbench/Plot/ControlsSurface/" + name)
            #expect(src.contains("PlotAxesControls(model: axesModel"), "\(name) must use shared Axes")
            #expect(src.contains("onResetRanges: model.onResetRanges"), "\(name) must forward its reset callback")
            #expect(!src.contains("PlotRangeResetControl("), "\(name) must not create a second reset control")
        }
    }
}
