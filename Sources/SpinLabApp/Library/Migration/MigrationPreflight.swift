import Foundation

/// WP8 — preflight P1–P14 of design-11 §3.1, on the read-only scan. Only reports: never repairs, merges,
/// picks a side or deletes. Findings that need a decision are `blocking`; their `id` is what a decision names.
struct MigrationPreflight {
    struct ExternalItem: Equatable {
        var name: String
        var path: String
    }

    let scan: V1LibraryScan
    let externalItems: [ExternalItem]
    let fileManager: FileManager

    init(scan: V1LibraryScan, externalItems: [ExternalItem] = [], fileManager: FileManager = .default) {
        self.scan = scan
        self.externalItems = externalItems
        self.fileManager = fileManager
    }

    func run() -> [PreflightFinding] {
        var findings = scan.findings
        findings += identity()
        findings += batchMembership()
        findings += growthConflicts()
        findings += unknownFields()
        findings += resultValues()
        findings += sourceFiles()
        findings += duplicates()
        findings += unregisteredAndExternal()
        findings += routingAuthority()
        findings += externalDependencies()
        findings += standardizationTrial()
        return findings.sorted { ($0.check, $0.id) < ($1.check, $1.id) }
    }

    // MARK: P1, P2 — identity

    private func identity() -> [PreflightFinding] {
        var findings: [PreflightFinding] = []
        var seen: [String: [String]] = [:]
        for batch in scan.batches {
            for sample in batch.samples {
                guard let decoded = sample.sample else { continue }
                let subject = "\(batch.directoryName)/\(sample.directoryName)"
                guard let uid = decoded.sampleUID, SampleIdentityRule.isValidUID(uid) else {
                    findings.append(PreflightFinding(
                        id: "P1:no-uid:\(subject)", check: "P1", severity: .blocking, subject: subject,
                        detail: "The sample has no valid sampleUID. Issue it in V1 first (the existing UID backfill), then run the preflight again."
                    ))
                    continue
                }
                seen[uid, default: []].append(subject)
                findings += legacyKeyFindings(sample: decoded, subject: subject, directoryName: sample.directoryName)
            }
        }
        for (uid, subjects) in seen where subjects.count > 1 {
            findings.append(PreflightFinding(
                id: "P1:duplicate-uid:\(uid)", check: "P1", severity: .blocking, subject: uid,
                detail: "The same sampleUID is used by \(subjects.count) samples.", items: subjects.sorted()
            ))
        }
        return findings
    }

    private func legacyKeyFindings(sample: LibrarySample, subject: String, directoryName: String) -> [PreflightFinding] {
        let sanitized = sample.id.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        var findings: [PreflightFinding] = []
        if sanitized != directoryName {
            findings.append(PreflightFinding(
                id: "P2:folder-key:\(subject)", check: "P2", severity: .blocking, subject: subject,
                detail: "The sample folder name does not match the sample key '\(sample.id)'."
            ))
        }
        if let legacy = sample.legacySampleKey, legacy != sample.id {
            findings.append(PreflightFinding(
                id: "P2:legacy-key:\(subject)", check: "P2", severity: .blocking, subject: subject,
                detail: "legacySampleKey '\(legacy)' differs from the sample key '\(sample.id)'."
            ))
        }
        if sample.legacySampleKey == nil, sample.origin == nil {
            findings.append(PreflightFinding(
                id: "P2:no-legacy-key:\(subject)", check: "P2", severity: .blocking, subject: subject,
                detail: "A historical sample has no legacySampleKey, so its old key cannot be mapped to its UID."
            ))
        }
        return findings
    }

    // MARK: P3 — batch membership

    private func batchMembership() -> [PreflightFinding] {
        var findings: [PreflightFinding] = []
        var knownBatchIDs = Set<String>()
        for batch in scan.batches { if let id = batch.batch?.id { knownBatchIDs.insert(id) } }
        for batch in scan.batches {
            guard let decoded = batch.batch else { continue }
            let members = Set(batch.samples.compactMap { $0.sample?.id })
            let listed = Set(decoded.sampleKeys)
            if members != listed {
                findings.append(PreflightFinding(
                    id: "P3:members:\(decoded.id)", check: "P3", severity: .blocking, subject: decoded.id,
                    detail: "batch.json lists different samples than the folder contains.",
                    items: members.symmetricDifference(listed).sorted()
                ))
            }
            for sample in batch.samples {
                guard let own = sample.sample?.batchId else { continue }
                if own != decoded.id || !knownBatchIDs.contains(own) {
                    findings.append(PreflightFinding(
                        id: "P3:batch-of:\(batch.directoryName)/\(sample.directoryName)", check: "P3", severity: .blocking,
                        subject: "\(batch.directoryName)/\(sample.directoryName)",
                        detail: "The sample says it belongs to batch '\(own)' but lies in batch '\(decoded.id)'."
                    ))
                }
            }
        }
        return findings
    }

    // MARK: P4 — growth duplicates and conflicts

    private func growthConflicts() -> [PreflightFinding] {
        var findings: [PreflightFinding] = []
        for batch in scan.batches {
            guard let decoded = batch.batch else { continue }
            for sample in batch.samples {
                guard let own = sample.sample else { continue }
                for conflict in decoded.growthConflicts(with: own) {
                    findings.append(PreflightFinding(
                        id: "P4:\(batch.directoryName)/\(sample.directoryName):\(conflict.key)", check: "P4", severity: .blocking,
                        subject: "\(batch.directoryName)/\(sample.directoryName)",
                        detail: "Growth value '\(conflict.key)' differs between batch \(conflict.batchId) (\(conflict.batchValue)) and sample \(conflict.sampleId) (\(conflict.sampleValue)); neither side is chosen."
                    ))
                }
            }
        }
        return findings
    }

    // MARK: P5 — unknown JSON fields (kept byte for byte, so only reported)

    private func unknownFields() -> [PreflightFinding] {
        var items: [String] = []
        var failures: [String] = []
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func unknown<T: Encodable>(_ value: T, raw: [String: Any]?) throws -> [String] {
            guard let raw, let known = try JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any] else { return [] }
            return raw.keys.filter { known[$0] == nil }.sorted()
        }
        for batch in scan.batches {
            do {
                if let decoded = batch.batch {
                    items += try unknown(decoded, raw: batch.object).map { "\(batch.directoryName)/batch.json: \($0)" }
                }
                for sample in batch.samples {
                    guard let decoded = sample.sample else { continue }
                    items += try unknown(decoded, raw: sample.object).map { "\(batch.directoryName)/\(sample.directoryName)/sample.json: \($0)" }
                }
            } catch {
                failures.append("\(batch.directoryName): \(error.localizedDescription)")
            }
        }
        var findings: [PreflightFinding] = []
        if !items.isEmpty {
            findings.append(PreflightFinding(
                id: "P5:unknown-fields", check: "P5", severity: .info, subject: "records",
                detail: "\(items.count) field(s) the app does not model are carried over unchanged.", items: items
            ))
        }
        if !failures.isEmpty {
            findings.append(PreflightFinding(
                id: "P5:unknown-fields-unchecked", check: "P5", severity: .warning, subject: "records",
                detail: "The unknown-field check could not run for some folders; the records are still copied unchanged.", items: failures
            ))
        }
        return findings
    }

    // MARK: P6 — Result values and their definitions

    private func resultValues() -> [PreflightFinding] {
        var definitionIDs = Set<String>()
        var findings: [PreflightFinding] = []
        if let catalog = scan.libraryFiles.first(where: { $0.relativePath == "_spinlab/result_definitions.json" }) {
            do {
                let object = try JSONSerialization.jsonObject(with: catalog.data) as? [String: Any]
                for definition in object?["definitions"] as? [[String: Any]] ?? [] {
                    if let id = definition["definitionID"] as? String { definitionIDs.insert(id) }
                }
            } catch {
                findings.append(PreflightFinding(
                    id: "P6:catalog", check: "P6", severity: .blocking, subject: "result_definitions.json",
                    detail: "The Result Definitions cannot be read (\(error.localizedDescription))."
                ))
            }
        }
        let catalogPresent = scan.libraryFiles.contains { $0.relativePath == "_spinlab/result_definitions.json" }
        var valueCount = 0
        for batch in scan.batches {
            for sample in batch.samples {
                for key in (sample.sample?.results ?? [:]).keys.sorted() {
                    valueCount += 1
                    // Without a catalog file there is nothing to compare with: one note below, not one warning per value.
                    guard catalogPresent, !definitionIDs.contains(key) else { continue }
                    findings.append(PreflightFinding(
                        id: "P6:orphan:\(batch.directoryName)/\(sample.directoryName):\(key)", check: "P6", severity: .warning,
                        subject: "\(batch.directoryName)/\(sample.directoryName)",
                        detail: "A Result value refers to definition '\(key)', which is not in the catalog. It is kept as it is."
                    ))
                }
            }
        }
        if !catalogPresent, valueCount > 0 {
            findings.append(PreflightFinding(
                id: "P6:no-catalog", check: "P6", severity: .info, subject: "result_definitions.json",
                detail: "The Library has no Result Definitions file, so its \(valueCount) Result value(s) could not be compared with definitions. They are kept as they are."
            ))
        }
        return findings
    }

    // MARK: P7 — original files named by sidecars

    private func sourceFiles() -> [PreflightFinding] {
        var findings: [PreflightFinding] = []
        for batch in scan.batches {
            for sample in batch.samples {
                let subject = "\(batch.directoryName)/\(sample.directoryName)"
                if !sample.orphanSidecars.isEmpty {
                    findings.append(PreflightFinding(
                        id: "P7:orphan-sidecar:\(subject)", check: "P7", severity: .warning, subject: subject,
                        detail: "\(sample.orphanSidecars.count) sidecar(s) have no measurement file; they stay in the static backup.",
                        items: sample.orphanSidecars
                    ))
                }
                for source in sample.sources {
                    if let problem = source.sidecarProblem {
                        findings.append(PreflightFinding(
                            id: "P7:sidecar:\(subject)/\(source.relativePath)", check: "P7", severity: .blocking, subject: subject,
                            detail: "\(source.relativePath): \(problem). Its context is not guessed."
                        ))
                    }
                }
            }
        }
        return findings
    }

    // MARK: P8, P13 — duplicates

    private func duplicates() -> [PreflightFinding] {
        var byHash: [String: [String]] = [:]
        for batch in scan.batches {
            for sample in batch.samples {
                for source in sample.sources { byHash[source.sha256, default: []].append("\(batch.directoryName)/\(sample.directoryName)/\(source.relativePath)") }
            }
        }
        var findings: [PreflightFinding] = []
        for (hash, paths) in byHash.sorted(by: { $0.key < $1.key }) where paths.count > 1 {
            let samples = Set(paths.map { $0.split(separator: "/").prefix(2).joined(separator: "/") })
            let names = Set(paths.map { ($0 as NSString).lastPathComponent })
            findings.append(PreflightFinding(
                id: "P8:\(hash.prefix(16))", check: "P8", severity: .warning, subject: String(hash.prefix(16)),
                detail: "The same content is registered \(paths.count) times (\(samples.count) sample(s)). Each registration is kept as its own Source; nothing is merged.",
                items: paths.sorted()
            ))
            if names.count > 1 {
                findings.append(PreflightFinding(
                    id: "P13:\(hash.prefix(16))", check: "P13", severity: .info, subject: String(hash.prefix(16)),
                    detail: "The same content appears under \(names.count) different file names.", items: names.sorted()
                ))
            }
        }
        return findings
    }

    // MARK: P9, P10 — external paths and unregistered files

    private func unregisteredAndExternal() -> [PreflightFinding] {
        var external: [String] = []
        var unregistered: [String] = []
        var batchFiles: [String] = []
        let rootPath = scan.rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        for batch in scan.batches {
            batchFiles += batch.unregistered.map { "batch/\(batch.directoryName)/\($0)" }
            for sample in batch.samples {
                for source in sample.sources {
                    if let path = source.sidecar?.sourceFilePath, !path.hasPrefix(rootPath + "/") {
                        external.append("\(batch.directoryName)/\(sample.directoryName)/\(source.relativePath)")
                    }
                }
                unregistered += sample.unregistered.map { "\(batch.directoryName)/\(sample.directoryName)/\($0)" }
            }
        }
        var findings: [PreflightFinding] = []
        if !external.isEmpty {
            findings.append(PreflightFinding(
                id: "P9:external-paths", check: "P9", severity: .info, subject: "sidecars",
                detail: "\(external.count) sidecar(s) record an original path outside the Library. It is stored as history only, never as identity.",
                items: external.sorted()
            ))
        }
        if !unregistered.isEmpty || !batchFiles.isEmpty || !scan.archivedEntries.isEmpty {
            findings.append(PreflightFinding(
                id: "P10:unregistered", check: "P10", severity: .info, subject: "files",
                detail: "\(unregistered.count) sample file(s), \(batchFiles.count) batch file(s) and \(scan.archivedEntries.count) library entr(ies) are not Sources (charts, notes, indexes, logs). They are not migrated and stay in the untouched source Library; none is deleted.",
                items: unregistered.sorted() + batchFiles.sorted() + scan.archivedEntries.map { "library/" + $0 }
            ))
        }
        return findings
    }

    // MARK: P11 — attribution authority

    private func routingAuthority() -> [PreflightFinding] {
        var findings: [PreflightFinding] = []
        for batch in scan.batches {
            for sample in batch.samples {
                guard let key = sample.sample?.id else { continue }
                for source in sample.sources {
                    guard let recorded = source.sidecar?.sampleKey, recorded != key else { continue }
                    findings.append(PreflightFinding(
                        id: "P11:\(batch.directoryName)/\(sample.directoryName)/\(source.relativePath)", check: "P11", severity: .blocking,
                        subject: "\(batch.directoryName)/\(sample.directoryName)",
                        detail: "\(source.relativePath): the sidecar routes the file to '\(recorded)' but it lies in the folder of '\(key)'. Neither is chosen automatically."
                    ))
                }
            }
        }
        return findings
    }

    // MARK: P12 — what lives outside the Library

    private func externalDependencies() -> [PreflightFinding] {
        externalItems.map { item in
            let exists = fileManager.fileExists(atPath: item.path)
            return PreflightFinding(
                id: "P12:\(item.name)", check: "P12", severity: exists ? .info : .warning, subject: item.name,
                detail: exists ? "Present; stays where it is and is not copied into the new Library." : "Missing; check before switching."
            )
        }
    }

    // MARK: P14 — in-memory trial of the table adapters

    private func standardizationTrial() -> [PreflightFinding] {
        var sourceOnly: [String] = []
        for batch in scan.batches {
            for sample in batch.samples {
                for source in sample.sources {
                    let workflow = source.sidecar?.resolvedWorkflow
                    let label = "\(batch.directoryName)/\(sample.directoryName)/\(source.relativePath)"
                    guard let adapter = StandardizationAdapterRegistry.adapter(fileName: source.url.lastPathComponent, confirmedWorkflowID: workflow) else {
                        sourceOnly.append("\(label): no reader for this file type")
                        continue
                    }
                    do {
                        _ = try adapter.standardize(sourceBytes: Data(contentsOf: source.url), originalFileName: source.url.lastPathComponent)
                    } catch {
                        sourceOnly.append("\(label): \(error.localizedDescription)")
                    }
                }
            }
        }
        guard !sourceOnly.isEmpty else { return [] }
        return [PreflightFinding(
            id: "P14:source-only", check: "P14", severity: .info, subject: "standardization",
            detail: "\(sourceOnly.count) file(s) are expected to be stored as Source-only (the final result is recorded at build time).",
            items: sourceOnly.sorted()
        )]
    }
}
