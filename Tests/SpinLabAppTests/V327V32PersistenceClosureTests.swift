import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V3.2.7 Persistence Closure")
struct V327V32PersistenceClosureTests {

    // MARK: - Relative path round-trip

    @Test("relative path round-trip: absoluteURL then relativePath returns original")
    func relativePathRoundTrip() throws {
        let fixture = try Fixture327()
        defer { fixture.cleanup() }

        let relative = "samples/S1/charts/chart_abc.png"
        let absolute = try fixture.resolver.absoluteURL(for: relative)
        let back = try fixture.resolver.relativePath(for: absolute)

        #expect(back == relative)
    }

    @Test("root-escape path is rejected")
    func rootEscapePathRejected() throws {
        let fixture = try Fixture327()
        defer { fixture.cleanup() }

        #expect(throws: (any Error).self) {
            _ = try fixture.resolver.absoluteURL(for: "../escaped/path.png")
        }
    }

    @Test("absolute path in relative-path slot is rejected")
    func absolutePathInRelativeSlotRejected() throws {
        let fixture = try Fixture327()
        defer { fixture.cleanup() }

        #expect(throws: (any Error).self) {
            _ = try fixture.resolver.absoluteURL(for: "/absolute/path.png")
        }
    }

    // MARK: - End-to-end: artifact files exist on disk after persist
}
private struct Fixture327 {
    let rootURL: URL
    let resolver: LibraryPathResolver
    private let fm = FileManager.default

    init() throws {
        rootURL = fm.temporaryDirectory.appending(
            path: "spinlab-v327-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        resolver = LibraryPathResolver(libraryRootURL: rootURL)
    }

    func cleanup() { try? fm.removeItem(at: rootURL) }
}
