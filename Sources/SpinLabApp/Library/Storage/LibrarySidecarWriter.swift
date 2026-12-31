import Foundation
import SpinLabCore
import SpinLabDomain

protocol LibrarySidecarWriterCapability {
    func saveSidecar(_ sidecar: SpinLabFileSidecar, at url: URL) throws
}

struct LibrarySidecarWriter: LibrarySidecarWriterCapability {
    func saveSidecar(_ sidecar: SpinLabFileSidecar, at url: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(url)
        let encoder = LibraryJSON.encoder()
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(sidecar), to: url)
    }
}
