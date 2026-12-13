import Foundation

/// What the Library detail pane does with a Sample's photos (#263). Every write goes through
/// `SampleAttachmentService`, the one formal path that phone pickup uses too.
struct SampleAttachmentActions: Sendable {
    let service: SampleAttachmentService
    let rootURL: URL

    init(libraryStore: LibraryStore, rootURL: URL) {
        service = SampleAttachmentService(assets: LibraryAssetService(libraryStore: libraryStore))
        self.rootURL = rootURL
    }

    func list(_ sample: LibrarySample, includeTrashed: Bool) -> Result<[SampleAttachment], Error> {
        Result { try service.list(sampleUID: sample.sampleUID ?? sample.id, includeTrashed: includeTrashed, rootURL: rootURL) }
    }

    /// Adds the chosen files one by one, off the main thread. Returns one line per file that was not added.
    func add(fileURLs: [URL], to sample: LibrarySample) async -> [String] {
        let uid = sample.sampleUID ?? sample.id
        let service = service
        let rootURL = rootURL
        return await Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            for url in fileURLs {
                do {
                    let request = SampleAttachmentRequest(
                        sampleUID: uid, data: try Data(contentsOf: url), originalFilename: url.lastPathComponent,
                        caption: nil, takenAt: nil, originOperationID: nil
                    )
                    _ = try service.add(request, operationID: "attach-\(UUID().uuidString)", rootURL: rootURL)
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            return failures
        }.value
    }

    func fileURL(_ attachmentID: String) -> Result<URL, Error> {
        Result { try service.fileURL(attachmentID: attachmentID, rootURL: rootURL) }
    }

    func apply(_ change: SampleAttachmentChange, to attachmentID: String) -> Result<Void, Error> {
        Result {
            switch change {
            case let .caption(text): try service.setCaption(attachmentID: attachmentID, caption: text, rootURL: rootURL)
            case .trash: try service.trash(attachmentID: attachmentID, rootURL: rootURL)
            case .restore: try service.restore(attachmentID: attachmentID, rootURL: rootURL)
            case let .move(target): try service.move(attachmentID: attachmentID, toSampleUID: target, rootURL: rootURL)
            }
        }
    }
}
