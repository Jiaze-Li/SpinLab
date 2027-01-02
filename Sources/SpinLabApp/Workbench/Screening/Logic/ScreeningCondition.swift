import Foundation

/// Why a question cannot be asked, in words that say what to do about it.
struct ScreeningRefusal: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

/// One kind of condition a screening can ask, such as `varies(3w)`. To add one: a type that conforms to this, in a file of its
/// own, and its name in `ScreeningConditions.all`. The engine, the command and the report stay as they are.
protocol ScreeningCondition: Sendable {
    /// The words it answers to in `--where`, each with one line on what it means, as shown to the caller.
    static var forms: [(name: String, usage: String)] { get }
    /// Refuses (`ScreeningRefusal`) an argument it does not understand.
    init(name: String, arguments: [String]) throws
    /// The condition with every setting it uses, as it can be written in `--where`.
    var text: String { get }
    /// `sample` is every group of the same Sample, for what one group alone cannot show.
    func judge(_ group: ScreeningGroup, of sample: [ScreeningGroup]) -> ScreeningFinding
    /// The score of a Sample from its judged groups, for a condition that gives one. `tested` are those that count for the answer.
    func score(_ groups: [ScreeningSampleResult.Group], tested: [ScreeningSampleResult.Group]) -> ScreeningScore?
}

extension ScreeningCondition {
    func score(_: [ScreeningSampleResult.Group], tested _: [ScreeningSampleResult.Group]) -> ScreeningScore? { nil }
}

enum ScreeningConditions {
    /// Every condition there is.
    static var all: [any ScreeningCondition.Type] { [AngleDependenceCondition.self, ValueLimitCondition.self, HigherOnlyCondition.self, ScoreHigherCondition.self] }

    static func usage(_ kinds: [any ScreeningCondition.Type] = all) -> String {
        kinds.flatMap { $0.forms.map(\.usage) }.joined(separator: "; ")
    }

    /// `1w`, `2w` or `3w` (also `1ω`).
    static func harmonic(_ word: String?, in condition: String) throws -> Int {
        guard let word, let last = word.last, "wω".contains(last), let n = Int(word.dropLast()), (1...3).contains(n) else {
            throw ScreeningRefusal("\(condition) needs a harmonic first: 1w, 2w or 3w")
        }
        return n
    }

    /// Takes `HFE` or `WA` out of the arguments; HFE, the primary extraction, when none is named.
    static func method(from arguments: inout [String]) -> String {
        guard let at = arguments.firstIndex(where: { ["hfe", "wa"].contains($0.lowercased()) }) else { return "HFE" }
        return arguments.remove(at: at).uppercased()
    }

    static func number(_ value: Double) -> String { String(format: "%.3g", value) }
}

/// Conditions joined by `and`, `or`, `not` and parentheses, for example `flat(1w) and (varies(2w) or varies(3w))`.
indirect enum ScreeningQuestion: Sendable {
    case condition(any ScreeningCondition)
    case all([ScreeningQuestion])
    case any([ScreeningQuestion])
    case not(ScreeningQuestion)

    /// Every condition asked, in the order of the question.
    private var asked: [any ScreeningCondition] {
        switch self {
        case let .condition(condition): [condition]
        case let .not(question): question.asked
        case let .all(questions), let .any(questions): questions.flatMap(\.asked)
        }
    }

    /// Every condition asked, with the settings it uses.
    var conditions: [String] { asked.map(\.text) }

    /// The score of the first condition that gives one.
    func score(_ groups: [ScreeningSampleResult.Group], tested: [ScreeningSampleResult.Group]) -> ScreeningScore? {
        asked.lazy.compactMap { $0.score(groups, tested: tested) }.first
    }

    /// Three-valued: an answer that hangs on a condition that cannot be judged cannot be judged either.
    func judge(_ group: ScreeningGroup, of sample: [ScreeningGroup]) -> (verdict: ScreeningVerdict, findings: [ScreeningFinding]) {
        switch self {
        case let .condition(condition):
            let finding = condition.judge(group, of: sample)
            return (finding.verdict, [finding])
        case let .not(question):
            let inner = question.judge(group, of: sample)
            return (inner.verdict == .yes ? .no : inner.verdict == .no ? .yes : .cannotJudge, inner.findings)
        case let .all(questions):
            return Self.join(questions.map { $0.judge(group, of: sample) }, decidedBy: .no, otherwise: .yes)
        case let .any(questions):
            return Self.join(questions.map { $0.judge(group, of: sample) }, decidedBy: .yes, otherwise: .no)
        }
    }

    private static func join(
        _ parts: [(verdict: ScreeningVerdict, findings: [ScreeningFinding])], decidedBy: ScreeningVerdict, otherwise: ScreeningVerdict
    ) -> (verdict: ScreeningVerdict, findings: [ScreeningFinding]) {
        let verdict = parts.contains { $0.verdict == decidedBy } ? decidedBy
            : parts.contains { $0.verdict == .cannotJudge } ? .cannotJudge : otherwise
        return (verdict, parts.flatMap(\.findings))
    }

    static func parse(_ text: String, kinds: [any ScreeningCondition.Type] = ScreeningConditions.all) throws -> ScreeningQuestion {
        var reader = Reader(words: Reader.split(text), kinds: kinds)
        let question = try reader.anyOf()
        guard reader.words.isEmpty else { throw reader.refuse("\"\(reader.words[0])\" is not expected there") }
        return question
    }

    private struct Reader {
        var words: [String]
        let kinds: [any ScreeningCondition.Type]

        /// Parentheses and commas stand alone; everything else is a word.
        static func split(_ text: String) -> [String] {
            var words = [""]
            for character in text {
                if "(),".contains(character) { words += [String(character), ""] }
                else if character.isWhitespace { words.append("") }
                else { words[words.count - 1].append(character) }
            }
            return words.filter { !$0.isEmpty }
        }

        func refuse(_ why: String) -> ScreeningRefusal {
            ScreeningRefusal("--where: \(why). Conditions: \(ScreeningConditions.usage(kinds)). Join them with and, or, not and parentheses")
        }

        /// Takes the next word when it is this one.
        mutating func take(_ word: String) -> Bool {
            guard words.first?.lowercased() == word else { return false }
            words.removeFirst()
            return true
        }

        mutating func anyOf() throws -> ScreeningQuestion {
            var parts = [try allOf()]
            while take("or") { parts.append(try allOf()) }
            return parts.count == 1 ? parts[0] : .any(parts)
        }

        mutating func allOf() throws -> ScreeningQuestion {
            var parts = [try one()]
            while take("and") { parts.append(try one()) }
            return parts.count == 1 ? parts[0] : .all(parts)
        }

        mutating func one() throws -> ScreeningQuestion {
            if take("not") { return .not(try one()) }
            if take("(") {
                let inner = try anyOf()
                guard take(")") else { throw refuse("a parenthesis is not closed") }
                return inner
            }
            guard let name = words.first?.lowercased() else { throw refuse("a condition is missing") }
            guard let kind = kinds.first(where: { $0.forms.contains { $0.name == name } }) else {
                throw refuse("there is no condition \"\(name)\"")
            }
            words.removeFirst()
            guard take("("), let end = words.firstIndex(of: ")") else { throw refuse("\(name) needs its arguments in parentheses") }
            let arguments = words[..<end].split(separator: ",", omittingEmptySubsequences: false).map { $0.joined(separator: " ") }
            words.removeFirst(end + 1)
            guard !arguments.contains("") else { throw refuse("\(name) has an empty argument") }
            return .condition(try kind.init(name: name, arguments: arguments))
        }
    }
}
