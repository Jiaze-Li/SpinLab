import Foundation
import SpinLabCore

/// One-time conversion of the 3ω α/β a V1 Library saved with the plot multiplier (#405) to the
/// physical value in the recorded unit (α ÷ 1e9, β ÷ 1e2).
///
/// Nothing is divided twice: each converted record is marked `valueIsPhysical` in the same atomic
/// write as its new value, and once every file is done a completion file stops any later run.
/// Each file is copied byte for byte under `_spinlab/backups/` before it is rewritten.
struct AlphaBetaUnitConversion {
    static let completionRelativePath = "_spinlab/migrations/alpha_beta_physical_units.json"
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

        var measurementFiles = 0
        var convertedRecords = 0
        var failures: [String] = []
        for sampleKey in try fileManager.contentsOfDirectory(atPath: samplesURL.path).sorted() {
            do {
                guard var data = try store.loadStrict(sampleKey: sampleKey) else { continue }
                measurementFiles += 1
                let count = Self.convert(&data)
                guard count > 0 else { continue }
                let url = try layout.measurementDataURL(sampleKey: sampleKey)
                let backupURL = try resolver.absoluteURL(
                    for: "\(backupFolder)/\(layout.measurementDataRelativePath(sampleKey: sampleKey))")
                try writer.write(Data(contentsOf: url), to: backupURL)
                try writer.write(store.encode(data), to: url)
                convertedRecords += count
            } catch {
                failures.append("\(sampleKey): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else { throw AppError.io(failures.joined(separator: "; ")) }
        // A Library that has never saved a metric gets no file written into it just by being opened.
        guard measurementFiles > 0 else { return }
        let completion = ["convertedAt": ISO8601DateFormatter().string(from: now),
                          "convertedRecords": String(convertedRecords)]
        try writer.write(JSONSerialization.data(withJSONObject: completion, options: [.prettyPrinted, .sortedKeys]),
                         to: completionURL)
    }

    /// Divides every not-yet-converted record and the current-value pointers to it; returns how many.
    private static func convert(_ store: inout WorkbenchMeasurementDataStore) -> Int {
        var divisors: [String: Double] = [:]
        for index in store.records.indices {
            guard store.records[index].valueIsPhysical != true,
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
        return divisors.count
    }
}
