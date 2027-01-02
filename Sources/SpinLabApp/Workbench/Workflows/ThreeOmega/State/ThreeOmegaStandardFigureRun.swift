import Foundation
import SpinLabCore
import SpinLabDomain

/// #666 part B: reads an explicit selection of stored 3ω Datasets, draws the standard figure set
/// (`ThreeOmegaStandardFigureSet`) with the shared render pipeline and writes the figures, their curve values and the
/// report into a folder. Read-only: it writes nothing in the Library, takes no lease and reads no plot setting, so the same
/// Datasets give the same figures whoever asks. Reached as `--inbox-agent analyze figures`.
///
/// The Datasets are read exactly as `ThreeOmegaReadOnlyAnalysis` reads them (the same reader and fit), so the values of a
/// figure are the values `analyze run` reports for the same Datasets.
enum ThreeOmegaStandardFigureRun {
    typealias C = ThreeOmegaStandardFigureContract
    typealias Figures = ThreeOmegaStandardFigureSet

    static let reportFileName = "report.json"

    /// What the selection came to before anything is drawn.
    struct Loaded: Sendable {
        var inputs = C.Inputs()
        var samples: [C.SampleInfo] = []
        var reads: [Figures.DatasetRead] = []
    }

    static func load(
        selection: ThreeOmegaReadOnlyAnalysis.Selection, rootURL: URL, service: LibraryAssetService, extractions: Bool = false
    ) throws -> Loaded {
        let plan = try ThreeOmegaReadOnlyAnalysis.plan(selection: selection, rootURL: rootURL, service: service)
        var loaded = Loaded()
        var samples: [String: C.SampleInfo] = [:]
        for settled in plan.settled {
            loaded.inputs.items.append(C.InputItem(
                datasetID: settled.datasetID, sourceID: settled.sourceID, sampleUID: settled.sampleUID, status: settled.status, reasons: settled.reasons
            ))
        }
        for entry in plan.entries {
            samples[entry.sampleUID] = C.SampleInfo(
                uid: entry.sampleUID, name: entry.sampleDisplayName, batch: entry.batchID, substrate: entry.substrate,
                webSampleID: service.activeSample(entry.sampleUID, rootURL: rootURL)?.id
            )
            let read = read(entry, rootURL: rootURL, service: service, extractions: extractions)
            loaded.inputs.items.append(read.item)
            if let dataset = read.dataset { loaded.reads.append(dataset) }
        }
        loaded.inputs.items.sort { ($0.datasetID ?? "", $0.sourceID ?? "", $0.sampleUID ?? "") < ($1.datasetID ?? "", $1.sourceID ?? "", $1.sampleUID ?? "") }
        for item in loaded.inputs.items {
            switch item.status {
            case "analyzed": loaded.inputs.analyzed += 1
            case "excluded": loaded.inputs.excluded += 1
            default: loaded.inputs.failed += 1
            }
        }
        loaded.inputs.selected = loaded.inputs.items.count
        loaded.samples = samples.values.sorted { $0.uid < $1.uid }
        return loaded
    }

    /// `counting` is told after every figure how many of them are drawn.
    static func run(
        selection: ThreeOmegaReadOnlyAnalysis.Selection, request: Figures.Request, rootURL: URL, service: LibraryAssetService,
        outputFolder: URL, counting: ((Int, Int) -> Void)? = nil
    ) throws -> C.Report {
        let started = Date()
        try prepare(outputFolder)
        let loaded = try load(selection: selection, rootURL: rootURL, service: service, extractions: request.needsExtractions)
        let inputs = loaded.inputs
        var built = Figures.build(samples: loaded.samples, reads: loaded.reads, request: request)
        ThreeOmegaHarmonicReport.attach(to: &built.figures, reads: loaded.reads)
        var report = C.Report(state: "done", views: request.views.map(\.rawValue), inputs: inputs, samples: loaded.samples, figures: [], coverage: built.coverage)
        report.notes = built.notes + ["Harmonics above 3 are not part of the standard set; the window average is never drawn in place of a missing high-field extrapolation."]
        try draw(built.figures, into: outputFolder, report: &report, counting: counting)
        report.contactSheets = try writeContactSheets(built.figures, request: request, samples: loaded.samples, into: outputFolder)

        let unreadable = report.coverage.filter { ["readFailure", "ambiguous"].contains($0.state) }
        if inputs.failed > 0 || !unreadable.isEmpty {
            report.state = "partial"
        } else if report.figures.isEmpty {
            report.state = "nothingToDraw"
        }
        report.elapsedSeconds = Date().timeIntervalSince(started)
        try encode(report).write(to: outputFolder.appending(path: reportFileName, directoryHint: .notDirectory), options: .atomic)
        return report
    }

    // MARK: Reading

    /// One selected Dataset: what the figure set needs of it, and how it counts among the inputs.
    private static func read(
        _ entry: MeasurementCatalogEntry, rootURL: URL, service: LibraryAssetService, extractions: Bool
    ) -> (dataset: Figures.DatasetRead?, item: C.InputItem) {
        var item = C.InputItem(datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID, status: "excluded", reasons: [])
        guard entry.datasetFormat == MeasurementTableCodec.format else {
            item.reasons = [ThreeOmegaReadOnlyAnalysis.notATable]
            return (nil, item)
        }
        let confirmed = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
        var read = Figures.DatasetRead(
            datasetID: entry.datasetID, sampleUID: entry.sampleUID,
            device: TypedConditionAccessor.deviceName(conditions: confirmed).flatMap { SampleDeviceKey(conditionText: $0)?.canonical ?? $0 },
            temperatureK: TypedConditionAccessor.temperatureK(conditions: confirmed)
        )
        func failed(_ why: String) -> (Figures.DatasetRead?, C.InputItem) {
            read.failure = why
            item.status = "failed"
            item.reasons = [why]
            return (read, item)
        }
        let resolved: ResolvedMeasurement
        let declared: [Int]
        do {
            resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
            if resolved.isSampleTrashed {
                item.reasons = ["its Sample is in the Trash"]
                return (nil, item)
            }
            if let reason = try ThreeOmegaStandardReader.notAFieldSweep(resolved) {
                item.reasons = [reason]
                return (nil, item)
            }
            declared = try ThreeOmegaStandardReader.availableHarmonics(resolved)
            read.declaredHarmonics = declared
            read.unconfirmedHarmonics = ThreeOmegaStandardReader.unconfirmedHarmonics(resolved)
        } catch {
            if let reason = ThreeOmegaReadOnlyAnalysis.otherTypeReason(entry, error) {
                item.reasons = [reason]
                return (nil, item)
            }
            let filed = WorkbenchV2InputRegistry.registration(for: entry)
            if case .unmappedDataset? = error as? SemanticColumnLookupError {
                read.isOtherMeasurement = !ThreeOmegaReadOnlyAnalysis.isThreeOmega(entry)
            } else {
                read.isOtherMeasurement = filed != nil && !ThreeOmegaReadOnlyAnalysis.isThreeOmega(entry)
            }
            return failed(error.localizedDescription)
        }
        let fitter = ThreeOmegaFitUseCase()
        var firstFailure: Figures.Outcome?
        var reasons: [String] = []
        var analyzed = false
        for n in declared.filter({ $0 >= 2 }) {
            do {
                let reading = try ThreeOmegaStandardReader().read(resolved, harmonic: n)
                // The fit runs only when the request asks for an extraction; loops need none.
                let result = extractions ? fitter.analyse(signals: reading.signals) : nil
                let sweeps = Figures.sweeps(reading: reading, revision: entry.revision, extraction: result, fitter: fitter)
                read.device = reading.signals.device.isEmpty ? nil : reading.signals.device
                read.temperatureK = reading.signals.temperatureK
                guard let sweep = sweeps[n] else { continue }
                read.outcomes[n] = .sweep(sweep)
                if read.outcomes[1] == nil, let control = sweeps[1] { read.outcomes[1] = .sweep(control) }
                analyzed = true
            } catch {
                let outcome = failure(of: error, harmonic: n)
                read.outcomes[n] = outcome
                firstFailure = firstFailure ?? outcome
                reasons.append("\(n)ω: \(describe(outcome))")
            }
        }
        for n in Figures.standardHarmonics where read.outcomes[n] == nil {
            if !declared.contains(n) {
                read.outcomes[n] = .missingHarmonic(Figures.DatasetRead.noSignal(harmonic: n, declared: declared))
            } else if n == 1 {
                // The 1ω loop is read together with a higher harmonic of the same Dataset.
                read.outcomes[1] = firstFailure.map(prefixed) ?? .missingHarmonic(
                    "the Dataset records 1ω but no 2ω or higher voltage, and there is no approved method for 1ω alone"
                )
            }
        }
        if declared.filter({ $0 >= 2 }).isEmpty {
            reasons.append(ThreeOmegaStandardReader.noHarmonicReason(resolved))
        }
        item.reasons = reasons
        item.status = analyzed ? "analyzed" : (declared.contains { $0 >= 2 } ? "failed" : "excluded")
        return (read, item)
    }

    private static func prefixed(_ outcome: Figures.Outcome) -> Figures.Outcome {
        let note = "the 1ω loop is read with the higher harmonic of the same Dataset: "
        switch outcome {
        case let .ambiguous(why): return .ambiguous(note + why)
        case let .readFailure(why): return .readFailure(note + why)
        case let .missingHarmonic(why): return .missingHarmonic(note + why)
        case .sweep: return outcome
        }
    }

    private static func describe(_ outcome: Figures.Outcome) -> String {
        switch outcome {
        case let .ambiguous(why), let .readFailure(why), let .missingHarmonic(why): return why
        case .sweep: return ""
        }
    }

    /// An ambiguous channel is the user's to choose (#398); a missing signal is missing; anything else could not be read.
    static func failure(of error: Error, harmonic: Int) -> Figures.Outcome {
        if let read = error as? ThreeOmegaStandardReadError {
            switch read {
            case .sameHarmonicTwice: return .ambiguous(read.localizedDescription)
            case .harmonicNotAvailable: return .missingHarmonic(read.localizedDescription)
            default: return .readFailure(read.localizedDescription)
            }
        }
        if let lookup = error as? SemanticColumnLookupError {
            let why = lookup.reason
            if case .ambiguousColumn = lookup { return .ambiguous(why) }
            return .readFailure(why)
        }
        return .readFailure(error.localizedDescription)
    }

    // MARK: Drawing and writing

    private static func prepare(_ folder: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw AppError.validation("--out must be a folder, not a file") }
            let existing = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            guard existing.isEmpty else {
                throw AppError.validation("--out must be a new or empty folder: figures of an earlier run would be mixed with these")
            }
        }
        try fileManager.createDirectory(at: folder.appending(path: "figures", directoryHint: .isDirectory), withIntermediateDirectories: true)
    }

    private static func draw(_ specs: [Figures.Spec], into folder: URL, report: inout C.Report, counting: ((Int, Int) -> Void)?) throws {
        var budget = C.Budget()
        for spec in specs {
            var options = WorkbenchChartRenderer.Options()
            options.width = Figures.canvasWidth
            options.height = Figures.canvasHeight
            options.pixelScale = Figures.pixelScale
            if spec.figure.kind == "loopOverlay" {
                options.fixedXMin = spec.fieldRange.lowerBound
                options.fixedXMax = spec.fieldRange.upperBound
            }
            // No title inside the picture (the caption says what it is); the payload keeps its title for an exported picture.
            let rendered = try WorkbenchRenderPipeline.render(WorkbenchRenderPipeline.Input(payload: spec.payload, baseOptions: options, showTitle: false))
            let image = rendered.imageData
            let data = try encode(spec.data)
            try image.write(to: folder.appending(path: spec.figure.image, directoryHint: .notDirectory), options: .atomic)
            try data.write(to: folder.appending(path: spec.figure.data, directoryHint: .notDirectory), options: .atomic)
            report.figures.append(spec.figure)
            counting?(report.figures.count, specs.count)
            var part = budget.byKind[spec.figure.kind] ?? C.Budget.Part()
            part.images += 1
            part.imageBytes += image.count
            part.dataBytes += data.count
            budget.byKind[spec.figure.kind] = part
            budget.actual.images += 1
            budget.actual.imageBytes += image.count
            budget.actual.dataBytes += data.count
        }
        budget.projected = projection(budget, views: report.views.count)
        report.budget = budget
    }

    /// 20 Samples × 3 temperatures × 3 harmonics, every view, plus R_AHE(T) and Hc(T) for each Sample and
    /// harmonic, at the average size this run's figures of each kind had (the loop average stands in for a kind not drawn).
    static func projection(_ budget: C.Budget, views: Int) -> C.Projection {
        func average(_ kinds: [String]) -> Double? {
            let parts = kinds.compactMap { budget.byKind[$0] }
            let images = parts.reduce(0) { $0 + $1.images }
            guard images > 0 else { return nil }
            return Double(parts.reduce(0) { $0 + $1.imageBytes + $1.dataBytes }) / Double(images)
        }
        let loop = average(["loopOverlay"]) ?? average(["raheVsT", "hcVsT"]) ?? 0
        let curve = average(["raheVsT", "hcVsT"]) ?? loop
        var projection = C.Projection()
        projection.loopFigures = 20 * 3 * 3 * views
        projection.versusTemperatureFigures = 20 * 3 * 2
        projection.images = projection.loopFigures + projection.versusTemperatureFigures
        projection.bytes = Int((Double(projection.loopFigures) * loop + Double(projection.versusTemperatureFigures) * curve).rounded())
        return projection
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// The words of `--views`: some of raw, processed, fit; processed alone when absent. Nothing else is accepted.
    static func parseViews(_ text: String?) throws -> [Figures.View] {
        guard let text else { return [.processed] }
        let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let views = try words.map { word -> Figures.View in
            guard let view = Figures.View(rawValue: word) else { throw AppError.validation("Unknown view \(word); use raw, processed or fit") }
            return view
        }
        guard !views.isEmpty else { throw AppError.validation("--views needs at least one of raw, processed, fit") }
        return Figures.View.allCases.filter(views.contains)
    }

    /// What the command asks for: `--views` (processed loops by default), `--with rahe-hc` for R_AHE(T) and Hc(T), and
    /// `--offset gap` for loops offset vertically (the default overlays them where they were recorded).
    static func parseRequest(views: String?, with: String?, offset: String?) throws -> Figures.Request {
        var request = Figures.Request(views: try parseViews(views))
        switch with {
        case nil: break
        case "rahe-hc": request.versusTemperature = true
        default: throw AppError.validation("--with takes rahe-hc (R_AHE(T) and Hc(T) by HFE); loops need nothing else")
        }
        switch offset {
        case nil, "none": break
        case "gap": request.offsetGapFraction = 0.15
        default: throw AppError.validation("--offset takes none or gap")
        }
        return request
    }

    // MARK: Contact sheet

    /// One picture of the batch: the first view asked for of every loop figure, captioned with Sample, temperature, harmonic and devices.
    private static func writeContactSheets(
        _ specs: [Figures.Spec], request: Figures.Request, samples: [C.SampleInfo], into folder: URL
    ) throws -> [String] {
        let names = Dictionary(samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        let view = request.views.first ?? .processed
        var tiles: [ThreeOmegaContactSheet.Tile] = []
        for spec in specs where spec.figure.kind == "loopOverlay" && spec.figure.view == view.rawValue {
            guard let png = try? Data(contentsOf: folder.appending(path: spec.figure.image, directoryHint: .notDirectory)) else { continue }
            let devices = (spec.figure.devices ?? []).map(Figures.deviceLabel).joined(separator: " ")
            tiles.append(.init(png: png, caption: "\(names[spec.figure.sampleUID ?? ""] ?? spec.figure.sampleUID) \(spec.figure.harmonic)ω \(Figures.temperatureText(spec.figure.temperatureK ?? 0)) \(devices)"))
        }
        var written: [String] = []
        for (index, page) in ThreeOmegaContactSheet.pages(tiles).enumerated() {
            let name = index == 0 ? "contact-sheet.png" : "contact-sheet-\(index + 1).png"
            try page.write(to: folder.appending(path: name, directoryHint: .notDirectory), options: .atomic)
            written.append(name)
        }
        return written
    }

    /// What the command prints: the state, where the report and contact sheet are, the counts and the reasons grouped by state, not
    /// every figure or row.
    struct Summary: Codable, Sendable {
        struct Reason: Codable, Sendable {
            var state: String
            var count: Int
            /// The reason of the first such row, shortened.
            var example: String
            var samples: [String]
        }

        var schema = ThreeOmegaStandardFigureContract.schemaName
        var state: String
        var report: String
        var contactSheets: [String]
        /// The counts only; the inputs that were not analysed are grouped in `unusedInputs`, each one is in the report.
        var inputs: C.Inputs
        var unusedInputs: [UnusedGroup]
        /// Groups left out of `unusedInputs` to keep the summary short.
        var moreUnusedGroups: Int
        var figures: Int
        var coverageByState: [String: Int]
        var notDrawn: [Reason]
        var budget: C.Budget
    }

    /// Inputs that were not analysed and had the same reason, counted: one line per reason, not one per input.
    struct UnusedGroup: Codable, Sendable {
        var status: String
        var reason: String
        var count: Int
        /// The first few Dataset IDs of the group.
        var examples: [String]
    }

    static let summaryGroupLimit = 12

    static func unusedGroups(_ items: [C.InputItem]) -> (shown: [UnusedGroup], more: Int) {
        var order: [String] = []
        var groups: [String: UnusedGroup] = [:]
        for item in items where item.status != "analyzed" {
            let reason = String(item.reasons.joined(separator: "; ").prefix(240))
            let key = item.status + "\u{1f}" + reason
            if groups[key] == nil {
                order.append(key)
                groups[key] = UnusedGroup(status: item.status, reason: reason, count: 0, examples: [])
            }
            groups[key]?.count += 1
            if (groups[key]?.examples.count ?? 0) < 3, let id = item.datasetID ?? item.sourceID { groups[key]?.examples.append(id) }
        }
        let sorted = order.compactMap { groups[$0] }.sorted { ($1.count, $0.reason) < ($0.count, $1.reason) }
        return (Array(sorted.prefix(summaryGroupLimit)), max(0, sorted.count - summaryGroupLimit))
    }

    static func summary(_ report: C.Report, folder: URL) -> Summary {
        var states: [String: Int] = [:]
        for row in report.coverage { states[row.state, default: 0] += 1 }
        var inputs = report.inputs
        let unused = unusedGroups(inputs.items)
        inputs.items = []
        let names = Dictionary(report.samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        var reasons: [Summary.Reason] = []
        for state in states.keys.sorted() where state != "drawn" {
            let rows = report.coverage.filter { $0.state == state }
            let samples = Array(Set(rows.map { names[$0.sampleUID] ?? $0.sampleUID })).sorted()
            reasons.append(.init(state: state, count: rows.count, example: String((rows.first?.reason ?? "").prefix(240)), samples: Array(samples.prefix(5))))
        }
        var budget = report.budget
        budget.byKind = [:]
        return Summary(
            state: report.state, report: folder.appending(path: reportFileName).path,
            contactSheets: report.contactSheets.map { folder.appending(path: $0).path }, inputs: inputs,
            unusedInputs: unused.shown, moreUnusedGroups: unused.more, figures: report.figures.count,
            coverageByState: states, notDrawn: reasons, budget: budget
        )
    }

    static func encodeSummary(_ summary: Summary) throws -> String { String(decoding: try encode(summary), as: UTF8.self) }
}
