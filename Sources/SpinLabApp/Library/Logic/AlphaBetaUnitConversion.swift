import Foundation
import SpinLabCore

/// One-time conversion of the 3ω α/β a V1 Library saved with the plot multiplier (#405) to the
/// physical value in the recorded unit (α ÷ 1e9, β ÷ 1e2).
///
/// Nothing is divided twice: each converted record is marked `valueIsPhysical` in the same atomic
/// write as its new value; after that write its ID is added to a list of converted records, which
/// still protects it if a rewrite drops the mark; and once every file is done a completion file stops
/// any later run.
/// Each file is copied byte for byte under `_spinlab/backups/` before it is rewritten.
struct AlphaBetaUnitConversion {
    static let completionRelativePath = "_spinlab/migrations/alpha_beta_physical_units.json"
    static let convertedRecordsRelativePath = "_spinlab/migrations/alpha_beta_converted_record_ids.json"
    static let backupsRelativePath = "_spinlab/backups"

    let rootURL: URL
    var writer: AtomicFileWritingCapability = AtomicFileWriter()
    var now = Date()

    /// Throws when any measurement file could not be converted; the others are still converted and
    /// the next open retries the rest.
    func runIfNeeded() throws {
        let fileManager = FileManager.default
        let resolver = LibraryPathResolver(libraryRootURL: rootURL)
        let completionURL = try resolver.absoluteURL(for: Self.completionRelativePath)
        guard !fileManager.fileExists(atPath: completionURL.path) else { return }

        let layout = LibraryArtifactLayout(pathResolver: resolver)
        let samplesURL = layout.samplesRootURL()
        guard fileManager.fileExists(atPath: samplesURL.path) else { return }
        let store = LibraryMeasurementDataStore(layout: layout)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let backupFolder = "\(Self.backupsRelativePath)/alpha-beta-units-\(formatter.string(from: now))"
        let listURL = try resolver.absoluteURL(for: Self.convertedRecordsRelativePath)
        // An unreadable list stops the run: without it a record could be divided again.
        var converted: Set<String> = fileManager.fileExists(atPath: listURL.path)
            ? try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: listURL))
            : []

        var measurementFiles = 0
        var failures: [String] = []
        for sampleKey in try fileManager.contentsOfDirectory(atPath: samplesURL.path).sorted() {
            do {
                guard var data = try store.loadStrict(sampleKey: sampleKey) else { continue }
                measurementFiles += 1
                let ids = Self.convert(&data, skipping: converted)
                guard !ids.isEmpty else { continue }
                let url = try layout.measurementDataURL(sampleKey: sampleKey)
                let backupURL = try resolver.absoluteURL(
                    for: "\(backupFolder)/\(layout.measurementDataRelativePath(sampleKey: sampleKey))")
                try writer.write(Data(contentsOf: url), to: backupURL)
                try writer.write(store.encode(data), to: url)
                // Only after the data: listed first, a crash would leave the record multiplied for good.
                converted.formUnion(ids)
                try writer.write(JSONEncoder().encode(converted.sorted()), to: listURL)
            } catch {
                failures.append("\(sampleKey): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else { throw AppError.io(failures.joined(separator: "; ")) }
        // A Library that has never saved a metric gets no file written into it just by being opened.
        guard measurementFiles > 0 else { return }
        let completion = ["convertedAt": ISO8601DateFormatter().string(from: now),
                          "convertedRecords": String(converted.count)]
        try writer.write(JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys]),
                         to: completionURL)
    }

    /// Divides every not-yet-converted record and the current-value pointers to it; returns their IDs.
    private static func convert(_ store: inout WorkbenchMeasurementDataStore, skipping converted: Set<String>) -> Set<String> {
        var divisors: [String: Double] = [:]
        for index in store.records.indices {
            guard store.records[index].valueIsPhysical != true,
                  !converted.contains(store.records[index].recordID),
                  let divisor = store.records[index].oldDisplayMultiplier else { continue }
            store.records[index].value /= divisor
            store.records[index].overrideInfo?.oldValue /= divisor
            store.records[index].overrideInfo?.newValue /= divisor
            store.records[index].valueIsPhysical = true
            divisors[store.records[index].recordID] = divisor
        }
        for (key, pointer) in store.latestIndex {
            if let divisor = divisors[pointer.recordID] { store.latestIndex[key]?.value = pointer.value / divisor }
        }
        return Set(divisors.keys)
    }
}
