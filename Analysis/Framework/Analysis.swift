/// One analysis: what it asks for, what it answers and the calculation, in one value. It is all an analysis shows to the outside. The
/// list, the command line program and SpinLab work from it, so a new analysis changes none of them.
public struct Analysis: Sendable {
    /// Where the method comes from, for a paper and for anybody who doubts a result.
    public struct Method: Codable, Equatable, Sendable {
        public let formula: String
        public let paper: String
        public let doi: String

        public init(formula: String, paper: String, doi: String) { (self.formula, self.paper, self.doi) = (formula, paper, doi) }
    }

    /// What a calculation gives back.
    public struct Answer: Sendable {
        let state: String
        let score: Double?
        let summary: [String]

        /// - state: one word for how much the answer is worth; `help` explains it.
        /// - score: from 0 to 1, when the method has such a number; `help` says of what.
        /// - summary: the answer first, then what it rests on and what stays open, in sentences for the researcher.
        public init(state: String, score: Double? = nil, summary: [String]) { (self.state, self.score, self.summary) = (state, score, summary) }
    }

    /// The name of its folder in small letters.
    public internal(set) var name = ""
    public let title: String
    public let answers: String
    public let example: String
    public let columns: [AnalysisColumn]
    public let help: String
    public let methods: [Method]
    public let version: Int
    private let calculate: @Sendable (AnalysisRows) throws -> Answer

    /// - title: the name on a page.
    /// - answers: the questions it answers, in the words a researcher uses.
    /// - example: one such question.
    /// - columns: everything the calculation reads.
    /// - help: what its answer means and what it takes for granted.
    /// - version: raised with every change that can change an answer.
    /// - calculate: gets the rows that share all conditions. Throws `AnalysisRefusal` when they are not enough, and says what is missing.
    public init(
        title: String, answers: String, example: String, columns: [AnalysisColumn], help: String, methods: [Method], version: Int,
        calculate: @escaping @Sendable (AnalysisRows) throws -> Answer
    ) {
        (self.title, self.answers, self.example, self.columns) = (title, answers, example, columns)
        (self.help, self.methods, self.version, self.calculate) = (help, methods, version, calculate)
    }

    public func named(_ name: String) -> Analysis {
        var analysis = self
        analysis.name = name
        return analysis
    }

    /// The one way in, for SpinLab as for anybody: a report for each series of rows that share all conditions.
    public func run(_ table: AnalysisTable) throws -> AnalysisOutcome {
        let (series, unused) = try table.series(for: columns, asked: "\(name) takes this table:\n\(columnList)\n\n\(AnalysisTable.specification)")
        var outcome = AnalysisOutcome(reports: [], refused: [], unusedColumns: unused)
        for (rows, table) in series {
            do {
                let answer = try calculate(rows)
                guard !answer.summary.isEmpty, answer.summary.allSatisfy({ !$0.isEmpty }), answer.score.map({ (0...1).contains($0) }) != false else {
                    throw AnalysisRefusal("\(name) gave no answer in words, an empty line, or a score outside 0 to 1. That is a mistake in the analysis")
                }
                outcome.reports.append(AnalysisReport(
                    tool: name, toolVersion: version, conditions: Self.conditions(rows), state: answer.state, score: answer.score, summary: answer.summary, methods: methods, table: table
                ))
            } catch let refusal as AnalysisRefusal {
                outcome.refused.append(.init(conditions: Self.conditions(rows), reason: refusal.description, table: table))
            }
        }
        return outcome
    }

    private static func conditions(_ rows: AnalysisRows) -> [String] {
        rows.columns.filter { $0.need == .each }.compactMap { column in
            guard let value = rows.cells[column.name]?.first, !value.isEmpty else { return nil }
            let number = Double(value).map { significant($0, 6) } ?? value
            return [column.name, number, column.unit ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    /// Everything there is to know before calling it.
    public var manual: String {
        """
        \(name) (\(title)), version \(version)
        answers: \(answers)
        example: \(example)
        method:  \(methods.map { "\($0.formula); \($0.paper), doi:\($0.doi)" }.joined(separator: "\n         "))

        Columns of the table:
        \(columnList)

        \(help)
        """
    }

    private var columnList: String {
        columns.map { column in
            let need = switch column.need {
            case .required: "needed"
            case .optional: "if known"
            case .each: "if known; each value gets its own result"
            }
            return "  \(column.header) (\(need)): \(column.meaning)"
        }.joined(separator: "\n")
    }
}

/// What a table gave: a report for each series, and the series nothing could be said about.
public struct AnalysisOutcome: Codable, Equatable, Sendable {
    public struct Refused: Codable, Equatable, Sendable {
        public let conditions: [String]
        public let reason: String
        public let table: AnalysisTable
    }

    public internal(set) var reports: [AnalysisReport]
    public internal(set) var refused: [Refused]
    public let unusedColumns: [String]

    /// As a person reads it.
    public var text: String {
        let parts = reports.map(\.text) + refused.map { "没有结果：\(([$0.reason] + $0.conditions).joined(separator: "，"))" }
            + (unusedColumns.isEmpty ? [] : ["表里这些列没有用到：\(unusedColumns.joined(separator: "、"))"])
        return parts.joined(separator: "\n\n")
    }
}

/// The result of any analysis, with the rows it was made from, so that it can be calculated again.
public struct AnalysisReport: Codable, Equatable, Sendable {
    public let tool: String
    public let toolVersion: Int
    /// The conditions all rows share.
    public let conditions: [String]
    public let state: String
    /// The tool's own measure; its help says of what. Good for putting results in order; not a probability that was checked on real samples.
    public let score: Double?
    /// The answer in words, for the researcher; to be passed on as it is.
    public let summary: [String]
    public let methods: [Analysis.Method]
    public let table: AnalysisTable

    /// As a person reads it.
    public var text: String {
        ([([tool] + conditions).joined(separator: " · ")] + summary + methods.map { "方法：\($0.formula)（\($0.paper)，doi:\($0.doi)）" } + ["\(tool) 版本 \(toolVersion)"]).joined(separator: "\n")
    }
}
