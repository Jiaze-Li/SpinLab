import Foundation
import SpinLabCore

/// The two commands that write Growth records from a plan made outside the app: `growths check | convert` (#842, old
/// growth conditions of existing Batches) and `new-samples check | create` (#894, new Batches with their Samples).
extension InboxAgentCommandLine {
    static let growthsUsage = "--inbox-agent growths check | convert, each with --plan <plan.json> [--library <folder>] (needed by convert) [--out <file>]"
    static let newSamplesUsage = "--inbox-agent new-samples check | create, each with --plan <plan.json> [--library <folder>] (needed by create) [--out <file>]"

    static func growths(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["check", "convert"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "growths needs an action" : "Unknown growths action \(action)") + ". Usage: \(growthsUsage)")
        }
        return try runPlan("growths", write: action == "convert", index, arguments, growthsUsage, environment) { (plan: GrowthConversionPlan, root, rules, write) in
            let report = try GrowthConversion(store: LibraryStore(), rootURL: root, rules: rules).run(plan, write: write)
            return (report, report.state)
        }
    }

    static func newSamples(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["check", "create"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "new-samples needs an action" : "Unknown new-samples action \(action)") + ". Usage: \(newSamplesUsage)")
        }
        return try runPlan("new-samples", write: action == "create", index, arguments, newSamplesUsage, environment) { (plan: NewSamplePlan, root, rules, write) in
            let report = try NewSampleBatches(store: LibraryStore(), rootURL: root, settings: environment.settingsStore.load(), rules: rules).run(plan, write: write)
            return (report, report.state)
        }
    }

    /// A check only reads. A write takes the write lease and writes nothing unless every Batch of the plan passes.
    /// Exit code: 0 checked or written; 1 stopped at a failed write; 3 refused; 2 for a bad command.
    private static func runPlan<Plan: Decodable, Report: Encodable>(
        _ command: String, write: Bool, _ index: Int, _ arguments: [String], _ usage: String, _ environment: Environment,
        _ body: (Plan, URL, GrowthRules, Bool) throws -> (Report, state: String)
    ) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(arguments, after: index, values: ["--plan", "--library", "--out"], usage: usage)
        guard let planPath = words["--plan"] else { throw AppError.validation("\(command) needs --plan <plan.json>. Usage: \(usage)") }
        let (libraryRoot, output) = try libraryAndOutput(of: command, words: words, writes: write, environment: environment)
        let plan: Plan
        do { plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath))) } catch {
            throw AppError.validation("--plan cannot be read as a plan of \(command): \(error.localizedDescription)")
        }
        let rules = try GrowthRulesSource.current().get()
        if write, LibraryMigrationGuard.acquire(environment.lease, rootURL: libraryRoot) != .writable {
            environment.lease.release()
            throw AppError.validation("The Library cannot be written now: close SpinLab and try again. Nothing was written.")
        }
        defer { if write { environment.lease.release() } }
        let (report, state) = try body(plan, libraryRoot, rules, write)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        let exitCode: Int32 = ["checked": 0, "converted": 0, "created": 0, "partial": 1][state] ?? 3
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
