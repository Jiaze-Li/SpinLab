import Foundation
import SpinLabCore

/// Strict reading of an Inbox Agent command's words (#608): every word after the command must be a known option,
/// each option at most once, and an option that takes a value must have one. Anything else is refused with the
/// usage line, so a script that passes a wrong word gets an error instead of a silent partial result. The isolated
/// launch options are read by `IsolatedLaunch` and skipped here.
struct InboxAgentArguments {
    private(set) var values: [String: String] = [:]

    static let launchOptionsWithValue: Set<String> = [IsolatedLaunch.configDirectoryArgument, IsolatedLaunch.libraryRootArgument]
    static let launchFlags: Set<String> = [IsolatedLaunch.selfTestArgument]

    /// The words after `afterIndex` (the command, or its action) in `arguments`.
    static func parse(
        _ arguments: [String], after afterIndex: Int, values allowed: Set<String>, usage: String
    ) throws -> InboxAgentArguments {
        var parsed = InboxAgentArguments()
        var index = afterIndex + 1
        func refuse(_ why: String) -> AppError { AppError.validation("\(why). Usage: \(usage)") }
        while index < arguments.count {
            let word = arguments[index]
            if launchOptionsWithValue.contains(word) { index += 2; continue }
            if launchFlags.contains(word) { index += 1; continue }
            guard allowed.contains(word) else {
                throw refuse(word.hasPrefix("-") ? "Unknown option \(word)" : "Unexpected word \(word)")
            }
            guard parsed.values[word] == nil else { throw refuse("\(word) is given more than once") }
            guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else { throw refuse("\(word) needs a value") }
            parsed.values[word] = arguments[index + 1]
            index += 2
        }
        return parsed
    }

    subscript(_ name: String) -> String? { values[name] }
}
