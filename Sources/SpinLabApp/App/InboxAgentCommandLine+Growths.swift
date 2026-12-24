import Foundation
import SpinLabCore

/// `growths check | convert` (#842): old growth conditions of a V2 Library become Growth records, from a reviewed plan.
extension InboxAgentCommandLine {
    static let growthsUsage = "--inbox-agent growths check | convert, each with --plan <plan.json> [--library <folder>] [--out <file>]"

    /// `check` only reads. `convert` takes the write lease and writes nothing unless every Batch of the plan passes.
    /// Exit code: 0 checked or converted; 1 stopped at a failed write; 3 refused or read-only; 2 for a bad command.
    static func growths(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["check", "convert"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "growths needs an action" : "Unknown growths action \(action)") + ". Usage: \(growthsUsage)")
        }
        let words = try InboxAgentArguments.parse(arguments, after: index, values: ["--plan", "--library", "--out"], usage: growthsUsage)
        guard let planPath = words["--plan"] else { throw AppError.validation("growths \(action) needs --plan <plan.json>. Usage: \(growthsUsage)") }
        let (libraryRoot, output) = try libraryAndOutput(of: "growths", words: words, environment: environment)
        let plan: GrowthConversionPlan
        do { plan = try JSONDecoder().decode(GrowthConversionPlan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath))) } catch {
            throw AppError.validation("--plan cannot be read as a \(GrowthConversionPlan.schemaName) file: \(error.localizedDescription)")
        }

        let conversion = GrowthConversion(store: LibraryStore(), rootURL: libraryRoot, rules: try GrowthRulesSource.current().get())
        if action == "convert" {
            let lease = LibraryMigrationGuard.acquire(environment.lease, rootURL: libraryRoot)
            guard lease == .writable else {
                environment.lease.release()
                throw AppError.validation("The Library cannot be written now: close SpinLab and try again. Nothing was written.")
            }
        }
        defer { if action == "convert" { environment.lease.release() } }
        let report = try conversion.run(plan, write: action == "convert")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        let exitCode: Int32 = ["checked": 0, "converted": 0, "partial": 1][report.state] ?? 3
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
