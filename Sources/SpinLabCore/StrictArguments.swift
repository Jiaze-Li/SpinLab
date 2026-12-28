import Foundation

/// Strict reading of the words of a command that runs without a window (#608, #1010): every word after the command must be a
/// known option, each at most once unless it may be repeated, and an option that takes a value must have one. Anything
/// else is refused with the usage line, so a script that passes a wrong word gets an error instead of a silent partial result.
package struct StrictArguments {
    private var values: [String: [String]] = [:]
    private var flags: Set<String> = []

    /// The words after `afterIndex` (the command, or its action) in `arguments`.
    package static func parse(
        _ arguments: [String], after afterIndex: Int, values allowed: Set<String>, flags allowedFlags: Set<String> = [],
        repeatable: Set<String> = [], usage: String
    ) throws -> StrictArguments {
        var parsed = StrictArguments()
        var index = afterIndex + 1
        func refuse(_ why: String) -> AppError { AppError.validation("\(why). Usage: \(usage)") }
        while index < arguments.count {
            let word = arguments[index]
            if allowedFlags.contains(word) {
                guard parsed.flags.insert(word).inserted else { throw refuse("\(word) is given more than once") }
                index += 1
                continue
            }
            guard allowed.contains(word) || repeatable.contains(word) else {
                throw refuse(word.hasPrefix("-") ? "Unknown option \(word)" : "Unexpected word \(word)")
            }
            guard parsed.values[word] == nil || repeatable.contains(word) else { throw refuse("\(word) is given more than once") }
            guard index + 1 < arguments.count, !arguments[index + 1].isEmpty, !arguments[index + 1].hasPrefix("--") else {
                throw refuse("\(word) needs a value")
            }
            parsed.values[word, default: []].append(arguments[index + 1])
            index += 2
        }
        return parsed
    }

    package subscript(_ name: String) -> String? { values[name]?.first }
    package func all(_ name: String) -> [String] { values[name] ?? [] }
    package func has(_ flag: String) -> Bool { flags.contains(flag) }
}
