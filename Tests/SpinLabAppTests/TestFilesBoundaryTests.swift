import Foundation
import Testing
import TestFilesBoundary
@testable import SpinLabCore

/// Every file a Swift test puts in the temporary folder lands in this process's private one, which is
/// deleted when the process ends. How it is deleted is tested in scripts/tests/test_test_files.py.
@Suite("Test files boundary")
struct TestFilesBoundaryTests {
    private let folder = String(cString: spinlab_test_files_folder())

    @Test("Foundation, TMPDIR and the internal files of the app all use the private folder")
    func everythingIsInside() throws {
        #expect(URL(filePath: folder).lastPathComponent.hasPrefix("spinlab-tests."))
        #expect(NSTemporaryDirectory() == folder + "/")
        #expect(FileManager.default.temporaryDirectory.path == folder)
        #expect(ProcessInfo.processInfo.environment["TMPDIR"] == folder + "/")
        #expect(AppInternalPaths().appSupportDirectoryURL.path.hasPrefix(folder + "/"))

        let replacement = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: URL(filePath: NSHomeDirectory()), create: true)
        #expect(replacement.path.hasPrefix(folder + "/"))
    }
}
