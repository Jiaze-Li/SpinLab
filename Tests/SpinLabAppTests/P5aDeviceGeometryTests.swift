import Foundation
import Testing
@testable import SpinLabApp

/// Task 11 P5a §4.5 — device keys and the Sample's device dimension table.
@Suite("Device keys and Sample device dimensions", .serialized)
struct P5aDeviceGeometryTests {
    @Test("A row needs an angle or a number and no two rows share a name")
    func validity() {
        #expect(SampleDeviceGeometry(devices: [.init(lxxUm: 1)]).problem != nil)
        #expect(SampleDeviceGeometry(devices: [.init(angleDeg: 30), .init(angleDeg: 30)]).problem != nil)
        #expect(SampleDeviceGeometry(devices: [.init(angleDeg: 30), .init(number: 2)]).problem == nil)
    }

    private func seed(_ root: URL) throws -> (LibraryStore, LibrarySample) {
        let store = LibraryStore()
        let sample = LibrarySample(
            id: "PN101-STO-001", displayName: "PN101-STO-001", batchId: "PN101", substrateRaw: "STO(001)", substrateDisplay: "STO(001)",
            substrateTokens: ["STO"], substrateTags: ["STO"], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:],
            updatedAt: Date(), sampleUID: UUID().uuidString, origin: "native"
        )
        let batch = LibraryBatch(id: "PN101", displayName: "PN101", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: [sample.id], updatedAt: Date(), origin: "native")
        try store.initializeLegacyFixture(at: root)
        try store.createDrawer(for: sample, batch: batch, rootURL: root)
        return (store, sample)
    }

    private func disk(_ store: LibraryStore, _ root: URL, _ sample: LibrarySample) -> LibrarySample? {
        store.decodeSample(from: store.sampleDirectoryURL(root, batchID: sample.batchId, sampleKey: sample.id).appending(path: "sample.json"))
    }

    @Test("The service writes only the table, checks what the user saw, refuses bad tables, and other writers keep it")
    func storage() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "p5a-geo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, sample) = try seed(root)
        let service = LibraryDeviceGeometryService(libraryStore: store)
        #expect(disk(store, root, sample)?.deviceGeometry == nil)

        let table = SampleDeviceGeometry(defaults: .init(lxxUm: 100, lxyUm: 10, thicknessNm: 5), devices: [.init(number: 2)])
        try service.set(table, expected: nil, sample: sample, rootURL: root)
        #expect(disk(store, root, sample)?.deviceGeometry == table)

        #expect(throws: LibraryDeviceGeometryError.stale) { try service.set(table, expected: nil, sample: sample, rootURL: root) }
        #expect(throws: LibraryDeviceGeometryError.self) {
            try service.set(SampleDeviceGeometry(defaults: .init(lxxUm: -1)), expected: table, sample: sample, rootURL: root)
        }
        #expect(throws: LibraryDeviceGeometryError.self) {
            try service.set(SampleDeviceGeometry(devices: [.init(lxxUm: 1)]), expected: table, sample: sample, rootURL: root)
        }

        // Other writers (Sample edit) never lose or change it.
        var edited = try #require(disk(store, root, sample))
        edited.deviceGeometry = nil
        edited.displayName = "renamed"
        try store.updateSample(edited, rootURL: root)
        #expect(disk(store, root, sample)?.deviceGeometry == table)

        // Clearing is explicit and leaves no empty object behind.
        try service.set(nil, expected: table, sample: sample, rootURL: root)
        #expect(disk(store, root, sample)?.deviceGeometry == nil)
    }
}
