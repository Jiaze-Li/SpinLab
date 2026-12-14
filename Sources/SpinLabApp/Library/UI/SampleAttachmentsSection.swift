import AppKit
import ImageIO
import SpinLabCore
import SwiftUI
import UniformTypeIdentifiers

/// Detail-pane section (standard Library): the Sample's photos (#263). Photos are auxiliary records, not
/// Measurements. Adding keeps the original bytes; caption, Trash, restore and moving to another Sample never
/// touch them. Permanent delete is only offered for a photo already in the Trash.
@MainActor
struct SampleAttachmentsSection: View {
    @AppContext private var appState: any LibraryAppContext
    let sample: LibrarySample

    @State private var photos: [SampleAttachment] = []
    @State private var thumbnails: [String: NSImage] = [:]
    @State private var captionDrafts: [String: String] = [:]
    @State private var showsTrash = false
    @State private var isAdding = false
    @State private var errorMessage: String?
    @State private var addFailures: [String] = []
    @State private var movingPhoto: SampleAttachment?
    @State private var confirmationContext: DeletionConfirmationContext?
    @State private var reloadToken = 0

    private var actions: SampleAttachmentActions? {
        appState.v2LibraryRootURL.map { SampleAttachmentActions(libraryStore: appState.library.libraryStore, rootURL: $0) }
    }

    private var canWrite: Bool {
        appState.library.canMutateLibraryDetailSelection && !LibraryWriteLease.shared.isReadOnly && !sample.isTrashed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                Text("Photos").font(AppFontScale.groupHeader)
                Spacer()
                Toggle("Show Trash", isOn: $showsTrash)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                Button(isAdding ? "Adding…" : "Add Photos…") { choosePhotos() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canWrite || isAdding)
                    .accessibilityIdentifier("library.photos.add")
            }
            Text("Photos belong to this Sample only. They are kept exactly as chosen and are not measurement data.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            ForEach(addFailures, id: \.self) { line in
                Text("Not added: \(line)").font(.callout).foregroundStyle(.red)
            }

            if photos.isEmpty {
                Text(showsTrash ? "No photos for this sample." : "No photos yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: AppSpacing.md, alignment: .top)],
                          alignment: .leading, spacing: AppSpacing.md) {
                    ForEach(photos) { photo in
                        photoCard(photo)
                    }
                }
            }
        }
        .task(id: "\(sample.id)|\(showsTrash)|\(reloadToken)") { await load() }
        .sheet(item: $movingPhoto) { photo in
            MovePhotoSheet(photo: photo, currentSampleUID: sample.sampleUID ?? sample.id) { target in
                apply(.move(toSampleUID: target), to: photo)
            }
        }
        .sheet(item: $confirmationContext) { context in
            LibraryDeletionConfirmationSheet(context: context)
        }
    }

    private func photoCard(_ photo: SampleAttachment) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            ZStack {
                if let image = thumbnails[photo.id] {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 180, height: 135)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .opacity(photo.isTrashed ? 0.5 : 1)
            .onTapGesture(count: 2) { open(photo) }

            Text(photo.originalFilename).font(.callout).lineLimit(1).truncationMode(.middle)
            Text(Self.subtitle(photo)).font(.callout).foregroundStyle(.secondary)
            TextField("Caption", text: captionBinding(photo))
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .disabled(!canWrite || photo.isTrashed)
                .onSubmit { saveCaption(photo) }
            HStack(spacing: AppSpacing.xs) {
                Button("Open") { open(photo) }
                if photo.isTrashed {
                    Button("Restore") { apply(.restore, to: photo) }.disabled(!canWrite)
                    Button("Delete…", role: .destructive) { confirmDelete(photo) }.disabled(!canWrite)
                } else {
                    Button("Move…") { movingPhoto = photo }.disabled(!canWrite)
                    Button("Trash") { apply(.trash, to: photo) }.disabled(!canWrite)
                }
            }
            .font(.callout)
            .controlSize(.small)
        }
        .frame(width: 180, alignment: .leading)
    }

    private static func subtitle(_ photo: SampleAttachment) -> String {
        let size = ByteCountFormatter.string(fromByteCount: photo.byteSize, countStyle: .file)
        let added = String(photo.addedAt.prefix(10))
        let from = photo.origin == "phone" ? " · from phone" : ""
        return "\(size) · \(added)\(from)" + (photo.isTrashed ? " · in Trash" : "")
    }

    private func captionBinding(_ photo: SampleAttachment) -> Binding<String> {
        Binding(
            get: { captionDrafts[photo.id] ?? photo.caption ?? "" },
            set: { captionDrafts[photo.id] = $0 }
        )
    }

    // MARK: Actions

    private func load() async {
        guard let actions else { photos = []; return }
        switch actions.list(sample, includeTrashed: showsTrash) {
        case let .success(list):
            photos = list
            errorMessage = nil
        case let .failure(error):
            photos = []
            errorMessage = "Photos could not be read: \(error.localizedDescription)"
            return
        }
        captionDrafts = [:]
        var urls: [(String, URL)] = []
        for photo in photos where thumbnails[photo.id] == nil {
            switch actions.fileURL(photo.id) {
            case let .success(url): urls.append((photo.id, url))
            case let .failure(error): errorMessage = "\(photo.originalFilename): \(error.localizedDescription)"
            }
        }
        let made = await Task.detached(priority: .utility) {
            urls.compactMap { pair in Self.thumbnail(pair.1).map { (pair.0, $0) } }
        }.value
        for (id, cgImage) in made {
            thumbnails[id] = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
    }

    nonisolated private static func thumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func choosePhotos() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.jpeg, .png, .heic]
        panel.title = "Add Photos to \(sample.displayName)"
        guard let actions, panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        isAdding = true
        addFailures = []
        Task {
            addFailures = await actions.add(fileURLs: urls, to: sample)
            isAdding = false
            reloadToken += 1
        }
    }

    private func saveCaption(_ photo: SampleAttachment) {
        guard let draft = captionDrafts[photo.id], draft != (photo.caption ?? "") else { return }
        apply(.caption(draft), to: photo)
    }

    private func apply(_ change: SampleAttachmentChange, to photo: SampleAttachment) {
        guard let actions else { return }
        switch actions.apply(change, to: photo.id) {
        case .success:
            errorMessage = nil
            reloadToken += 1
        case let .failure(error):
            errorMessage = "\(photo.originalFilename): \(error.localizedDescription)"
        }
    }

    private func open(_ photo: SampleAttachment) {
        guard let actions else { return }
        switch actions.fileURL(photo.id) {
        case let .success(url): NSWorkspace.shared.open(url)
        case let .failure(error): errorMessage = "\(photo.originalFilename): \(error.localizedDescription)"
        }
    }

    private func confirmDelete(_ photo: SampleAttachment) {
        switch appState.planV2AssetDeletion(target: .attachment(photo.id)) {
        case let .failure(error):
            errorMessage = error.localizedDescription
        case let .success(plan):
            confirmationContext = DeletionConfirmationContext(
                kind: .photo(title: photo.originalFilename, plan: plan),
                onConfirm: {
                    switch appState.commitV2AssetDeletion(target: .attachment(photo.id), plan: plan, operationPrefix: "delete-photo") {
                    case .success:
                        thumbnails[photo.id] = nil
                        reloadToken += 1
                    case let .failure(error):
                        errorMessage = error.localizedDescription
                    }
                },
                onCancel: {}
            )
        }
    }
}

/// Picks the Sample a photo really belongs to, inside the same Library.
@MainActor
struct MovePhotoSheet: View {
    @AppContext private var appState: any LibraryAppContext
    @Environment(\.dismiss) private var dismiss
    let photo: SampleAttachment
    let currentSampleUID: String
    let onMove: (String) -> Void
    @State private var targetUID: String?

    /// Batches that still have a Sample to move to; an empty one would show a header with no rows.
    static func targetGroups(
        _ groups: [(batchId: String, samples: [LibrarySample])], excluding currentSampleUID: String
    ) -> [(batchId: String, samples: [LibrarySample])] {
        groups.compactMap { group in
            let samples = group.samples.filter { ($0.sampleUID ?? $0.id) != currentSampleUID }
            return samples.isEmpty ? nil : (batchId: group.batchId, samples: samples)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Text("Move Photo to Another Sample").font(AppFontScale.sectionHeader)
            Text("\(photo.originalFilename) will belong to the Sample you choose. The photo itself is not changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List(selection: $targetUID) {
                ForEach(Self.targetGroups(appState.v2ActiveSamplesByBatch, excluding: currentSampleUID), id: \.batchId) { group in
                    Section(group.batchId) {
                        ForEach(group.samples, id: \.id) { sample in
                            Text(sample.displayName).font(.callout).tag(Optional(sample.sampleUID ?? sample.id))
                        }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move") {
                    if let targetUID { onMove(targetUID) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(targetUID == nil)
            }
        }
        .padding(AppSpacing.xxl)
        .frame(minWidth: 420, idealWidth: 460)
    }
}
