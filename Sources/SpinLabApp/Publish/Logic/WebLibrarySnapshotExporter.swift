import Foundation

/// Exports all static Web Library data files (`library.json`, `news.json`, `new_sample_form.json`, `export_report.json`, charts, and raw plots).
enum WebLibrarySnapshotExporter {
    static let libraryLayoutVersion = 2
    static let resultDefinitionsName = "result_definitions.json"
    static let growthProjectionName = "growth_projection.json"

    struct Result: Equatable, Sendable {
        var fatal: Bool
    }

    static func utcNowISO() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    static func writePrettyJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }

    static func writeCompactJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }

    static func ensureInside(base: URL, target: URL) throws {
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = target.standardizedFileURL.resolvingSymlinksInPath().path
        guard targetPath == basePath || targetPath.hasPrefix(basePath + "/") else {
            throw NSError(
                domain: "WebLibraryExport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Refusing to write outside output dir: \(targetPath)"]
            )
        }
    }

    static func loadGrowthProjection(libraryRoot: URL) throws -> (raw: [String: Any], typed: GrowthProjection)? {
        let url = libraryRoot.appending(path: "index/\(growthProjectionName)")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["schemaVersion"] as? Int) == 1 else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsupported Growth projection in \(url.path)"])
        }
        for key in ["tags", "forms", "batches", "growths"] {
            guard obj[key] is [Any] else {
                throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Growth projection \(url.path) has no '\(key)' list"])
            }
        }
        let typed = try JSONDecoder().decode(GrowthProjection.self, from: data)
        return (obj, typed)
    }

    static func loadResultCatalog(libraryRoot: URL) throws -> [String: Any] {
        let url = libraryRoot.appending(path: "_spinlab/\(resultDefinitionsName)")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ["version": 1, "definitions": [] as [Any]]
        }
        let data = try Data(contentsOf: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Result Definitions file must be a JSON object (\(url.path))"])
        }
        let versionRaw = obj["version"] ?? 1
        guard let versionNum = versionRaw as? NSNumber,
              CFGetTypeID(versionNum) != CFBooleanGetTypeID(),
              versionNum.intValue >= 1 else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Result Definitions file has invalid version (\(url.path))"])
        }
        guard let rawDefs = obj["definitions"] as? [Any] else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Result Definitions file has no 'definitions' list (\(url.path))"])
        }
        var seen: Set<String> = []
        var defs: [[String: String]] = []
        for entry in rawDefs {
            guard let dict = entry as? [String: Any],
                  let defID = dict["definitionID"] as? String, !defID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let name = dict["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let unit = dict["unit"] as? String,
                  let qualifier = dict["qualifier"] as? String else {
                throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid Result Definition entry in \(url.path)"])
            }
            if seen.contains(defID) {
                throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Duplicate definitionID '\(defID)' in \(url.path)"])
            }
            seen.insert(defID)
            defs.append(["definitionID": defID, "name": name, "unit": unit, "qualifier": qualifier])
        }
        return ["version": versionNum.intValue, "definitions": defs]
    }

    static func resolveDiskNotes(sample: [String: Any], sampleURL: URL) throws -> (notes: String, notesHash: String) {
        let resolved: String
        if let rawNotes = sample["notes"], !(rawNotes is NSNull) {
            guard let str = rawNotes as? String else {
                throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Sample 'notes' must be a string (\(sampleURL.path))"])
            }
            resolved = str.replacingOccurrences(of: "\r\n", with: "\n")
        } else {
            let meta = sample["metadata"] as? [String: Any]
            let rawMetaNote = meta?["note"]
            let text: String
            if let s = rawMetaNote as? String {
                text = s
            } else if let n = rawMetaNote, !(n is NSNull) {
                text = String(describing: n)
            } else {
                text = ""
            }
            resolved = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n")
        }
        return (resolved, "sha256:\(WebLibraryChartAssets.sha256Hex(of: Data(resolved.utf8)))")
    }

    static func loadDiskSampleResults(libraryRoot: URL) throws -> [String: [String: Any]] {
        let samplesDir = libraryRoot.appending(path: "records/samples")
        let fm = FileManager.default
        let liveRevisions = WebLibraryChartAssets.loadLiveDatasetRevisions(libraryRoot: libraryRoot)
        let dirs = ((try? fm.contentsOfDirectory(at: samplesDir, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let store = LibraryStore()
        var byKey: [String: [String: Any]] = [:]
        for dir in dirs {
            guard let sample = try store.sampleRecords.readRawObject(in: dir) else { continue }
            let sampleURL = dir
            if sample["deletedAt"] != nil && !(sample["deletedAt"] is NSNull) { continue }
            let sampleUID = (sample["sampleUID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let sampleID = (sample["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            var normalizedResults: [String: [String: Any]] = [:]
            if let rawResultsRaw = sample["results"], !(rawResultsRaw is NSNull) {
                guard let rawResults = rawResultsRaw as? [String: Any] else {
                    throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Sample 'results' must be a JSON object (\(sampleURL.path))"])
                }
                for (defID, slotRaw) in rawResults {
                    guard let slot = slotRaw as? [String: Any],
                          let val = WebLibraryRawPlotsExporter.finiteNumber(slot["value"]) else {
                        throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid result slot '\(defID)' in \(sampleURL.path)"])
                    }
                    var entry: [String: Any] = ["value": val]
                    if let updatedAt = slot["updatedAt"], !(updatedAt is NSNull) { entry["updatedAt"] = updatedAt }
                    var handEntered = false
                    if let method = slot["method"] as? [String: Any], !method.isEmpty {
                        var sanitizedMethod: [String: Any] = [:]
                        if (method["handEntered"] as? Bool) == true {
                            sanitizedMethod["handEntered"] = true
                            handEntered = true
                        }
                        for key in ["extraction", "signal"] {
                            if let s = method[key] as? String, !s.isEmpty { sanitizedMethod[key] = s }
                        }
                        if let alg = method["algorithm"] as? NSNumber, CFGetTypeID(alg) != CFBooleanGetTypeID() {
                            sanitizedMethod["algorithm"] = alg.intValue
                        }
                        if !sanitizedMethod.isEmpty { entry["method"] = sanitizedMethod }
                    }
                    var sanitizedSources: [[String: Any]] = []
                    if let sources = slot["sources"] as? [Any], !sources.isEmpty {
                        for srcRaw in sources {
                            guard let src = srcRaw as? [String: Any],
                                  let sUID = src["sampleUID"] as? String,
                                  let dID = src["datasetID"] as? String,
                                  let revNum = src["revision"] as? NSNumber,
                                  CFGetTypeID(revNum) != CFBooleanGetTypeID() else { continue }
                            sanitizedSources.append(["sampleUID": sUID, "datasetID": dID, "revision": revNum.intValue])
                        }
                        if !sanitizedSources.isEmpty { entry["sources"] = sanitizedSources }
                    }
                    if let conf = slot["confirmations"] as? [Any], !conf.isEmpty {
                        let cleaned = conf.compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
                        if !cleaned.isEmpty { entry["confirmations"] = cleaned }
                    }
                    if !handEntered {
                        if !sanitizedSources.isEmpty {
                            if let liveRevisions {
                                var reasons: [String] = []
                                for src in sanitizedSources {
                                    let dID = src["datasetID"] as! String
                                    let rev = src["revision"] as! Int
                                    guard let live = liveRevisions[dID], live.status == "ready" else {
                                        reasons.append("Dataset \(dID) is no longer available")
                                        continue
                                    }
                                    if live.revision != rev {
                                        reasons.append("Dataset \(dID) updated (r\(rev) -> r\(live.revision))")
                                    }
                                }
                                if !reasons.isEmpty {
                                    entry["staleness"] = ["status": "stale", "reasons": reasons]
                                }
                            }
                        } else {
                            entry["staleness"] = ["status": "unverified", "reasons": ["Dataset revision not recorded"]]
                        }
                    }
                    normalizedResults[defID] = entry
                }
            }

            let notes = try resolveDiskNotes(sample: sample, sampleURL: sampleURL)
            let record: [String: Any] = [
                "sampleUID": sampleUID ?? NSNull(),
                "results": normalizedResults,
                "starred": (sample["starred"] as? Bool) == true,
                "paused": (sample["paused"] as? Bool) == true,
                "needAngles": (sample["needAngles"] as? Bool) == true,
                "notes": notes.notes,
                "notesHash": notes.notesHash,
            ]
            if let sampleUID { byKey[sampleUID] = record }
            if let sampleID { byKey[sampleID] = record }
        }
        return byKey
    }

    static func sampleKeysByUID(indexSamples: [[String: Any]], diskSamples: [String: [String: Any]]) -> [String: String] {
        var mapping: [String: String] = [:]
        for sample in indexSamples {
            guard let id = sample["id"] as? String else { continue }
            var uid = sample["sampleUID"] as? String
            if uid == nil { uid = diskSamples[id]?["sampleUID"] as? String }
            if let uid, !uid.isEmpty { mapping[uid] = id }
        }
        return mapping
    }

    static func resultProjectionDigest(resultCatalog: [String: Any], diskSamples: [String: [String: Any]]) throws -> String {
        let payload: [String: Any] = [
            "layoutVersion": libraryLayoutVersion,
            "resultCatalog": resultCatalog,
            "samples": diskSamples,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(WebLibraryChartAssets.sha256Hex(of: data).prefix(16))
    }

    static func gatherStringList(_ values: [String]) -> [String] {
        Array(Set(values)).sorted()
    }

    @discardableResult
    static func export(
        libraryRoot: URL,
        outputDir: URL,
        rulesBookDir: URL? = nil,
        schemaURL: URL? = nil,
        force: Bool = false,
        exportedAt: String? = nil,
        log: (String) -> Void = { print($0) }
    ) throws -> Result {
        let fm = FileManager.default
        let resolvedLib = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedOut = outputDir.standardizedFileURL.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolvedLib.path) else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "library root not found: \(resolvedLib.path)"])
        }
        try LibraryLayoutRouter.requireSupportedRoot(resolvedLib)

        let indexURL = resolvedLib.appending(path: "index/library_index.json")
        guard fm.fileExists(atPath: indexURL.path) else {
            throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "missing or invalid library index: \(indexURL.path)"])
        }

        let resolvedRulesDir = try rulesBookDir ?? WebLibraryNewSampleFormExporter.defaultRulesBookDir()
        let growthLoaded = try loadGrowthProjection(libraryRoot: resolvedLib)
        let libraryID = try LibraryIdentityService.readLibraryId(rootURL: resolvedLib)
        let resultCatalog = try loadResultCatalog(libraryRoot: resolvedLib)
        let diskSamples = try loadDiskSampleResults(libraryRoot: resolvedLib)
        let effectiveExportedAt = exportedAt ?? utcNowISO()
        let indexObj = (try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [String: Any]) ?? [:]
        let indexSamples = (indexObj["samples"] as? [[String: Any]]) ?? []
        let batches = (indexObj["batches"] as? [[String: Any]]) ?? []

        let resultDigest = try resultProjectionDigest(resultCatalog: resultCatalog, diskSamples: diskSamples)
        let growthsCount = (growthLoaded?.raw["growths"] as? [Any])?.count ?? 0
        let publishSeed = "\(libraryID ?? resolvedLib.lastPathComponent):\(indexObj["updatedAt"] as? String ?? ""):\(indexSamples.count):\(growthsCount):\(resultDigest)"
        let publishVersion = "pub_\(WebLibraryChartAssets.shortHash(publishSeed))"

        let newSampleForm = try WebLibraryNewSampleFormExporter.build(
            rulesBookDir: resolvedRulesDir,
            schemaURL: schemaURL,
            growthProjection: growthLoaded?.typed,
            libraryID: libraryID,
            exportedAt: nil,
            publishVersion: publishVersion
        )

        let uidToKey = sampleKeysByUID(indexSamples: indexSamples, diskSamples: diskSamples)
        let (activeSources, activeWarnings) = WebLibraryChartAssets.collectActiveChartSources(libraryRoot: resolvedLib, uidToKey: uidToKey)
        let (rawSamples, rawPictures, rawWarnings) = WebLibraryRawPlotsExporter.collectRawPlots(libraryRoot: resolvedLib, uidToKey: uidToKey)
        let newsFallbackTS = (indexObj["updatedAt"] as? String) ?? (indexObj["createdAt"] as? String) ?? ""
        let (newsPayload, newsWarnings) = WebLibraryNewsExporter.collectNews(
            libraryRoot: resolvedLib, indexSamples: indexSamples, uidToKey: uidToKey,
            diskSamples: diskSamples, rawPictures: rawPictures, exportedAt: newsFallbackTS
        )
        let (overview, overviewCurves, overviewWarnings) = WebLibraryRawPlotsExporter.collectOverview(
            libraryRoot: resolvedLib, indexSamples: indexSamples, uidToKey: uidToKey, diskSamples: diskSamples
        )
        let (limitWarnings, limitErrors) = WebLibraryRawPlotsExporter.rawPlotLimits(count: rawPictures.count)
        let assetRecords = WebLibraryChartAssets.buildAssetRecords(outputDir: resolvedOut, sources: activeSources)
        let (assetWarnings, assetErrors) = WebLibraryChartAssets.buildWarningsAndErrors(assetRecords: assetRecords)
        let warnings = activeWarnings + assetWarnings + rawWarnings + newsWarnings + overviewWarnings + limitWarnings
        let errors = assetErrors + limitErrors

        let totalBytes = assetRecords.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let largest = assetRecords.max { $0.sizeBytes < $1.sizeBytes }
        let reportAssets: [[String: Any]] = assetRecords.map { rec in
            [
                "asset_key": rec.assetKey,
                "url": rec.url,
                "sample_key": rec.sampleKey ?? NSNull(),
                "source_file": rec.sourceFile,
                "size_bytes": rec.sizeBytes,
            ]
        }
        let report: [String: Any] = [
            "exportedAt": effectiveExportedAt,
            "forced": force,
            "thresholds": WebLibraryChartAssets.summarizeThresholds(),
            "assetStats": [
                "chartCount": assetRecords.count,
                "chartBytes": totalBytes,
                "largestChartKey": largest?.assetKey ?? NSNull(),
                "largestChartBytes": largest?.sizeBytes ?? 0,
                "sampleKeys": gatherStringList(assetRecords.compactMap(\.sampleKey)),
                "assets": reportAssets,
            ] as [String: Any],
            "warnings": warnings,
            "errors": errors,
        ]

        try fm.createDirectory(at: resolvedOut, withIntermediateDirectories: true)
        let reportURL = resolvedOut.appending(path: "data/export_report.json")
        try writePrettyJSON(report, to: reportURL)

        let fatal = !errors.isEmpty && !force
        if fatal {
            printSummary(outputDir: resolvedOut, chartCount: assetRecords.count, chartBytes: totalBytes, warnings: warnings, errors: errors, log: log)
            return Result(fatal: true)
        }

        // Clean generated data/ and assets/ (never touching raw-plots/ or research/)
        for name in ["data", "assets"] {
            let dir = resolvedOut.appending(path: name)
            if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
        }
        try fm.createDirectory(at: resolvedOut, withIntermediateDirectories: true)

        for record in assetRecords {
            try ensureInside(base: resolvedOut, target: record.destinationURL)
            try fm.createDirectory(at: record.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: record.destinationURL.path) { try fm.removeItem(at: record.destinationURL) }
            try fm.copyItem(at: record.sourceURL, to: record.destinationURL)
        }

        let rawCountsByKey = Dictionary(uniqueKeysWithValues: rawSamples.compactMap { uid, doc -> (String, Int)? in
            guard let key = uidToKey[uid], let plots = doc["plots"] as? [Any] else { return nil }
            return (key, plots.count)
        })

        var outSamples: [[String: Any]] = []
        for var sample in indexSamples {
            let sUID = sample["sampleUID"] as? String ?? ""
            let sID = sample["id"] as? String ?? ""
            if let disk = diskSamples[sUID] ?? diskSamples[sID] {
                if let dUID = disk["sampleUID"] as? String, !dUID.isEmpty { sample["sampleUID"] = dUID }
                sample["results"] = disk["results"]
                sample["notes"] = disk["notes"]
                sample["notesHash"] = disk["notesHash"]
                for flag in ["starred", "paused", "needAngles"] {
                    if (disk[flag] as? Bool) == true {
                        sample[flag] = true
                    } else {
                        sample.removeValue(forKey: flag)
                    }
                }
            } else {
                sample.removeValue(forKey: "results")
                sample.removeValue(forKey: "notes")
                sample.removeValue(forKey: "notesHash")
                for flag in ["starred", "paused", "needAngles"] { sample.removeValue(forKey: flag) }
            }
            if let count = rawCountsByKey[sID] { sample["rawPlotCount"] = count }
            outSamples.append(sample)
        }

        var numericTagNames: [String]
        if let growthRaw = growthLoaded?.raw, let growths = growthRaw["growths"] as? [[String: Any]] {
            var labels: [String] = []
            for g in growths {
                for p in (g["parameters"] as? [[String: Any]]) ?? [] {
                    if WebLibraryRawPlotsExporter.finiteNumber(p["value"]) != nil,
                       let label = p["label"] as? String {
                        labels.append(label)
                    }
                }
            }
            numericTagNames = gatherStringList(labels)
        } else {
            numericTagNames = gatherStringList(outSamples.flatMap { (($0["numericTags"] as? [String: Any])?.keys).map(Array.init) ?? [] })
        }

        var libraryExport: [String: Any] = [
            "schemaVersion": 1,
            "layoutVersion": libraryLayoutVersion,
            "libraryId": libraryID ?? NSNull(),
            "exportedAt": NSNull(),
            "publishVersion": publishVersion,
            "resultCatalog": resultCatalog,
            "sourceSummary": [
                "sourceRootName": resolvedLib.lastPathComponent,
                "libraryId": libraryID ?? NSNull(),
                "exportedAt": NSNull(),
                "publishVersion": publishVersion,
                "indexVersion": indexObj["version"] ?? 1,
                "indexCreatedAt": indexObj["createdAt"] ?? NSNull(),
                "indexUpdatedAt": indexObj["updatedAt"] ?? NSNull(),
                "batchCount": batches.count,
                "sampleCount": outSamples.count,
                "chartCount": assetRecords.count,
                "chartBytes": totalBytes,
                "metadataColumnOrder": (indexObj["metadataColumnOrder"] as? [Any]) ?? [],
            ] as [String: Any],
            "batches": batches,
            "samples": outSamples,
            "filters": [
                "batchIds": gatherStringList(batches.compactMap { ($0["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } }),
                "sheetNames": gatherStringList(outSamples.compactMap {
                    (($0["sourceSheetName"] as? String) ?? ($0["sheetName"] as? String)).flatMap { $0.isEmpty ? nil : $0 }
                }),
                "substrates": gatherStringList(outSamples.compactMap {
                    (($0["substrateDisplay"] as? String) ?? ($0["substrateRaw"] as? String)).flatMap { $0.isEmpty ? nil : $0 }
                }),
                "numericTagNames": numericTagNames,
                "metadataKeys": gatherStringList(outSamples.flatMap { (($0["metadata"] as? [String: Any])?.keys).map(Array.init) ?? [] }),
                "assetGroups": gatherStringList(assetRecords.compactMap(\.sampleKey)),
            ] as [String: Any],
        ]
        if let growthRaw = growthLoaded?.raw {
            libraryExport["growth"] = [
                "rulesVersion": growthRaw["rulesVersion"] ?? NSNull(),
                "tags": growthRaw["tags"] ?? [],
                "batches": growthRaw["batches"] ?? [],
                "growths": growthRaw["growths"] ?? [],
            ] as [String: Any]
        }

        try writePrettyJSON(libraryExport, to: resolvedOut.appending(path: "data/library.json"))
        try writePrettyJSON(newsPayload, to: resolvedOut.appending(path: "data/news.json"))
        try writePrettyJSON(newSampleForm, to: resolvedOut.appending(path: "data/new_sample_form.json"))
        try writePrettyJSON(report, to: reportURL)
        let rawAdded = try WebLibraryRawPlotsExporter.writeRawPlots(outputDir: resolvedOut, samples: rawSamples, pictures: rawPictures)
        try WebLibraryRawPlotsExporter.writeOverview(outputDir: resolvedOut, overview: overview, curves: overviewCurves, libraryID: libraryID)
        log("[spinlab-export] raw-value plots: \(rawPictures.count) pictures, \(rawAdded) new")
        printSummary(outputDir: resolvedOut, chartCount: assetRecords.count, chartBytes: totalBytes, warnings: warnings, errors: errors, log: log)
        return Result(fatal: false)
    }

    private static func printSummary(
        outputDir: URL,
        chartCount: Int,
        chartBytes: Int64,
        warnings: [[String: Any]],
        errors: [[String: Any]],
        log: (String) -> Void
    ) {
        log("[spinlab-export] wrote \(outputDir.path)")
        log("[spinlab-export] charts: \(chartCount) (\(chartBytes) bytes)")
        log("[spinlab-export] warnings: \(warnings.count)")
        log("[spinlab-export] errors: \(errors.count)")
        for w in warnings {
            log("[spinlab-export] warning \(w["code"] as? String ?? ""): \(w["message"] as? String ?? "")")
        }
        for e in errors {
            log("[spinlab-export] error \(e["code"] as? String ?? ""): \(e["message"] as? String ?? "")")
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
