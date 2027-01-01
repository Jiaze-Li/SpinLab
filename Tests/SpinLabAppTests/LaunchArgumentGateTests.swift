import SpinLabCore
import Testing
@testable import SpinLabApp

/// What the executable does with its launch arguments: one decision, before anything runs (#1002, #1010).
@Suite("Launch argument gate")
struct LaunchArgumentGateTests {
    private func decide(_ arguments: String...) -> LaunchArgumentGate.Decision {
        LaunchArgumentGate.decide(arguments: ["/Applications/SpinLab.app/Contents/MacOS/SpinLab"] + arguments)
    }

    @Test("Retired migration commands fail before startup", arguments: [
        "--migrate-d1-notes", "--migrate-v1-library", "--write-migration-tombstone", "--rollback-migration", "--switch-library-root"
    ])
    func retired(flag: String) {
        #expect(decide(flag) == .refuse(flag))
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

    @Test("a tool runs only when its flag is the first word; the isolated options may stand anywhere")
    func toolFirst() {
        let isolated = [IsolatedLaunch.configDirectoryArgument, "/tmp/c", IsolatedLaunch.libraryRootArgument + "=/tmp/l"]
        for (flag, tool) in [("--inbox-agent", LaunchArgumentGate.Tool.agent), ("--background-intake", .backgroundIntake),
                             ("--export-web-library", .webExport),
                             ("--restore-v2-backup", .backup), ("--compare-v2-backups", .backup)] {
            for words in [[flag, "run"], isolated + [flag, "run"], [flag, "run"] + isolated] {
                guard case let .run(chosen, arguments) = LaunchArgumentGate.decide(arguments: ["SpinLab"] + words) else {
                    Issue.record("not run: \(words)")
                    continue
                }
                #expect(chosen == tool && arguments == ["SpinLab", flag, "run"])
            }
        }
    }

    @Test("a word before the tool's flag stops the launch", arguments: [
        "--libary", "x", "-library", "--version", "-NSQuitAlwaysKeepsWindows",
        IsolatedLaunch.configDirectoryArgument + " /tmp/c " + IsolatedLaunch.libraryRootArgument + " /tmp/l",
        "--inbox-agent", "--background-intake",
    ])
    func wordBeforeTool(word: String) {
        for flag in ["--inbox-agent", "--background-intake", "--export-web-library", "--restore-v2-backup", "--compare-v2-backups"] where flag != word {
            let decision = decide(word, flag, "run")
            if LaunchArgumentGate.Tool(flag: word) == nil {
                #expect(decision == .refuse(word))
            } else {
                // The first tool gets the second flag as a word, and its strict reading refuses that.
                #expect(decision == .run(LaunchArgumentGate.Tool(flag: word)!, arguments: ["/Applications/SpinLab.app/Contents/MacOS/SpinLab", word, flag, "run"]))
            }
        }
    }

    @Test("a loose word, an unknown single-dash option or a repeated isolated option never opens the app")
    func neverOpensTheApp() {
        #expect(decide("new-samples", "create") == .refuse("new-samples"))
        #expect(decide("-library", "/tmp/l") == .refuse("-library"))
        #expect(decide("-NSDocumentRevisionsDebugMode", "YES", "extra") == .refuse("extra"))
        #expect(decide("") == .refuse(""))
        let config = IsolatedLaunch.configDirectoryArgument
        #expect(decide(config, "/tmp/c", config, "/tmp/d") == .refuse(config))
    }

    @Test("the background job takes exactly one word")
    func backgroundWords() {
        let command = { (words: [String]) in BackgroundPhoneIntake.command(["SpinLab", "--background-intake"] + words) }
        #expect(command(["run"]) == "run" && command(["status"]) == "status")
        for words in [[], ["runn"], ["run", "extra"], ["run", "--library", "/tmp/l"], ["status", "status"]] { #expect(command(words) == nil) }
    }
}
