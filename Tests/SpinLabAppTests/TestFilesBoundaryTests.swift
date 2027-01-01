import Foundation
import Testing
import TestFilesBoundary
@testable import SpinLabApp
@testable import SpinLabDomain
@testable import SpinLabCore

/// Every file a Swift test puts in the temporary folder lands in this process's private one, which is
/// deleted when the process ends. How it is deleted is tested in scripts/tests/test_test_files.py.
@Suite("Test files boundary")
struct TestFilesBoundaryTests {
    private let folder = String(cString: spinlab_test_files_folder())

    @Test("Foundation, TMPDIR and the internal files of the app all use the private folder")
    func everythingIsInside() {
        #expect(URL(filePath: folder).lastPathComponent.hasPrefix("spinlab-tests."))
        #expect(NSTemporaryDirectory() == folder + "/")
        #expect(FileManager.default.temporaryDirectory.path == folder)
        #expect(ProcessInfo.processInfo.environment["TMPDIR"] == folder + "/")
        #expect(AppInternalPaths().appSupportDirectoryURL.path.hasPrefix(folder + "/"))
    }

    @Test("the scratch suffix cannot supply a batch to an otherwise identical relay input")
    func neutralRelayAncestor() {
        let name = URL(filePath: folder).lastPathComponent
        #expect(name.dropFirst("spinlab-tests.".count).allSatisfy { $0.isLetter })
        var rules = loadSeededRulesForTest().ruleSet
        _ = rules.compile()
        let parser = FilenameRuleParser(ruleSet: rules)
        func conflicts(_ ancestor: String) -> [String] {
            let path = "/\(ancestor)/spinlab-relay/Downloads/20260101_run/PN501_001_0deg_3w_FT_5K.csv"
            return parser.parse(from: URL(filePath: path)).warnings.filter { $0.contains("conflicts with PN501") }
        }
        #expect(conflicts(name).isEmpty)
        #expect(conflicts("spinlab-tests.mX949sL4").contains { $0.contains("SL4") })
        #expect(conflicts("spinlab-tests.s3ef4pt0").contains { $0.contains("PT0") })
    }
}
