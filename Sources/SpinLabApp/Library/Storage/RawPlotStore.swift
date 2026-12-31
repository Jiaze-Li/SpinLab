import Foundation
import SpinLabCore

/// The one writer and reader of raw-value plots in a V2 Library: one record per Source and Sample, and its pictures.
/// Everything here can be drawn again from the stored measurements, so a record is replaced as a whole.
struct RawPlotStore {
    static let folderPath = "_spinlab/raw_plots"
    static let indexPath = folderPath + "/index"
    /// Not part of a Library backup and not a reason to publish by itself: the record next to it names every picture.
    static let imagesPath = folderPath + "/images"
    /// The drawn points as numbers, one file beside each record; drawn again like the pictures.
    static let curvesPath = folderPath + "/curves"
    /// Condition groups computed by Swift (`ThreeOmegaSampleComparison.clusterByCondition`) per Sample.
    static let groupsPath = folderPath + "/groups"
    /// What the measurements give back at any time: in no backup, and no change of their own.
    static let derivedPaths = [imagesPath, curvesPath, groupsPath]

    let rootURL: URL
    var lease: LibraryWriteLease = .shared
    var fileManager: FileManager = .default

    /// The stored record; nil when there is none, another version of SpinLab wrote it in another form, or its identity disagrees with its path.
    func record(sampleUID: String, sourceID: String) throws -> RawPlotRecord? {
        let url = recordURL(sampleUID, sourceID)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard try JSONDecoder().decode(Schema.self, from: data).schema == RawPlotRecord.schemaName else { return nil }
        let decoded = try JSONDecoder().decode(RawPlotRecord.self, from: data)
        guard decoded.sampleUID == sampleUID, decoded.sourceID == sourceID else { return nil }
        return decoded
    }

    func hasRecord(sampleUID: String, sourceID: String) -> Bool {
        guard let decoded = try? record(sampleUID: sampleUID, sourceID: sourceID) else { return false }
        return (decoded.failedDatasets ?? []).isEmpty
    }

    private struct Schema: Decodable { let schema: String }

    func records() throws -> [RawPlotRecord] {
        let folder = rootURL.appending(path: Self.indexPath, directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: folder.path) else { return [] }
        let sampleEntries: [URL]
        do {
            sampleEntries = try fileManager.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )
        } catch {
            AppLogger.shared.warning(.library, "Failed to list raw plot index directory", metadata: [
                "path": folder.path,
                "reason": error.localizedDescription
            ])
            throw error
        }
        var results: [RawPlotRecord] = []
        let decoder = JSONDecoder()
        for sampleDir in sampleEntries {
            guard (try? sampleDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let expectedSampleUID = sampleDir.lastPathComponent
            let files: [URL]
            do {
                files = try fileManager.contentsOfDirectory(at: sampleDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            } catch {
                AppLogger.shared.warning(.library, "Failed to list sample raw plot index directory", metadata: [
                    "sampleUID": expectedSampleUID,
                    "reason": error.localizedDescription
                ])
                continue
            }
            for fileURL in files where fileURL.pathExtension == "json" {
                let expectedSourceID = fileURL.deletingPathExtension().lastPathComponent
                do {
                    let data = try Data(contentsOf: fileURL)
                    let header = try decoder.decode(Schema.self, from: data)
                    guard header.schema == RawPlotRecord.schemaName else {
                        AppLogger.shared.warning(.library, "Unexpected schema in raw plot record", metadata: [
                            "sampleUID": expectedSampleUID,
                            "sourceID": expectedSourceID,
                            "schema": header.schema
                        ])
                        continue
                    }
                    let decoded = try decoder.decode(RawPlotRecord.self, from: data)
                    guard decoded.sampleUID == expectedSampleUID, decoded.sourceID == expectedSourceID else {
                        AppLogger.shared.warning(.library, "Raw plot record identity disagrees with path", metadata: [
                            "expectedSampleUID": expectedSampleUID,
                            "actualSampleUID": decoded.sampleUID,
                            "expectedSourceID": expectedSourceID,
                            "actualSourceID": decoded.sourceID
                        ])
                        continue
                    }
                    results.append(decoded)
                } catch {
                    AppLogger.shared.warning(.library, "Failed to read or decode raw plot record", metadata: [
                        "sampleUID": expectedSampleUID,
                        "sourceID": expectedSourceID,
                        "reason": error.localizedDescription
                    ])
                }
            }
        }
        return results
    }

    /// Whether the curves (readable, expected schema, matching identity) and every picture the record names are on disk with the recorded
    /// digest. A record from before curves had a digest cannot be checked, so it does not count as complete.
    func hasAllFiles(_ record: RawPlotRecord) throws -> Bool {
        let curvesPath = curvesURL(record.sampleUID, record.sourceID)
        guard fileManager.fileExists(atPath: curvesPath.path) else { return false }
        do {
            let curvesData = try Data(contentsOf: curvesPath)
            guard AssetHashing.sha256Hex(curvesData) == record.curvesSHA256 else { return false }
            let curves = try JSONDecoder().decode(RawPlotCurves.self, from: curvesData)
            guard curves.schema == RawPlotCurves.schemaName,
                  curves.sampleUID == record.sampleUID,
                  curves.sourceID == record.sourceID
            else { return false }
        } catch {
            AppLogger.shared.warning(.library, "Failed to read or decode raw plot curves", metadata: [
                "sampleUID": record.sampleUID,
                "sourceID": record.sourceID,
                "reason": error.localizedDescription
            ])
            return false
        }
        let folder = imagesURL(record.sampleUID, record.sourceID)
        for plot in record.plots {
            let picture = folder.appending(path: plot.image)
            guard fileManager.fileExists(atPath: picture.path), AssetHashing.sha256Hex(try Data(contentsOf: picture)) == plot.sha256 else { return false }
        }
        return true
    }

    /// Writes the pictures and the curves first and the record last, then removes the pictures the new record no longer names.
    func save(_ record: RawPlotRecord, images: [String: Data], curves: [RawPlotCurves.Curve]) throws {
        guard lease.holdsWritableLease(for: rootURL) else {
            throw AppError.state("this SpinLab does not hold the write lease for the Library")
        }
        guard Set(images.keys) == Set(record.plots.map(\.image)) else {
            throw AppError.state("the pictures do not match the raw plot record")
        }
        let folder = imagesURL(record.sampleUID, record.sourceID)
        if !images.isEmpty { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, data) in images { try AtomicFileWriter.writeInExistingDirectory(data, to: folder.appending(path: name)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let curvesURL = curvesURL(record.sampleUID, record.sourceID)
        try fileManager.createDirectory(at: curvesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let curvesData = try encoder.encode(RawPlotCurves(sourceID: record.sourceID, sampleUID: record.sampleUID, curves: curves))
        try AtomicFileWriter.writeInExistingDirectory(curvesData, to: curvesURL)
        var record = record
        record.curvesSHA256 = AssetHashing.sha256Hex(curvesData)
        let url = recordURL(record.sampleUID, record.sourceID)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        encoder.outputFormatting.insert(.prettyPrinted)
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(record), to: url)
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
            let curves = curvesURL(record.sampleUID, record.sourceID)
            if fileManager.fileExists(atPath: curves.path) { try fileManager.removeItem(at: curves) }
            try fileManager.removeItem(at: recordURL(record.sampleUID, record.sourceID))
        }
        return stale.count
    }

    /// Removes all raw-plot caches (index, images, curves, groups) for a permanently deleted Sample.
    func removeSample(sampleUID: String) throws {
        guard SampleIdentityRule.isValidUID(sampleUID) else { throw LibraryAssetError.unsafePath(sampleUID) }
        try lease.ensureWritable(rootURL)
        let targets = [
            rootURL.appending(path: "\(Self.indexPath)/\(sampleUID)", directoryHint: .isDirectory),
            rootURL.appending(path: "\(Self.imagesPath)/\(sampleUID)", directoryHint: .isDirectory),
            rootURL.appending(path: "\(Self.curvesPath)/\(sampleUID)", directoryHint: .isDirectory),
            groupsURL(sampleUID: sampleUID),
        ]
        for target in targets where fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }
    }

    private func recordURL(_ sampleUID: String, _ sourceID: String) -> URL {
        rootURL.appending(path: "\(Self.indexPath)/\(sampleUID)/\(sourceID).json", directoryHint: .notDirectory)
    }

    private func curvesURL(_ sampleUID: String, _ sourceID: String) -> URL {
        rootURL.appending(path: "\(Self.curvesPath)/\(sampleUID)/\(sourceID).json", directoryHint: .notDirectory)
    }

    private func imagesURL(_ sampleUID: String, _ sourceID: String) -> URL {
        rootURL.appending(path: "\(Self.imagesPath)/\(sampleUID)/\(sourceID)", directoryHint: .isDirectory)
    }

    func groupsURL(sampleUID: String) -> URL {
        rootURL.appending(path: "\(Self.groupsPath)/\(sampleUID).json", directoryHint: .notDirectory)
    }

    func saveGroups(_ groups: RawPlotSampleGroups) throws {
        guard lease.holdsWritableLease(for: rootURL) else {
            throw AppError.state("this SpinLab does not hold the write lease for the Library")
        }
        let url = groupsURL(sampleUID: groups.sampleUID)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(groups), to: url)
    }

    func removeGroups(notIn liveSampleUIDs: Set<String>) throws -> Int {
        guard lease.holdsWritableLease(for: rootURL) else {
            throw AppError.state("this SpinLab does not hold the write lease for the Library")
        }
        let folder = rootURL.appending(path: Self.groupsPath, directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: folder.path) else { return 0 }
        var removed = 0
        for file in try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        where file.pathExtension == "json" {
            let uid = file.deletingPathExtension().lastPathComponent
            if !liveSampleUIDs.contains(uid) {
                try fileManager.removeItem(at: file)
                removed += 1
            }
        }
        return removed
    }
}

/// Authoritative condition groups computed by Swift (`ThreeOmegaSampleComparison.clusterByCondition`) for one Sample's raw plots.
struct RawPlotSampleGroups: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.raw-plots-groups/v1"

    struct HarmonicSummary: Codable, Equatable, Sendable {
        var harmonic: Int
        var unit: String?
        var spread: Double?
    }

    struct Group: Codable, Equatable, Sendable {
        var groupID: String
        var excitationGroupID: String
        var temperatureK: Double
        var currentMA: Double
        var frequencyHz: Double?
        var plotIDs: [String]
        var harmonics: [String: HarmonicSummary]
    }

    struct Unplaced: Codable, Equatable, Sendable {
        var plotID: String
        var reasons: [String]
    }

    var schema = RawPlotSampleGroups.schemaName
    var sampleUID: String
    var methodVersion: Int
    var sourceFingerprints: [String: String]
    var groups: [Group]
    var unplaced: [Unplaced]
}

/// The points of the plots of one record as numbers, in the order they were recorded.
struct RawPlotCurves: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.raw-plot-curves/v1"

    struct Curve: Codable, Equatable, Sendable {
        /// The plot of the record it belongs to.
        var id: String
        /// T, K, degree, mA or Hz; V or Ω. Ten significant digits.
        var x: [Double]
        var y: [Double]
        /// Precomputed MR (%) = 100 * (R(H) - R(0)) / R(0) for MR field sweeps when R(0) is finite and non-zero.
        var mr: [Double]?

        init(id: String, x: [Double], y: [Double], mr: [Double]? = nil) {
            self.id = id
            self.x = x.map(Self.tenDigits)
            self.y = y.map(Self.tenDigits)
            self.mr = mr?.map(Self.tenDigits)
        }

        private static func tenDigits(_ value: Double) -> Double { Double(String(format: "%.10g", value)) ?? value }
    }

    var schema = RawPlotCurves.schemaName
    var sourceID: String
    var sampleUID: String
    var curves: [Curve]
}

/// The raw-value plots of one Source for one Sample, and what of it could not be drawn.
struct RawPlotRecord: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.raw-plots/v1"

    struct Input: Codable, Equatable, Sendable {
        var datasetID: String
        var revision: Int
    }

    /// The size of a recorded field loop (`RawPlotLoop`).
    struct Loop: Codable, Equatable, Sendable {
        /// ΔR with its sign: half the distance of the two branches at zero field; nil with the reason in `absent`.
        var height: Double?
        /// `Ω`, or `V` when the excitation current is not known.
        var unit: String
        /// Standard deviation of one reading, in the same unit.
        var scatter: Double?
        /// Distance of the two branches divided by the scatter.
        var ratio: Double?
        /// Middle between the largest and smallest recorded value, in the unit of the curve: what centring takes away.
        var centre: Double
        /// Coercive field in Tesla from `ThreeOmegaLoopExtraction.coerciveField`; nil when unavailable.
        var hcT: Double?
        var absent: String?
    }

    /// Ordinary least-squares linear fit (`y = slope * x + intercept`) computed by SpinLab.
    struct LinearFit: Codable, Equatable, Sendable {
        var slope: Double
        var intercept: Double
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
        var frequencyHz: Double? = nil
        var points: Int
        var loop: Loop?
        /// Interpolated zero-field resistance R(0) for MR field sweeps, in Ω; nil when zero field is not crossed or R(0) == 0.
        var mrR0: Double?
        /// Ordinary least-squares line for I-V sweeps; nil when fewer than 2 finite points or zero current variance.
        var ivFit: LinearFit?
        /// Where `device`, `temperature`, `current` and `harmonic` were read: `file` (its columns), `mapping` (the confirmed
        /// layout), `fileName`, `rule` (the Rules Book, from a folder name or another spelling in the file name), `person` or `guess`. A label that is not known is not listed.
        var origins: [String: String]?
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
    /// ISO 8601, with its origin as in `Plot.origins`.
    var measuredAt: String?
    var measuredAtOrigin: String?
    var inputs: [Input]
    /// Changes when the drawing rules or anything that was drawn changes.
    var fingerprint: String
    var plots: [Plot]
    var notDrawn: [String]
    /// Dataset-level read/decode failures on a multi-Dataset Source that still drew its valid siblings.
    var failedDatasets: [String]? = nil
    /// Digest of the curves file, set by `RawPlotStore.save`; nil in a record written before it was kept.
    var curvesSHA256: String? = nil
}
