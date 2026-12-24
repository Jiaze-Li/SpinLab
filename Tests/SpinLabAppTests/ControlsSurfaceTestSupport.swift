import AppKit
import SwiftUI
@testable import SpinLabApp

/// Shared fixtures for Controls Surface contract tests. Models are built from plain values so
/// the real shared components run in a real SwiftUI layout pass without any workflow store.
@MainActor
enum ControlsSurfaceFixtures {
    static let representativeWidths: [CGFloat] = [300, 364, 420, 520, 720]

    static func common() -> WorkbenchCommonControlsModel {
        WorkbenchCommonControlsModel(globalPlotDefaults: .constant([:]), onStyleChange: {})
    }

    static func cartesian(capabilities: CartesianXYCapabilities = []) -> CartesianXYControlsModel {
        CartesianXYControlsModel(
            capabilities: capabilities,
            minGapFraction: .constant(0.15),
            seriesRenderMode: .constant(.line), globalPlotDefaults: .constant([:]),
            chartStyleOverrides: .constant([:]),
            series: CartesianXYSeriesControls(
                payload: nil, controlModel: nil, currentOrder: nil, hiddenKeys: [], labelOverrides: [:],
                canReorder: false, onOrderCommit: { _ in }, onVisibilityChange: { _, _ in }, onRenameLabel: { _, _ in }),
            xLabelOverride: "", yLabelOverride: "", renderedXLabel: "X", renderedYLabel: "Y",
            sourceResetToken: "t", onXLabelOverride: { _ in }, onYLabelOverride: { _ in },
            activeLayout: nil, axisRangeOverride: nil, onAxisBoundUpdate: { _, _ in }, onResetRanges: {},
            tickOverride: nil, onTickCountUpdate: { _, _ in }, onChange: {}, onTransientChange: {})
    }

    static func dualAxis(state: DualAxisDisplayState = DualAxisDisplayState()) -> DualAxisControlsModel {
        DualAxisControlsModel(
            displayState: .constant(state),
            globalPlotDefaults: .constant([:]), chartStyleOverrides: .constant([:]),
            activeLayout: nil, sourceResetToken: "t", renderedXLabel: "T", renderedLeftYLabel: "L",
            renderedRightYLabel: "R", onDisplayStateChange: {}, onTransientChange: {}, onResetRanges: {})
    }

    /// `withAxes: true` is the RSM capability configuration (X/Y labels + ticks, Axis/Ticks fonts);
    /// `false` is the axis-free AFM configuration (no font sizes, no axes).
    static func heatmap(mode: HeatmapZDomainMode = .auto, withAxes: Bool = false,
                        interpolation: HeatmapInterpolationMode = .nearest) -> HeatmapControlsModel {
        HeatmapControlsModel(
            colorScaleMode: .linear, interpolationMode: interpolation,
            zDomainState: HeatmapZDomainState(mode: mode), showColorbar: true,
            globalPlotDefaults: .constant([:]),
            fontRoles: withAxes ? [.axis, .ticks] : [],
            axes: withAxes
                ? PlotAxesModel(
                    sourceResetToken: "t",
                    labels: [
                        PlotAxisLabelModel(role: .x, rendered: "Qx", override: "", onCommit: { _ in }),
                        PlotAxisLabelModel(role: .y, rendered: "Qz", override: "", onCommit: { _ in }),
                    ],
                    ticks: [
                        PlotAxisTickModel(role: .x, count: 5, onChange: { _ in }),
                        PlotAxisTickModel(role: .y, count: 5, onChange: { _ in }),
                    ])
                : PlotAxesModel(sourceResetToken: "t"),
            onStyleChange: {},
            onColorScaleModeChange: { _ in }, onInterpolationModeChange: { _ in },
            onZDomainStateChange: { _ in }, onShowColorbarChange: { _ in })
    }

    static func descriptor(_ plot: WorkbenchControlsPlotAdapter, specific: WorkbenchSpecificContent = .empty) -> WorkbenchControlsDescriptor {
        WorkbenchControlsDescriptor(common: common(), plot: plot, specific: specific)
    }
}

final class ExpRoot: @unchecked Sendable { var width: CGFloat = -1 }
@MainActor enum Exp {
    static let mode = ProcessInfo.processInfo.environment["SETTLE_MODE"] ?? "879"
    static let watch = ProcessInfo.processInfo.environment["SETTLE_WATCH"] == "1"
    static var settles = 0
}

/// Hosts a view in a real window, runs a real layout pass at a given width and returns the
/// facts reported by the shared layout containers.
@MainActor
final class ControlsSurfaceHost<Content: View> {
    let probe = WorkbenchLayoutProbe()
    let rootBox = ExpRoot()
    private let window: NSWindow
    private let hosting: NSHostingView<AnyView>

    init(width: CGFloat, @ViewBuilder content: () -> Content) {
        let probe = self.probe, rootBox = self.rootBox
        hosting = NSHostingView(rootView: AnyView(
            ScrollView(.vertical) { content().padding(.horizontal, 0) }
                .environment(\.workbenchLayoutProbe, probe)
                .background(GeometryReader { p in
                    Color.clear.onAppear { rootBox.width = p.size.width }.onChange(of: p.size.width) { _, w in rootBox.width = w }
                })
        ))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        settle()
    }

    func resize(to width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 900))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        settle()
    }

    private func settle() {
        let mode = Exp.mode, t0 = DispatchTime.now().uptimeNanoseconds
        func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 }
        var frames: [String: CGRect] = [:], same = 0, passes = 0
        let before = probe.frames
        if mode == "old" {
            for _ in 0..<3 {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                passes += 1
            }
        } else {
            for _ in 0..<(mode == "new" ? 500 : 15) where same < 2 {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
                let now = probe.frames
                let current = mode != "new" || abs(rootBox.width - hosting.bounds.width) < 0.01
                same = current && !now.isEmpty && now == frames ? same + 1 : 0
                frames = now
                passes += 1
            }
        }
        Exp.settles += 1
        guard Exp.watch else { return }
        let stop = probe.frames, stopMS = ms(), root = rootBox.width, want = hosting.bounds.width
        var changes: [String] = [], last = stop
        for k in 1...30 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            let now = probe.frames
            if now != last {
                let ids = now.filter { last[$0.key] != $0.value }.map(\.key).sorted()
                changes.append("k\(k)@\(Int(ms()))ms:\(ids.count)ids[\(ids.prefix(3).joined(separator: ","))] root=\(rootBox.width)")
                last = now
            }
        }
        let line = "mode=\(mode) want=\(want) root=\(root) passes=\(passes) stop=\(String(format: "%.1f", stopMS))ms n=\(stop.count) unchangedSinceBefore=\(stop == before && !before.isEmpty)"
        print(changes.isEmpty ? "[SETTLE] \(line)" : "[SETTLE-LATE] \(line) changes=\(changes)")
    }

    var width: CGFloat { hosting.bounds.width }

    /// PNG of the laid-out surface (non-interactive: renders the hosting view, never the desktop).
    func snapshotPNG() -> Data? {
        let contentBottom = probe.frames.values.map(\.maxY).max() ?? 80
        let size = NSSize(width: hosting.bounds.width, height: min(contentBottom + 24, 900))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: NSRect(origin: .zero, size: size)) else { return nil }
        hosting.cacheDisplay(in: NSRect(origin: .zero, size: size), to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

/// Compares one section of two hosted Surfaces. Everything uses the same 1 pt tolerance, order
/// included: controls on one visual line sit fractions of a point apart, so an order taken from
/// rounded coordinates can differ between two layouts that are equal within that tolerance.
enum ControlsLayoutComparison {
    typealias Frames = [(id: String, frame: CGRect)]
    private static let tolerance: CGFloat = 1.0

    static func sameLayout(_ a: Frames, _ b: Frames, ignoring: (String) -> Bool = { _ in false }) -> String? {
        if let problem = idOrOrderProblem(a, b) { return problem }
        let other = Dictionary(uniqueKeysWithValues: b.map { ($0.id, $0.frame) })
        for x in a where !ignoring(x.id) {
            let y = other[x.id]!
            let d = [abs(x.frame.minX - y.minX), abs(x.frame.minY - y.minY),
                     abs(x.frame.width - y.width), abs(x.frame.height - y.height)].max() ?? 0
            if d > tolerance { return "\(x.id) frame \(x.frame) vs \(y)" }
        }
        return nil
    }

    /// Common's composition: same ids in the same order, and the controls on the same lines with the
    /// same heights.
    static func sameCommon(_ a: Frames, _ b: Frames) -> String? {
        if let problem = idOrOrderProblem(a, b) { return problem }
        let other = Dictionary(uniqueKeysWithValues: b.map { ($0.id, $0.frame) })
        for x in a {
            let y = other[x.id]!
            if abs(x.frame.minY - y.minY) > tolerance || abs(x.frame.height - y.height) > tolerance {
                return "\(x.id) line/height \(x.frame) vs \(y)"
            }
        }
        return nil
    }

    /// A different set of controls, or two controls that clearly swap reading order.
    private static func idOrOrderProblem(_ a: Frames, _ b: Frames) -> String? {
        let aIDs = a.map(\.id).sorted(), bIDs = b.map(\.id).sorted()
        guard aIDs == bIDs else {
            return "ids differ: \(Set(aIDs).symmetricDifference(bIDs).sorted())\n\(dump(a))\nvs\n\(dump(b))"
        }
        let other = Dictionary(uniqueKeysWithValues: b.map { ($0.id, $0.frame) })
        for x in a {
            for y in a where precedes(x.frame, y.frame) && precedes(other[y.id]!, other[x.id]!) {
                return "order differs: \(x.id) and \(y.id) swap\n\(dump(a))\nvs\n\(dump(b))"
            }
        }
        return nil
    }

    /// True only when `p` is read before `q` by more than the tolerance.
    private static func precedes(_ p: CGRect, _ q: CGRect) -> Bool {
        if abs(p.minY - q.minY) > tolerance { return p.minY < q.minY }
        return q.minX - p.minX > tolerance
    }

    private static func dump(_ frames: Frames) -> String {
        frames.map { "  \($0.id) \($0.frame)" }.joined(separator: "\n")
    }
}

/// Geometry checks shared by the layout tests.
enum ControlsGeometry {
    /// Top-level semantic units: `controls.<section>.<group>`.
    static func groupIDs(_ probe: WorkbenchLayoutProbe) -> [String] {
        probe.frames.keys.filter { $0.split(separator: ".").count == 3 && $0.hasPrefix("controls.") }
            .sorted { lhs, rhs in
                let a = probe.frames[lhs]!, b = probe.frames[rhs]!
                return a.minY == b.minY ? a.minX < b.minX : a.minY < b.minY
            }
    }

    /// Groups sharing one visual line must share their first text baseline (VC-5, CS-33).
    static func baselineProblems(_ probe: WorkbenchLayoutProbe) -> [String] {
        var out: [String] = []
        let offsets = probe.baselineOffsets
        let ids = groupIDs(probe).filter { offsets[$0] != nil }
        for (i, a) in ids.enumerated() {
            for b in ids[(i + 1)...] {
                let fa = probe.frames[a]!, fb = probe.frames[b]!
                guard fa.minY < fb.maxY - 1, fb.minY < fa.maxY - 1, fa.maxX <= fb.minX + 1 || fb.maxX <= fa.minX + 1 else { continue }
                let ya = fa.minY + offsets[a]!, yb = fb.minY + offsets[b]!
                if abs(ya - yb) > 1.0 { out.append("baseline of \(a) (\(ya)) differs from \(b) (\(yb))") }
            }
        }
        return out
    }

    /// Every id must have been rendered through a shared text role (VC-1/2).
    static func roleProblems(_ probe: WorkbenchLayoutProbe, expecting expected: [String: WorkbenchTextRole]) -> [String] {
        expected.compactMap { id, role in
            probe.roles[id] == role ? nil : "\(id) is not rendered with the \(role.rawValue) text role (got \(probe.roles[id]?.rawValue ?? "none"))"
        }.sorted()
    }

    /// Returns human-readable problems (empty = geometry is sound).
    static func problems(_ probe: WorkbenchLayoutProbe, width: CGFloat) -> [String] {
        var out: [String] = []
        let groups = groupIDs(probe)
        for id in groups {
            let f = probe.frames[id]!
            if f.minX < -0.5 || f.maxX > width + 0.5 { out.append("\(id) out of bounds \(f) for width \(width)") }
        }
        for (i, a) in groups.enumerated() {
            for b in groups[(i + 1)...] {
                let fa = probe.frames[a]!, fb = probe.frames[b]!
                let inter = fa.insetBy(dx: 0.5, dy: 0.5).intersection(fb.insetBy(dx: 0.5, dy: 0.5))
                if !inter.isNull && inter.width > 0 && inter.height > 0 { out.append("\(a) overlaps \(b)") }
            }
        }
        for (id, frame) in probe.frames where id.hasSuffix("#content") {
            let rowID = String(id.dropLast("#content".count))
            if let row = probe.frames[rowID], frame.maxX > row.maxX + 0.5 {
                out.append("\(rowID) input overflows its row (clipped): content \(frame.maxX) > row \(row.maxX)")
            }
        }
        for (id, frame) in probe.frames where id.split(separator: ".").count > 3 && !id.hasSuffix("#content") {
            let parts = id.split(separator: ".")
            let parent = parts.prefix(3).joined(separator: ".")
            if let pf = probe.frames[parent], !pf.insetBy(dx: -1, dy: -1).contains(frame) {
                out.append("\(id) escapes its group \(parent)")
            }
        }
        out += probe.undersizedControls.map { "undersized \($0)" }
        out += baselineProblems(probe)
        out += probe.splitPairs
        for clip in probe.clips { out.append("\(clip.id) clipped: needs \(clip.required), given \(clip.given)") }
        return out
    }
}
