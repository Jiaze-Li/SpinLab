import Foundation
import SpinLabCore
import SpinLabDomain

protocol LibrarySidecarWriterCapability {
    func saveSidecar(_ sidecar: SpinLabFileSidecar, at url: URL) throws
}

struct LibrarySidecarWriter: LibrarySidecarWriterCapability {
    func saveSidecar(_ sidecar: SpinLabFileSidecar, at url: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sidecar).write(to: url, options: .atomic)
    }
}
