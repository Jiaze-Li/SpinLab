import SpinLabCore

/// Reads every launch argument once, before anything runs, and decides what this launch does (#1002, #1010).
/// The app works on the real Library and can publish, so a word nobody knows must stop the launch wherever it stands.
enum LaunchArgumentGate {
    enum Decision: Equatable {
        case startApp
        case printVersion
        /// `arguments` are the program path, the tool's own flag and its words; the tool reads those strictly.
        case run(Tool, arguments: [String])
        case refuse(String)
    }

    /// What this binary does without a window.
    enum Tool: Equatable {
        case noteMigration, libraryMigration, agent, backgroundIntake

        init?(flag: String) {
            switch flag {
            case LibraryNoteMigrationRunner.flag: self = .noteMigration
            case InboxAgentCommandLine.flag: self = .agent
            case BackgroundPhoneIntake.flag: self = .backgroundIntake
            case _ where LibraryMigrationRunner.modes.contains(flag): self = .libraryMigration
            default: return nil
            }
        }

        /// Runs the tool and returns the process exit code.
        func launch(_ arguments: [String]) -> Int32 {
            switch self {
            case .noteMigration: LibraryNoteMigrationRunner.run(arguments: arguments)
            case .libraryMigration: LibraryMigrationRunner.launch(arguments: arguments)
            case .agent: InboxAgentCommandLine.launch(arguments: arguments)
            case .backgroundIntake: BackgroundPhoneIntake.launch(arguments: arguments)
            }
        }
    }

    static let versionArgument = "--version"
    /// Like the tools' exit code for a bad command.
    static let refusalExitCode: Int32 = 2
    /// What macOS and Xcode pass has a single dash; all but `-psn_…` may be followed by a value.
    private static let systemPrefixes = ["-NS", "-_NS", "-Apple", "-com.apple."]

    /// `arguments` includes the program path. The isolated launch options may stand anywhere and were read by `IsolatedLaunch`.
    static func decide(arguments: [String]) -> Decision {
        let arguments = IsolatedLaunch.withoutLaunchOptions(arguments)
        let words = Array(arguments.dropFirst())
        if words.contains(where: { Tool(flag: $0) != nil }) {
            guard let tool = Tool(flag: words[0]) else { return .refuse(words[0]) }
            return .run(tool, arguments: arguments)
        }
        var decision = Decision.startApp
        var index = 0
        while index < words.count {
            let word = words[index]
            if word == versionArgument {
                decision = .printVersion
            } else if systemPrefixes.contains(where: word.hasPrefix) {
                if index + 1 < words.count, !words[index + 1].hasPrefix("-") { index += 1 }
            } else if !word.hasPrefix("-psn_") {
                return .refuse(word)
            }
            index += 1
        }
        return decision
    }
}
