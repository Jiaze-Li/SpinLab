import Foundation

/// The only way SpinLab starts a script from its signed bundle.
///
/// A file a script leaves in the bundle breaks the app's signature, and macOS then forgets the permissions given to
/// SpinLab. Python does that by itself (`__pycache__`) whenever a script imports a neighbour, so it is switched off here,
/// for the script and everything it starts, and not in each script.
enum BundledScript {
    static var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { _, required in required }
    }

    /// A process ready to run. A caller that needs its own variables starts from `environment`.
    static func makeProcess(executable: URL, arguments: [String], environment: [String: String] = environment) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        return process
    }
}
