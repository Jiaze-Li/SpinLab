import SpinLabCore

/// Decides whether launch arguments that no headless tool took may start the app (#1002).
/// The app works on the real Library and can publish, so a mistyped or unknown `--` option must never open it.
enum LaunchArgumentGate {
    enum Decision: Equatable {
        case startApp
        case printVersion
        case refuse(String)
    }

    static let versionArgument = "--version"
    /// Like the headless tools' exit code for a bad command.
    static let refusalExitCode: Int32 = 2

    private static let isolatedLaunchArguments = [
        IsolatedLaunch.configDirectoryArgument, IsolatedLaunch.libraryRootArgument, IsolatedLaunch.selfTestArgument,
    ]

    /// `arguments` includes the program path. What macOS and Xcode pass has a single dash (`-psn_…`, `-NS…`, `-Apple…`).
    static func decide(arguments: [String]) -> Decision {
        let options = arguments.dropFirst().filter { $0.hasPrefix("--") }
        let unknown = options.first { option in
            option != versionArgument && !isolatedLaunchArguments.contains { option == $0 || option.hasPrefix($0 + "=") }
        }
        if let unknown { return .refuse(unknown) }
        return options.contains(versionArgument) ? .printVersion : .startApp
    }
}
