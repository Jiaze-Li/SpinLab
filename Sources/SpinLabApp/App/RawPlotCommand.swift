import Foundation
import SpinLabCore

/// `--inbox-agent raw-plots draw | list | table | mr-stack`: the raw-value plots of a V2 Library.
enum RawPlotCommand {
    static let usage = "--inbox-agent raw-plots draw --all | --sample <uid,…> | --source <id,…> | list | table [--sample <uid,…>] | mr-stack --sample <uid> --out <folder> [--device <name>], each with [--library <folder>] (needed by draw) [--out <file>]"

    /// `draw` takes the Library's write lease and writes only the plots; `list` (every record),
    /// `table` (the loops with ΔR, as CSV), and `mr-stack` (combined MR (%) stack PNG + PDF) only read. Exit code: 0 done, 1 when a
    /// stored file is damaged or could not be read or a selected ID names nothing, 3 when nothing was selected or the Library cannot be written now.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["draw", "list", "table", "mr-stack"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "raw-plots needs an action" : "Unknown raw-plots action \(action)") + ". Usage: \(usage)")
        }
        let options: Set<String>
        switch action {
        case "draw": options = ["--sample", "--source", "--library", "--out"]
        case "mr-stack": options = ["--sample", "--device", "--library", "--out"]
        default: options = ["--sample", "--library", "--out"]
        }
        let words = try StrictArguments.parse(arguments, after: index, values: options, flags: action == "draw" ? ["--all"] : [], usage: usage)
        let all = words.has("--all")
        func identifiers(_ name: String) -> Set<String>? {
            words[name].map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
        }
        let selection = RawPlotRun.Selection(sampleUIDs: identifiers("--sample"), sourceIDs: identifiers("--source"))
        let isLimited = selection.sampleUIDs != nil || selection.sourceIDs != nil
        if action == "draw", all == isLimited {
            throw AppError.validation("raw-plots draw needs either --all or --sample / --source. Usage: \(usage)")
        }
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "raw-plots", words: words, writes: action == "draw", environment: environment)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if action == "mr-stack" {
            guard let sampleUID = selection.sampleUIDs?.first, selection.sampleUIDs?.count == 1 else {
                throw AppError.validation("raw-plots mr-stack needs exactly one --sample <uid>. Usage: \(usage)")
            }
            guard let outputFolder = output else {
                throw AppError.validation("raw-plots mr-stack needs --out <folder>. Usage: \(usage)")
            }
            return try runMRStack(
                sampleUID: sampleUID,
                deviceFilter: words["--device"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                libraryRoot: libraryRoot,
                outputFolder: outputFolder,
                encoder: encoder
            )
        }
        let data: Data
        var exitCode: Int32 = 0
        if action != "draw" {
            let records = try RawPlotStore(rootURL: libraryRoot).records().filter { selection.includes(sampleUID: $0.sampleUID, sourceID: $0.sourceID) }
                .sorted { ($0.sampleName, $0.fileName, $0.sourceID) < ($1.sampleName, $1.fileName, $1.sourceID) }
            data = action == "table" ? Data(RawPlotNumberTable.csv(records).utf8) : try encoder.encode(records)
        } else {
            try InboxAgentCommandLine.removeEarlierResult(at: output)
            let report = try draw(selection, libraryRoot: libraryRoot, lease: environment.lease)
            exitCode = ["done": 0, "partial": 1][report.state] ?? 3
            data = try encoder.encode(report)
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    private struct MRStackReport: Codable {
        var sampleUID: String
        var device: String
        var sweeps: Int
        var usedPercent: Bool
        var warnings: [String]
        var png: String
        var pdf: String
    }

    private static func runMRStack(
        sampleUID: String,
        deviceFilter: String?,
        libraryRoot: URL,
        outputFolder: URL,
        encoder: JSONEncoder
    ) throws -> (output: String?, exitCode: Int32) {
        let store = RawPlotStore(rootURL: libraryRoot)
        let records = try store.records().filter {
            $0.sampleUID == sampleUID && ($0.workflowID?.uppercased() == "MR" || $0.method.uppercased() == "MR")
        }
        var sweepsByDevice: [String: [MRPlotComputation.MRSweep]] = [:]
        var sampleName = sampleUID
        for record in records {
            if !record.sampleName.isEmpty { sampleName = record.sampleName }
            let device = record.device ?? "unknown"
            if let deviceFilter, !deviceFilter.isEmpty, device != deviceFilter { continue }
            guard let curves = try store.curves(sampleUID: record.sampleUID, sourceID: record.sourceID) else { continue }
            let curveByID = Dictionary(uniqueKeysWithValues: curves.curves.map { ($0.id, $0) })
            for plot in record.plots where plot.xQuantity == "field" {
                guard let tempK = plot.temperatureK, let curve = curveByID[plot.id], !curve.x.isEmpty, curve.x.count == curve.y.count else { continue }
                sweepsByDevice[device, default: []].append(
                    MRPlotComputation.MRSweep(temperatureK: tempK, fieldT: curve.x, resistanceOhm: curve.y, device: device)
                )
            }
        }
        guard !sweepsByDevice.isEmpty else {
            return (String(decoding: try encoder.encode([MRStackReport]()), as: UTF8.self), 3)
        }
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        var reports: [MRStackReport] = []
        for device in sweepsByDevice.keys.sorted() {
            let sweeps = sweepsByDevice[device] ?? []
            let settings = MRPlotComputation.Settings(device: device, sampleName: sampleName)
            guard let data = MRPlotComputation.plotData(sweeps: sweeps, settings: settings),
                  let rendered = try MRPlotComputation.render(sweeps: sweeps, settings: settings) else { continue }
            let safeDevice = device.replacingOccurrences(of: "/", with: "_")
            let pngName = "\(safeDevice)_mr_stack.png"
            let pdfName = "\(safeDevice)_mr_stack.pdf"
            try rendered.imageData.write(to: outputFolder.appending(path: pngName), options: .atomic)
            try rendered.pdfData.write(to: outputFolder.appending(path: pdfName), options: .atomic)
            reports.append(MRStackReport(
                sampleUID: sampleUID, device: device, sweeps: sweeps.count,
                usedPercent: data.usedPercent, warnings: data.warnings, png: pngName, pdf: pdfName
            ))
        }
        return (String(decoding: try encoder.encode(reports), as: UTF8.self), reports.isEmpty ? 3 : 0)
    }

    static func draw(_ selection: RawPlotRun.Selection, libraryRoot: URL, lease: LibraryWriteLease, holder: LibraryWriteLease.Holder = .app) throws -> RawPlotRun.Report {
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            return .init(state: "refused", detail: "Only a SpinLab V2 Library can keep raw plots.")
        }
        let borrowed = lease.holdsWritableLease(for: libraryRoot)
        if borrowed, let reason = LibraryOpenGuard.blockReason(rootURL: libraryRoot) {
            return .init(state: "readOnly", detail: reason)
        }
        let state = borrowed ? lease.state : LibraryOpenGuard.acquire(lease, rootURL: libraryRoot, as: holder)
        defer { if !borrowed { lease.release() } }
        guard case .writable = state else {
            guard case let .readOnly(reason) = state else { return .init(state: "readOnly", detail: "The Library could not be opened for writing.") }
            return .init(state: "readOnly", detail: "\(reason). Close SpinLab, or open another Library in it, then run again.")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        service.writeLease = lease
        return try RawPlotRun.run(selection: selection, rootURL: libraryRoot, service: service, lease: lease)
    }
}
