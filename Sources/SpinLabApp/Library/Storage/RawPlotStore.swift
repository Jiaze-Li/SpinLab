import Foundation
import SpinLabCore

/// The one writer and reader of raw-value plots in a V2 Library: one record per Source and Sample, and its pictures.
/// Everything here can be drawn again from the stored measurements, so a record is replaced as a whole.
struct RawPlotStore {
    static let folderPath = "_spinlab/raw_plots"
    static let indexPath = folderPath + "/index"
    /// Not part of a Library backup and not a reason to publish by itself: the record next to it names every picture.
    static let imagesPath = folderPath + "/images"

    let rootURL: URL
    var lease: LibraryWriteLease = .shared
    var fileManager: FileManager = .default

    /// The stored record; nil when there is none or another version of SpinLab wrote it in another form.
    func record(sampleUID: String, sourceID: String) throws -> RawPlotRecord? {
        let url = recordURL(sampleUID, sourceID)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard try JSONDecoder().decode(Schema.self, from: data).schema == RawPlotRecord.schemaName else { return nil }
        return try JSONDecoder().decode(RawPlotRecord.self, from: data)
    }

    func hasRecord(sampleUID: String, sourceID: String) -> Bool {
        fileManager.fileExists(atPath: recordURL(sampleUID, sourceID).path)
    }

    private struct Schema: Decodable { let schema: String }

    func records() throws -> [RawPlotRecord] {
        let folder = rootURL.appending(path: Self.indexPath, directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: folder.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).flatMap { sample in
            try fileManager.contentsOfDirectory(at: sample, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { $0.pathExtension == "json" }
                .map { try JSONDecoder().decode(RawPlotRecord.self, from: Data(contentsOf: $0)) }
        }
    }

    /// Whether every picture the record names is on disk with its recorded size.
    func hasAllImages(_ record: RawPlotRecord) throws -> Bool {
        let folder = imagesURL(record.sampleUID, record.sourceID)
        for plot in record.plots {
            let path = folder.appending(path: plot.image).path
            guard fileManager.fileExists(atPath: path), try fileManager.attributesOfItem(atPath: path)[.size] as? Int == plot.bytes else { return false }
        }
        return true
    }

    /// Writes the pictures first and the record last, then removes the pictures the new record no longer names.
    func save(_ record: RawPlotRecord, images: [String: Data]) throws {
        guard lease.holdsWritableLease(for: rootURL) else {
            throw AppError.state("this SpinLab does not hold the write lease for the Library")
        }
        guard Set(images.keys) == Set(record.plots.map(\.image)) else {
            throw AppError.state("the pictures do not match the raw plot record")
        }
        let folder = imagesURL(record.sampleUID, record.sourceID)
        if !images.isEmpty { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, data) in images { try data.write(to: folder.appending(path: name), options: .atomic) }
        let url = recordURL(record.sampleUID, record.sourceID)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: url, options: .atomic)
        guard fileManager.fileExists(atPath: folder.path) else { return }
        for old in try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where images[old.lastPathComponent] == nil {
            try fileManager.removeItem(at: old)
        }
    }

    /// Removes the records, with their pictures, of Sources that no Sample of the Library has any more. Returns how many.
    func removeRecords(notIn current: Set<[String]>) throws -> Int {
        guard lease.holdsWritableLease(for: rootURL) else {
            throw AppError.state("this SpinLab does not hold the write lease for the Library")
        }
        let stale = try records().filter { !current.contains([$0.sampleUID, $0.sourceID]) }
        for record in stale {
            let folder = imagesURL(record.sampleUID, record.sourceID)
            if fileManager.fileExists(atPath: folder.path) { try fileManager.removeItem(at: folder) }
            try fileManager.removeItem(at: recordURL(record.sampleUID, record.sourceID))
        }
        return stale.count
    }

    private func recordURL(_ sampleUID: String, _ sourceID: String) -> URL {
        rootURL.appending(path: "\(Self.indexPath)/\(sampleUID)/\(sourceID).json", directoryHint: .notDirectory)
    }

    private func imagesURL(_ sampleUID: String, _ sourceID: String) -> URL {
        rootURL.appending(path: "\(Self.imagesPath)/\(sampleUID)/\(sourceID)", directoryHint: .isDirectory)
    }
}

/// The raw-value plots of one Source for one Sample, and what of it could not be drawn.
struct RawPlotRecord: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.raw-plots/v1"

    struct Input: Codable, Equatable, Sendable {
        var datasetID: String
        var revision: Int
    }

    struct Plot: Codable, Equatable, Sendable {
        var id: String
        /// File name inside the Source's picture folder.
        var image: String
        var datasetID: String?
        /// The recorded name of the drawn column, such as `2nd X`.
        var signal: String
        var harmonic: Int?
        var component: String?
        var xQuantity: String
        /// 1-based number of the stretch with unchanged conditions, and how many the table has.
        var segment: Int
        var segments: Int
        var temperatureK: Double?
        var fieldT: Double?
        var angleDeg: Double?
        var currentMA: Double?
        var points: Int
        /// Why a person should look at it before using it; empty when nothing stood out.
        var review: [String]
        var bytes: Int
        var sha256: String
    }

    var schema = RawPlotRecord.schemaName
    var sourceID: String
    var sampleUID: String
    var sampleName: String
    var fileName: String
    var workflowID: String?
    /// How the measurement is filed: `2w` or `3w` by the recorded harmonic, otherwise the workflow.
    var method: String
    var device: String?
    var temperatureK: Double?
    var inputs: [Input]
    /// Changes when the drawing rules or anything that was drawn changes.
    var fingerprint: String
    var plots: [Plot]
    var notDrawn: [String]
}
