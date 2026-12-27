import SpinLabCore
import Testing
@testable import SpinLabApp

/// What the executable does with arguments no headless tool took (#1002).
@Suite("Launch argument gate")
struct LaunchArgumentGateTests {
    private func decide(_ arguments: String...) -> LaunchArgumentGate.Decision {
        LaunchArgumentGate.decide(arguments: ["/Applications/SpinLab.app/Contents/MacOS/SpinLab"] + arguments)
    }

    @Test("--version prints the version and never starts the app")
    func version() {
        #expect(decide("--version") == .printVersion)
        #expect(decide("-NSDocumentRevisionsDebugMode", "YES", "--version") == .printVersion)
    }

    @Test("an unknown or misspelled option is refused", arguments: ["--help", "--inbox-agnet", "--background-intake=run", "--Version", "--"])
    func unknown(option: String) {
        #expect(decide(option) == .refuse(option))
        #expect(decide("--version", option) == .refuse(option))
    }

    @Test("an ordinary launch and the arguments macOS and Xcode add start the app")
    func systemArguments() {
        #expect(decide() == .startApp)
        #expect(decide("-psn_0_12345") == .startApp)
        #expect(decide("-NSDocumentRevisionsDebugMode", "YES") == .startApp)
        #expect(decide("-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES") == .startApp)
    }

    @Test("the isolated test launch still starts, with separate and joined values")
    func isolatedLaunch() {
        #expect(decide(IsolatedLaunch.configDirectoryArgument, "/tmp/c", IsolatedLaunch.libraryRootArgument, "/tmp/l") == .startApp)
        #expect(decide(IsolatedLaunch.configDirectoryArgument + "=/tmp/c", IsolatedLaunch.libraryRootArgument + "=/tmp/l", IsolatedLaunch.selfTestArgument) == .startApp)
        #expect(decide(IsolatedLaunch.configDirectoryArgument + "x", "/tmp/c") == .refuse(IsolatedLaunch.configDirectoryArgument + "x"))
    }
}
