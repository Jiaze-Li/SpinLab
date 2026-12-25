import AppKit
import SwiftUI
import Testing
@testable import SpinLabApp

/// Real SwiftUI layout tests of the shared Controls Surface (no source-text checks).
@MainActor
@Suite("Controls Surface — real layout", .layoutNotes)
struct ControlsSurfaceLayoutTests {
    private typealias F = ControlsSurfaceFixtures

    private func surface(_ plot: WorkbenchControlsPlotAdapter, specific: WorkbenchSpecificContent = .empty,
                         width: CGFloat) async -> ControlsSurfaceHost<WorkbenchControlsSurface> {
        // Host creation is expensive; yield afterwards so other main-actor work (and its
        // time-based expectations) is never starved for the length of a whole test.
        let host = ControlsSurfaceHost(width: width) { WorkbenchControlsSurface(descriptor: F.descriptor(plot, specific: specific)) }
        await Task.yield()
        return host
    }

    private func allPlots() -> [(String, WorkbenchControlsPlotAdapter)] {
        [("cartesianXY", .cartesianXY(F.cartesian())), ("dualAxis", .dualAxis(F.dualAxis())), ("heatmap", .heatmap(F.heatmap()))]
    }

    @Test("Each Plot Mode mounts Common + Plot with sound geometry at every representative width")
    func geometryAtRepresentativeWidths() async {
        for (name, plot) in allPlots() {
            let host = await surface(plot, width: F.representativeWidths[0])
            for width in F.representativeWidths {
                host.resize(to: width)
                await Task.yield()
                let problems = ControlsGeometry.problems(host.probe, width: width)
                #expect(problems.isEmpty, "\(name)@\(Int(width)): \(problems)")
                #expect(host.probe.frames.keys.contains { $0.hasPrefix("controls.common.") })
                #expect(host.probe.frames.keys.contains { $0.hasPrefix("controls.plot.") })
            }
        }
    }

    @Test("Narrow widths wrap groups: more lines at 300 than at 720")
    func narrowWrapsMore() async {
        for (name, plot) in allPlots() {
            let narrow = await surface(plot, width: 300)
            let wide = await surface(plot, width: 720)
            let narrowHeight = ControlsGeometry.groupIDs(narrow.probe).compactMap { narrow.probe.frames[$0]?.maxY }.max() ?? 0
            let wideHeight = ControlsGeometry.groupIDs(wide.probe).compactMap { wide.probe.frames[$0]?.maxY }.max() ?? 0
            #expect(narrowHeight > wideHeight, "\(name): narrow \(narrowHeight) should be taller than wide \(wideHeight)")
        }
    }

    @Test("Common is identical for every Plot Mode: same ids, same order, same widths")
    func commonIdentity() async {
        func signature(_ host: ControlsSurfaceHost<WorkbenchControlsSurface>) -> [String] {
            host.probe.frames.keys.filter { $0.hasPrefix("controls.common.") }
                .sorted { (host.probe.frames[$0]!.minY, host.probe.frames[$0]!.minX, $0) < (host.probe.frames[$1]!.minY, host.probe.frames[$1]!.minX, $1) }
                .map { id in
                    let f = host.probe.frames[id]!
                    return "\(id)|\(Int(f.minX.rounded()))|\(Int(f.minY.rounded()))|\(Int(f.width.rounded()))"
                }
        }
        var hosts: [ControlsSurfaceHost<WorkbenchControlsSurface>] = []
        for (_, plot) in allPlots() { hosts.append(await surface(plot, width: F.representativeWidths[0])) }
        for width in F.representativeWidths {
            for h in hosts { h.resize(to: width); await Task.yield() }
            let signatures = hosts.map(signature)
            #expect(signatures[0] == signatures[1], "cartesian vs dual @\(Int(width))")
            #expect(signatures[0] == signatures[2], "cartesian vs heatmap @\(Int(width))")
            #expect(signatures[0].contains { $0.hasPrefix("controls.common.background|") })
            #expect(hosts[0].probe.roles["controls.common.transparent.checkbox"] == .label)
        }
    }

    @Test("Heatmap Plot: same capability configuration gives the same inventory; Axes/Typography follow the configuration; Z range modes only add inner rows")
    func heatmapIdentity() async {
        let afm = await surface(.heatmap(F.heatmap()), width: 364)
        let afm2 = await surface(.heatmap(F.heatmap()), width: 364)
        #expect(afm.probe.frames.keys.sorted() == afm2.probe.frames.keys.sorted())
        let rsm = await surface(.heatmap(F.heatmap(withAxes: true)), width: 364)
        let axisIDs = Set(rsm.probe.frames.keys).subtracting(afm.probe.frames.keys)
        #expect(axisIDs.contains("controls.plot.axisLabels.x") && axisIDs.contains("controls.plot.axisLabels.y"))
        #expect(axisIDs.contains("controls.plot.ticks.row"))
        #expect(Set(afm.probe.frames.keys).subtracting(rsm.probe.frames.keys).isEmpty, "the axis-free configuration is a strict subset")
        #expect(ControlsGeometry.problems(rsm.probe, width: 364).isEmpty)
        let manual = await surface(.heatmap(F.heatmap(mode: .manual)), width: 364)
        #expect(manual.probe.frames.keys.contains("controls.plot.zRange.manual"))
        #expect(ControlsGeometry.problems(manual.probe, width: 364).isEmpty)
    }

    @Test("No Specific section is rendered when a workflow supplies none")
    func noEmptySpecific() async {
        let host = await surface(.heatmap(F.heatmap()), width: 420)
        #expect(!host.probe.frames.keys.contains { $0.hasPrefix("controls.specific.") })
    }

    @Test("Specific content is laid out by the Surface: wraps, stays in bounds, order preserved")
    func specificLaidOutByShell() async throws {
        final class RedrawTrigger: ObservableObject {
            @Published var generation = 0
        }
        final class TokenSink {
            var tokens: Set<UUID> = []
            var renderedGenerations: Set<Int> = []
            func record(token: UUID, generation: Int) {
                tokens.insert(token)
                renderedGenerations.insert(generation)
            }
        }
        struct Probe: WorkbenchLeafInput {
            @ObservedObject var redraw: RedrawTrigger
            @State private var token = UUID()
            let sink: TokenSink
            var body: some View {
                let generation = redraw.generation
                let _ = sink.record(token: token, generation: generation)
                HStack { Text("φ"); TextField("0", text: .constant("")).frame(width: 64) }
            }
        }
        let sink = TokenSink()
        let redraw = RedrawTrigger()
        let content = WorkbenchSpecificContent {
            WorkbenchSpecificGroup("correction", title: "Data Correction") {
                WorkbenchSpecificRow("flags", label: "Options") {
                    WorkbenchSpecificInput.toggle("center", title: "Center", isOn: .constant(true))
                    WorkbenchSpecificInput.toggle("detrend", title: "Detrend", isOn: .constant(false))
                }
            }
            WorkbenchSpecificGroup("calibration", title: "Per-file Calibration") {
                WorkbenchSpecificRow("phi", label: "φ offset") {
                    WorkbenchSpecificInput.control("editor", Probe(redraw: redraw, sink: sink))
                }
            }
        }
        let specificHost = await surface(.heatmap(F.heatmap()), specific: content, width: F.representativeWidths[0])
        for width in F.representativeWidths {
            specificHost.resize(to: width)
            await Task.yield()
            let host = specificHost
            #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "@\(Int(width))")
            let ids = host.probe.frames.keys.filter { $0.hasPrefix("controls.specific.") }
            #expect(ids.contains("controls.specific.correction"))
            #expect(ids.contains("controls.specific.calibration"))
            let a = host.probe.frames["controls.specific.correction"]!, b = host.probe.frames["controls.specific.calibration"]!
            #expect(a.minY < b.minY || a.minX < b.minX, "declaration order is kept")
        }
        // Force the leaf to render at every breakpoint; merely resizing may not re-evaluate
        // body, and an empty token set must never count as a passing identity check.
        #expect(sink.tokens.count == 1, "the leaf must have rendered")
        let initialToken = try #require(sink.tokens.first)
        for width in [720, 300, 520, 364] as [CGFloat] {
            sink.renderedGenerations.removeAll()
            specificHost.resize(to: width)
            redraw.generation += 1
            let generation = redraw.generation
            for _ in 0..<30 where !sink.renderedGenerations.contains(generation) {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(sink.renderedGenerations.contains(generation), "the leaf must re-render at width \(width)")
            #expect(sink.tokens == Set([initialToken]), "leaf @State identity changed at width \(width)")
        }
    }

    @Test("Accessibility identifiers are stable across widths")
    func identifiersStable() async {
        for (name, plot) in allPlots() {
            let host = await surface(plot, width: 300)
            let narrow = host.probe.frames.keys.sorted()
            host.resize(to: 720)
            let wide = host.probe.frames.keys.sorted()
            #expect(narrow == wide, "\(name): ids must not depend on width")
            #expect(narrow.allSatisfy { $0.hasPrefix("controls.") })
        }
    }

    // The geometry checker must be able to fail — otherwise "no problems" proves nothing.
    @Test("Checker detects overlapping groups")
    func checkerDetectsOverlap() {
        let host = ControlsSurfaceHost(width: 400) {
            ZStack(alignment: .topLeading) {
                WorkbenchControlGroup(id: "controls.plot.alpha") { Text("alpha group content").frame(width: 200, height: 40) }
                WorkbenchControlGroup(id: "controls.plot.beta") { Text("beta group content").frame(width: 200, height: 40) }
                    .offset(x: 60, y: 10)
            }
            .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
        }
        let problems = ControlsGeometry.problems(host.probe, width: 400)
        #expect(problems.contains { $0.contains("overlaps") }, "\(problems)")
    }

    @Test("Checker detects clipping and out-of-bounds content")
    func checkerDetectsClipAndBounds() {
        let host = ControlsSurfaceHost(width: 300) {
            WorkbenchControlRow(id: "controls.plot.rigid.row", label: "Rigid") {
                Color.clear.frame(width: 400, height: 20)
            }
            .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
        }
        let problems = ControlsGeometry.problems(host.probe, width: 300)
        #expect(problems.contains { $0.contains("overflows") }, "rigid 400pt content in 300pt must be reported: \(problems)")
    }

    // MARK: Visual contract (VC-1…VC-5)

    @Test("Cartesian XY Plot is three rows at 677pt: Draw·Line·Scatter·Label(X·Y) / Range·Reset·Ticks / Font·Gap")
    func threeRowsAt677() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 677)
        let f = host.probe.frames
        func g(_ id: String) -> CGRect { f["controls.plot." + id] ?? .zero }
        let rows: [[String]] = [["curve", "axisLabels"], ["ranges", "ticks"], ["typography", "spacing"]]
        var rowY: [CGFloat] = []
        for ids in rows {
            let frames = ids.map(g)
            #expect(frames.allSatisfy { $0.width > 0 }, "every group of \(ids) is laid out: \(ids.map { g($0) })")
            // One line: the groups overlap vertically (first-text-baseline alignment may shift a few points).
            let top = frames.map(\.minY).max() ?? 0, bottom = frames.map(\.maxY).min() ?? 0
            #expect(top < bottom, "\(ids) share one line: \(frames)")
            rowY.append(frames.map(\.minY).min() ?? 0)
        }
        #expect(rowY == rowY.sorted() && Set(rowY.map { $0.rounded() }).count == 3, "three distinct rows in order: \(rowY)")
        let rightEdges = rows.map { ids in ids.map { g($0).maxX }.max() ?? 0 }
        #expect(abs(rightEdges[0] - rightEdges[1]) <= 1, "rows 1 and 2 right edges line up: \(rightEdges)")
        #expect(rightEdges[2] <= rightEdges[0] + 1, "row 3 stays inside the right edge (bounded gap with Grid removed): \(rightEdges)")
        func widths(_ kind: WorkbenchControlKind) -> [Int] { host.probe.controlFrames(kind).map { Int($0.width.rounded()) }.sorted() }
        print("[THREE-ROW-677] textFields=\(widths(.textField)) menus=\(widths(.menu)) steppers=\(widths(.stepper)) iconButtons=\(widths(.iconButton))")
        print("[THREE-ROW-677] rowY=\(rowY.map { Int($0) }) rightEdges=\(rightEdges.map { Int($0.rounded()) })")
        for id in ["curve", "axisLabels", "ranges", "ticks", "typography", "spacing"] {
            let r = g(id); print("[THREE-ROW-677] \(id) x=\(Int(r.minX)) y=\(Int(r.minY)) w=\(Int(r.width.rounded())) h=\(Int(r.height.rounded()))")
        }
        for id in ["curve.row#content", "axisLabels.x#content", "axisLabels.y#content", "spacing"] {
            let r = f["controls.plot." + id] ?? .zero; print("[THREE-ROW-677] \(id) w=\(Int(r.width.rounded()))")
        }
        print("[THREE-ROW-677] undersized=\(host.probe.undersizedControls) clips=\(host.probe.clips) problems=\(ControlsGeometry.problems(host.probe, width: 677))")
        #expect(host.probe.undersizedControls.isEmpty && host.probe.clips.isEmpty, "\(host.probe.undersizedControls) \(host.probe.clips)")
        #expect(ControlsGeometry.problems(host.probe, width: 677).isEmpty)
    }

    @Test("Common labels, checkboxes and fields use the shared label role in every Plot Mode")
    func commonUsesSharedRoles() async {
        let expected: [String: WorkbenchTextRole] = [
            "controls.common.transparent.checkbox": .label,
        ]
        for (name, plot) in allPlots() {
            let host = await surface(plot, width: 420)
            #expect(ControlsGeometry.roleProblems(host.probe, expecting: expected).isEmpty, "\(name)")
        }
    }

    @Test("Common groups share a first-text baseline when they share a line")
    func commonBaselineAligned() async {
        let host = await surface(.heatmap(F.heatmap()), width: F.representativeWidths[0])
        for width in F.representativeWidths {
            host.resize(to: width)
            await Task.yield()
            #expect(ControlsGeometry.baselineProblems(host.probe).isEmpty, "@\(Int(width)): \(ControlsGeometry.baselineProblems(host.probe))")
        }
    }

    @Test("Compound pairs stay on one line at every width; Gap wraps as a unit")
    func stackPairsStayTogether() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: F.representativeWidths[0])
        for width in F.representativeWidths {
            host.resize(to: width)
            await Task.yield()
            #expect(host.probe.splitPairs.isEmpty, "@\(Int(width)): \(host.probe.splitPairs)")
        }
    }

    @Test("Checker detects a logical pair split across lines by wrapping")
    func checkerDetectsSplitPair() {
        let host = ControlsSurfaceHost(width: 120) {
            WorkbenchControlFlow {
                Slider(value: .constant(0.5), in: 0...1).frame(width: 100).workbenchPairMember("stack")
                Text("0.5×").frame(width: 60).workbenchPairMember("stack")
            }
        }
        #expect(host.probe.splitPairs.contains { $0.contains("stack") }, "\(host.probe.splitPairs)")
    }

    @Test("Checker detects a slider squeezed below its minimum")
    func checkerDetectsShortSlider() {
        let host = ControlsSurfaceHost(width: 400) {
            Slider(value: .constant(0.5), in: 0...1).frame(width: 30).workbenchControl(.slider)
        }
        let problems = ControlsGeometry.problems(host.probe, width: 400)
        #expect(problems.contains { $0.contains("slider") }, "\(problems)")
    }

    @Test("Checker detects a Common control that bypasses the shared text role")
    func checkerDetectsRoleBypass() {
        let host = ControlsSurfaceHost(width: 400) {
            Toggle("Transparent", isOn: .constant(true)).toggleStyle(.checkbox)
        }
        let problems = ControlsGeometry.roleProblems(host.probe, expecting: ["controls.common.transparent.checkbox": .label])
        #expect(!problems.isEmpty)
    }

    @Test("Checker detects groups on one line whose baselines differ")
    func checkerDetectsBaselineMismatch() {
        let probe = WorkbenchLayoutProbe()
        probe.record(frame: CGRect(x: 0, y: 0, width: 100, height: 30), for: "controls.common.a")
        probe.record(frame: CGRect(x: 120, y: 0, width: 100, height: 30), for: "controls.common.b")
        probe.record(baselineOffset: 12, for: "controls.common.a")
        probe.record(baselineOffset: 20, for: "controls.common.b")
        #expect(!ControlsGeometry.baselineProblems(probe).isEmpty)
    }

    // MARK: Logical row layout (CS-39)

    @Test("Common is the background toggle alone in every Plot Mode, with no title controls (CS-9)")
    func commonHoldsNoTitle() async {
        for (name, plot) in allPlots() {
            let host = await surface(plot, width: F.representativeWidths[0])
            for width in F.representativeWidths {
                host.resize(to: width)
                await Task.yield()
                let f = host.probe.frames
                #expect((f["controls.common.background"]?.width ?? 0) > 0, "\(name)@\(Int(width))")
                #expect(!f.keys.contains { $0.contains("itle") && $0.hasPrefix("controls.common.") }, "\(name)@\(Int(width)): no title control")
            }
        }
    }

    // MARK: Plot Justify & flexible widths

    @Test("Plot Justify at 720: Font pickers spread across the Font group, within bounded gaps")
    func fontRowSpreads() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 720)
        let f = host.probe.frames
        let group = f["controls.plot.typography"]!, content = f["controls.plot.typography.row#content"]!
        let pickers = ["axis", "ticks", "legend", "point"].map { f["controls.plot.typography.\($0)"] }.compactMap { $0 }
        #expect(pickers.count == 4, "all four Font roles are mounted")
        let gaps = zip(pickers, pickers.dropFirst()).map { $1.minX - $0.maxX }
        let maxGap = WorkbenchControlMetrics.groupSpacing + WorkbenchControlMetrics.justifyMaxExtraGap
        #expect(gaps.allSatisfy { $0 >= WorkbenchControlMetrics.groupSpacing - 0.5 && $0 <= maxGap + 0.5 }, "gaps \(gaps)")
        #expect(gaps.contains { $0 > WorkbenchControlMetrics.groupSpacing + 1 }, "extra width is used between pickers: \(gaps)")
        #expect(pickers.last!.maxX <= content.maxX + 0.5 && group.maxX <= 720.5)
        #expect(host.probe.splitPairs.isEmpty && ControlsGeometry.problems(host.probe, width: 720).isEmpty)
    }

    @Test("X/Y label fields stay equal and nothing is undersized at every width")
    func flexibleInputsStayBounded() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 300)
        for width in [300, 420, 520, 720] as [CGFloat] {
            host.resize(to: width)
            await Task.yield()
            let f = host.probe.frames
            if let x = f["controls.plot.axisLabels.x#content"], let y = f["controls.plot.axisLabels.y#content"],
               abs(x.minY - y.minY) < 1 {
                #expect(abs(x.width - y.width) < 1.5, "X/Y label fields are equal @\(Int(width)): \(x.width) vs \(y.width)")
            }
            #expect(host.probe.undersizedControls.isEmpty, "\(host.probe.undersizedControls) @\(Int(width))")
            #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "@\(Int(width))")
        }
    }

    @Test("Plot groups sharing a line are justified: bounded gaps, no overlap, nothing past the edge")
    func plotGroupGaps() async {
        for (name, plot) in allPlots() {
            let host = await surface(plot, width: 300)
            // Cartesian XY and Heatmap lay out logical rows with the tighter in-row spacing.
            let minGap = (name == "cartesianXY" || name == "heatmap") ? WorkbenchControlMetrics.planeRowSpacing : WorkbenchControlMetrics.groupSpacing
            for width in F.representativeWidths {
                host.resize(to: width)
                await Task.yield()
                let frames = ControlsGeometry.groupIDs(host.probe).filter { $0.hasPrefix("controls.plot.") }.map { host.probe.frames[$0]! }
                // Neighbours on one line: the gap is the row spacing plus a bounded justify share.
                for a in frames {
                    let neighbours = frames.filter { $0.minX > a.minX + 1 && $0.minY < a.maxY - 1 && a.minY < $0.maxY - 1 }
                    guard let next = neighbours.min(by: { $0.minX < $1.minX }) else { continue }
                    let gap = next.minX - a.maxX
                    #expect(gap + 0.5 >= minGap, "\(name)@\(Int(width)) gap \(gap) below spacing")
                    #expect(gap <= minGap + WorkbenchControlMetrics.justifyMaxExtraGap + 0.5, "\(name)@\(Int(width)) gap \(gap) is not bounded")
                }
                #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "\(name)@\(Int(width))")
            }
        }
    }

    @Test("Resizing one host back and forth keeps frames stable and the row count monotone")
    func resizeStable() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 300)
        var previousBottom = CGFloat.infinity
        for width in stride(from: 300 as CGFloat, through: 760, by: 20) {
            host.resize(to: width)
            await Task.yield()
            let bottom = ControlsGeometry.groupIDs(host.probe).compactMap { host.probe.frames[$0]?.maxY }.max() ?? 0
            #expect(bottom <= previousBottom + 0.5, "content height must not grow when widening (\(Int(width))): \(bottom) > \(previousBottom)")
            previousBottom = bottom
            #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "@\(Int(width))")
        }
        let first = host.probe.frames.filter { !$0.key.contains("#") }
        host.resize(to: 360); host.resize(to: 760)
        let again = host.probe.frames.filter { !$0.key.contains("#") }
        for (id, frame) in first { #expect(abs(frame.minX - again[id]!.minX) < 1 && abs(frame.width - again[id]!.width) < 1, "\(id)") }
    }

    @Test("Ticks of related axes never split across lines, in every Plot Mode with axes, at every width")
    func ticksStayTogether() async {
        let plots: [(String, WorkbenchControlsPlotAdapter)] = [
            ("cartesianXY", .cartesianXY(F.cartesian())), ("dualAxis", .dualAxis(F.dualAxis())),
            ("heatmap with axes", .heatmap(F.heatmap(withAxes: true))),
        ]
        for (name, plot) in plots {
            let host = await surface(plot, width: F.representativeWidths[0])
            for width in F.representativeWidths {
                host.resize(to: width)
                await Task.yield()
                #expect(host.probe.splitPairs.isEmpty, "\(name)@\(Int(width)): \(host.probe.splitPairs)")
                #expect(host.probe.undersizedControls.isEmpty, "\(name)@\(Int(width)): \(host.probe.undersizedControls)")
                #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "\(name)@\(Int(width))")
                // The Ticks row stays inside the surface: the label moves above a strip that does not fit beside it.
                let row = host.probe.frames["controls.plot.ticks.row"]!
                let strip = host.probe.frames["controls.plot.ticks.row#content"]!
                #expect(strip.maxX <= row.maxX + 0.5, "\(name)@\(Int(width)): ticks strip overflows its row")
            }
        }
    }

    @Test("Checker detects a Ticks X/Y strip that wraps one stepper onto the next line")
    func checkerDetectsOrphanedTick() {
        let host = ControlsSurfaceHost(width: 120) {
            WorkbenchControlFlow {
                Stepper("", value: .constant(5)).frame(width: 64).workbenchPairMember("ticks")
                Stepper("", value: .constant(5)).frame(width: 64).workbenchPairMember("ticks")
            }
        }
        #expect(host.probe.splitPairs.contains { $0.contains("ticks") }, "\(host.probe.splitPairs)")
    }

    @Test("Shared Axes Label is one caption with per-axis markers glued to their fields, in every Plot Mode with axes at every width")
    func sharedLabelCaptionAndMarkers() async {
        let plots: [(String, WorkbenchControlsPlotAdapter, [String])] = [
            ("cartesianXY", .cartesianXY(F.cartesian()), ["x", "y"]),
            ("rsm", .heatmap(F.heatmap(withAxes: true)), ["x", "y"]),
            ("dualAxis", .dualAxis(F.dualAxis()), ["x", "leftY", "rightY"]),
        ]
        for (name, plot, roles) in plots {
            let host = await surface(plot, width: 300)
            for width in [300, 364, 420, 520, 667, 720] as [CGFloat] {
                host.resize(to: width)
                await Task.yield()
                let f = host.probe.frames
                let tag = "\(name)@\(Int(width))"
                // One visible "Label" caption; every axis has a marker, none repeats the word.
                let captions = host.probe.roles.keys.filter { $0.hasPrefix("controls.plot.axisLabels") && !$0.hasSuffix("#marker") }
                #expect(captions == ["controls.plot.axisLabels.row"], "\(tag): exactly one Label caption: \(captions)")
                let markers = host.probe.roles.keys.filter { $0.hasSuffix("#marker") && $0.hasPrefix("controls.plot.axisLabels.") }
                #expect(Set(markers) == Set(roles.map { "controls.plot.axisLabels.\($0)#marker" }), "\(tag): markers \(markers)")
                // Marker + field are one unit: the field sits inside its unit's frame, on one line, and units never overlap.
                var previous: CGRect?
                for role in roles {
                    guard let unit = f["controls.plot.axisLabels.\(role)"], let field = f["controls.plot.axisLabels.\(role)#content"] else {
                        Issue.record("\(tag): missing unit/field for \(role)"); continue
                    }
                    #expect(unit.insetBy(dx: -0.5, dy: -0.5).contains(field), "\(tag) \(role): field escapes its unit \(unit) \(field)")
                    #expect(field.minX > unit.minX + 4 && abs(field.midY - unit.midY) < unit.height / 2, "\(tag) \(role): marker sits beside its field")
                    #expect(field.width + 0.5 >= WorkbenchInputWidth.compact, "\(tag) \(role): field width \(field.width)")
                    if let previous { #expect(!previous.intersects(unit.insetBy(dx: 0.5, dy: 0.5)), "\(tag) \(role): units overlap") }
                    previous = unit
                }
                #expect(host.probe.splitPairs.isEmpty && host.probe.undersizedControls.isEmpty, "\(tag)")
                #expect(ControlsGeometry.problems(host.probe, width: width).isEmpty, "\(tag)")
            }
        }
    }

    @Test("Each rendered axis label field exposes its own accessibility name")
    func axisLabelFieldAccessibilityNames() async {
        let plots: [(WorkbenchControlsPlotAdapter, [String])] = [
            (.cartesianXY(F.cartesian()), ["X axis label", "Y axis label"]),
            (.heatmap(F.heatmap(withAxes: true)), ["X axis label", "Y axis label"]),
            (.dualAxis(F.dualAxis()), ["X axis label", "Left Y axis label", "Right Y axis label"]),
        ]
        for (plot, names) in plots {
            let host = await surface(plot, width: 520)
            let rendered = host.probe.accessibilityNames.filter { $0.key.hasPrefix("controls.plot.axisLabels.") }
            #expect(Set(rendered.values) == Set(names), "rendered axis field names: \(rendered)")
            #expect(rendered.count == names.count, "one distinct name per field: \(rendered)")
        }
    }

    @Test("Related axis label fields sit side by side when wide and wrap as whole fields when narrow")
    func axisLabelsWrapAsFields() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 720)
        let xRow = { host.probe.frames["controls.plot.axisLabels.x"]! }, yRow = { host.probe.frames["controls.plot.axisLabels.y"]! }
        #expect(abs(xRow().minY - yRow().minY) < 1 && xRow().maxX <= yRow().minX + 1, "wide: X label and Y label share a line")
        host.resize(to: 300)
        await Task.yield()
        // Whole units either share a line or the later one wraps below; they never overlap.
        #expect(yRow().minY >= xRow().maxY - 1 || xRow().maxX <= yRow().minX + 1, "narrow: units do not overlap")
        #expect(host.probe.frames["controls.plot.axisLabels.y#content"]!.width + 0.5 >= WorkbenchInputWidth.compact)
        #expect(ControlsGeometry.problems(host.probe, width: 300).isEmpty)
    }

    @Test("Checker detects a visible group title")
    func checkerDetectsVisibleGroupTitle() {
        let host = ControlsSurfaceHost(width: 300) {
            WorkbenchControlGroup(id: "controls.specific.fitting", title: "Fitting") { Text("body") }
        }
        #expect(host.probe.frames.keys.contains("controls.specific.fitting#title"))
    }

    @Test("Layout is deterministic: returning to a width reproduces the same frames")
    func layoutReturnsToSameFrames() async {
        let host = await surface(.cartesianXY(F.cartesian()), width: 720)
        let first = host.probe.frames.filter { !$0.key.contains("#") }
        for width in [300, 520, 364, 720] as [CGFloat] { host.resize(to: width); await Task.yield() }
        let again = host.probe.frames.filter { !$0.key.contains("#") }
        #expect(Set(first.keys) == Set(again.keys))
        for (id, frame) in first { #expect(abs(frame.width - again[id]!.width) < 1 && abs(frame.minY - again[id]!.minY) < 1, "\(id)") }
    }

    @Test("Numeric leaf controls reject non-finite input and safely format huge doubles")
    func numericInputConversionIsSafe() {
        for invalid in ["", "inf", "-inf", "nan", "1e309"] {
            #expect(WorkbenchNumericFieldText.parseFinite(invalid) == nil)
        }
        #expect(WorkbenchNumericFieldText.parseFinite(" 1e30 ") == 1e30)
        #expect(WorkbenchNumericFieldText.formatIntegerIfExact(3) == "3")
        #expect(WorkbenchNumericFieldText.formatIntegerIfExact(0.125) == "0.125")
        #expect(WorkbenchNumericFieldText.formatRoundedIfRepresentable(2.5) == "3")
        for value in [1e30, -1e30, Double.infinity, -Double.infinity, Double.nan, Double.greatestFiniteMagnitude] {
            #expect(!WorkbenchNumericFieldText.formatIntegerIfExact(value).isEmpty)
            #expect(!WorkbenchNumericFieldText.formatRoundedIfRepresentable(value).isEmpty)
        }
    }

    @Test("Plot Style popover mode omits PlotAxesControls and organizes clean functional groups")
    func popoverModeOmitsDuplicatedAxesControls() async {
        let forbiddenPrefixes = [
            "controls.plot.axisLabels",
            "controls.plot.axisUnits",
            "controls.plot.ranges",
            "controls.plot.ticks",
        ]
        func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.midY - b.midY) < max(a.height, b.height) * 0.7
        }

        // Cartesian XY (with Point Tags + Transparent + Series)
        var xyModel = F.cartesian()
        xyModel.capabilities = [.pointTags]
        let xy = ControlsSurfaceHost(width: 520) {
            CartesianXYPlotControls(model: xyModel, includeAxes: false) {
                WorkbenchCommonControls(model: F.common())
            }
        }
        await Task.yield()
        for prefix in forbiddenPrefixes {
            #expect(xy.probe.frames.keys.filter { $0.hasPrefix(prefix) }.isEmpty, "CartesianXY should omit \(prefix)")
        }
        let xyFrames = xy.probe.frames
        guard let curve = xyFrames["controls.plot.curve"],
              let typography = xyFrames["controls.plot.typography"],
              let transparent = xyFrames["controls.common.background"],
              let pointTags = xyFrames["controls.plot.pointTags"],
              let spacing = xyFrames["controls.plot.spacing"] else {
            Issue.record("CartesianXY popover groups missing: \(xyFrames.keys.sorted())")
            return
        }
        #expect(xyFrames["controls.plot.grid"] == nil, "Grid toggle UI is removed from Plot Style")
        #expect(typography.minY >= curve.maxY - 1, "Fonts row sits below Appearance")
        let xyFonts = ["axis", "ticks", "legend", "point"].compactMap { xyFrames["controls.plot.typography.\($0)"] }
        #expect(xyFonts.count == 4)
        for font in xyFonts.dropFirst() {
            #expect(sameLine(xyFonts[0], font), "All 4 Cartesian XY font menus share one row at 520pt")
        }
        #expect(transparent.minY >= typography.maxY - 1, "Canvas row sits below Fonts")
        #expect(sameLine(transparent, pointTags) && sameLine(pointTags, spacing),
                "Transparent, Point Tags, Gap share one Canvas row at 520pt")
        #expect(ControlsGeometry.problems(xy.probe, width: 520).isEmpty,
                "CartesianXY popover problems: \(ControlsGeometry.problems(xy.probe, width: 520))")

        // Also confirm fonts + canvas rows fit cleanly at minWidth 460pt.
        xy.resize(to: 460); await Task.yield()
        let xyNarrow = xy.probe.frames
        let xyNarrowFonts = ["axis", "ticks", "legend", "point"].compactMap { xyNarrow["controls.plot.typography.\($0)"] }
        if xyNarrowFonts.count == 4 {
            for font in xyNarrowFonts.dropFirst() {
                #expect(sameLine(xyNarrowFonts[0], font), "All 4 Cartesian XY font menus share one row at 460pt")
            }
        }
        #expect(ControlsGeometry.problems(xy.probe, width: 460).isEmpty,
                "CartesianXY popover problems @460: \(ControlsGeometry.problems(xy.probe, width: 460))")

        // Dual Axis
        let dual = ControlsSurfaceHost(width: 520) {
            DualAxisPlotControls(model: F.dualAxis(), includeAxes: false) {
                WorkbenchCommonControls(model: F.common())
            }
        }
        await Task.yield()
        for prefix in forbiddenPrefixes {
            #expect(dual.probe.frames.keys.filter { $0.hasPrefix(prefix) }.isEmpty, "DualAxis should omit \(prefix)")
        }
        let dualFrames = dual.probe.frames
        guard let axisColors = dualFrames["controls.plot.axisColors"],
              let dualSeries = dualFrames["controls.plot.seriesAppearance"],
              let dualTypo = dualFrames["controls.plot.typography"],
              let dualTransparent = dualFrames["controls.common.background"] else {
            Issue.record("DualAxis popover groups missing")
            return
        }
        #expect(dualSeries.minY >= axisColors.maxY - 1, "Left/Right table sits below Axis colors")
        #expect(dualTypo.minY >= dualSeries.maxY - 1, "DualAxis Fonts row sits below Appearance")
        let dualFonts = ["axis", "ticks", "legend"].compactMap { dualFrames["controls.plot.typography.\($0)"] }
        #expect(dualFonts.count == 3)
        for font in dualFonts.dropFirst() {
            #expect(sameLine(dualFonts[0], font), "All 3 DualAxis font menus share one row")
        }
        #expect(dualTransparent.minY >= dualTypo.maxY - 1, "DualAxis Canvas row sits below Fonts")
        #expect(ControlsGeometry.problems(dual.probe, width: 520).isEmpty,
                "DualAxis popover problems: \(ControlsGeometry.problems(dual.probe, width: 520))")

        // Heatmap (RSM with spatial axes)
        let rsm = ControlsSurfaceHost(width: 520) {
            HeatmapPlotControls(model: F.heatmap(mode: .auto, withAxes: true), includeAxes: false) {
                WorkbenchCommonControls(model: F.common())
            }
        }
        await Task.yield()
        for prefix in forbiddenPrefixes {
            #expect(rsm.probe.frames.keys.filter { $0.hasPrefix(prefix) }.isEmpty, "RSM should omit \(prefix)")
        }
        let rsmFrames = rsm.probe.frames
        guard let colorScale = rsmFrames["controls.plot.colorScale"],
              let interp = rsmFrames["controls.plot.interpolation"],
              let zRange = rsmFrames["controls.plot.zRange"],
              let rsmTypo = rsmFrames["controls.plot.typography"],
              let rsmTransparent = rsmFrames["controls.common.background"] else {
            Issue.record("RSM popover groups missing")
            return
        }
        #expect(sameLine(colorScale, interp), "Colorbar/Scale and Interp share row 1 in Heatmap popover")
        #expect(zRange.minY >= colorScale.maxY - 1, "Z range sits below Colorbar/Scale")
        #expect(rsmTypo.minY >= zRange.maxY - 1, "RSM Fonts row sits on its own row below Z range")
        #expect(rsmTransparent.minY >= rsmTypo.maxY - 1, "RSM Canvas row sits below Fonts")
        #expect(ControlsGeometry.problems(rsm.probe, width: 520).isEmpty,
                "RSM popover problems: \(ControlsGeometry.problems(rsm.probe, width: 520))")

        // Heatmap (AFM axis-free: no Fonts row)
        let afm = ControlsSurfaceHost(width: 520) {
            HeatmapPlotControls(model: F.heatmap(mode: .auto, withAxes: false), includeAxes: false) {
                WorkbenchCommonControls(model: F.common())
            }
        }
        await Task.yield()
        let afmFrames = afm.probe.frames
        #expect(afmFrames["controls.plot.typography"] == nil, "AFM has no Fonts row")
        if let afmZ = afmFrames["controls.plot.zRange"],
           let afmTransparent = afmFrames["controls.common.background"] {
            #expect(afmTransparent.minY >= afmZ.maxY - 1, "AFM Canvas row sits below Z range")
        } else {
            Issue.record("AFM popover groups missing")
        }
        #expect(ControlsGeometry.problems(afm.probe, width: 520).isEmpty,
                "AFM popover problems: \(ControlsGeometry.problems(afm.probe, width: 520))")
    }

    @Test("Unified axis edit sessions expose single-axis controls across all Plot Modes")
    func axisEditSessionsExposeSingleAxisControls() {
        var xyModel = F.cartesian()
        xyModel.axisUnits = [PlotAxisUnitModel(role: .x, currentUnit: "T", onCommit: { _ in nil })]
        let xyAdapter = WorkbenchControlsPlotAdapter.cartesianXY(xyModel)
        let xyX = xyAdapter.axisEditSession(for: .xAxis)
        #expect(xyX?.role == .x)
        #expect(xyX?.label != nil && xyX?.range != nil && xyX?.unit != nil && xyX?.tick != nil)
        let xyY = xyAdapter.axisEditSession(for: .yAxis)
        #expect(xyY?.role == .y)
        #expect(xyY?.label != nil && xyY?.range != nil && xyY?.unit == nil && xyY?.tick != nil)
        #expect(xyAdapter.axisEditSession(for: .leftYAxis) == nil)

        let dualAdapter = WorkbenchControlsPlotAdapter.dualAxis(F.dualAxis())
        #expect(dualAdapter.axisEditSession(for: .xAxis)?.role == .x)
        #expect(dualAdapter.axisEditSession(for: .leftYAxis)?.role == .leftY)
        #expect(dualAdapter.axisEditSession(for: .rightYAxis)?.role == .rightY)
        #expect(dualAdapter.axisEditSession(for: .yAxis) == nil)

        let rsmAdapter = WorkbenchControlsPlotAdapter.heatmap(F.heatmap(mode: .auto, withAxes: true))
        let rsmX = rsmAdapter.axisEditSession(for: .xAxis)
        #expect(rsmX?.role == .x && rsmX?.label != nil && rsmX?.tick != nil && rsmX?.range == nil)
        #expect(rsmAdapter.axisEditSession(for: .yAxis)?.role == .y)

        let afmAdapter = WorkbenchControlsPlotAdapter.heatmap(F.heatmap(mode: .auto, withAxes: false))
        #expect(afmAdapter.axisEditSession(for: .xAxis) == nil)
        #expect(afmAdapter.axisEditSession(for: .yAxis) == nil)
    }
}
