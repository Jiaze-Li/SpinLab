import Foundation

/// Builds the short-message News feed (`data/news.json`, `spinlab.news/v1`) from live raw-plot records and optional news notes.
enum WebLibraryNewsExporter {
    static let newsSchema = "spinlab.news/v1"
    static let notesSchema = "spinlab.news-notes/v1"
    static let notesFilename = "news_notes.json"

    private static let testOrder = ["AHE", "RT", "MR", "rotation", "IV", "AFM", "RSM"]
    private static let testLabel: [String: String] = [
        "AHE": "AHE", "RT": "R–T", "MR": "MR", "rotation": "Rotation", "IV": "I–V", "AFM": "AFM", "RSM": "RSM",
    ]
    private static let harmonicRank: [Int?: Int] = [3: 0, 1: 1, 2: 2, nil: 3]

    private static let dayRegex = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})"#)
    private static let angleRegex = try! NSRegularExpression(pattern: #"^(-?\d+(?:\.\d+)?)deg$"#)
    private static let safeSHARegex = try! NSRegularExpression(pattern: #"^[0-9a-f]{64}$"#)
    private static let safeNoteIDRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_.-]+$"#)
    private static let safeUIDRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_-]+$"#)

    private struct ThumbCandidate {
        var measuredAt: String
        var besideRank: Int
        var testRank: Int
        var harmRank: Int
        var plotID: String
        var sha: String
        var alt: String

        func isBetter(than prev: ThumbCandidate) -> Bool {
            if measuredAt != prev.measuredAt { return measuredAt > prev.measuredAt }
            if besideRank != prev.besideRank { return besideRank < prev.besideRank }
            if testRank != prev.testRank { return testRank < prev.testRank }
            if harmRank != prev.harmRank { return harmRank < prev.harmRank }
            return plotID < prev.plotID
        }
    }

    private struct NewDataGroup {
        var createdAt: String
        var angles: Set<Double> = []
        var temps: Set<Double> = []
        var hasHarmonics = false
        var hasAHE = false
        var otherTests: Set<String> = []
        var thumbCandidate: ThumbCandidate?
    }

    static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    /// Single shared contract for `data/news.json` thumbnail paths.
    static func isSafeNewsThumbnailSrc(_ raw: Any?) -> Bool {
        guard let str = raw as? String else { return false }
        let src = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, src == str,
              !src.contains("\\"), !src.contains("/Users/"), !src.contains(":"),
              !src.contains("?"), !src.contains("#"),
              !src.hasPrefix("/"), !src.hasSuffix("/") else {
            return false
        }
        let parts = src.components(separatedBy: "/")
        if parts.contains(where: { $0.isEmpty || $0 == ".." }) { return false }
        if parts.dropFirst().contains(".") { return false }
        if src.hasPrefix("./raw-plots/") {
            guard parts.count == 5, parts[1] == "raw-plots", parts[2] == "images" else { return false }
            let prefix = parts[3]
            let filename = parts[4]
            guard filename.hasSuffix(".png") else { return false }
            let stem = String(filename.dropLast(4))
            return matches(safeSHARegex, stem) && prefix == String(stem.prefix(2))
        }
        return src.hasPrefix("./research/") && parts.count >= 3
    }

    private static func safeThumbnail(_ raw: Any?, rawPictures: [String: URL]) -> [String: String]? {
        guard let dict = raw as? [String: Any], let rawSrc = dict["src"] as? String else { return nil }
        let src = rawSrc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeNewsThumbnailSrc(src) else { return nil }
        if src.hasPrefix("./raw-plots/images/") {
            let stem = ((src as NSString).lastPathComponent as NSString).deletingPathExtension
            guard rawPictures[stem] != nil else { return nil }
        }
        let alt = (dict["alt"] as? String ?? "Plot thumbnail").trimmingCharacters(in: .whitespacesAndNewlines)
        return ["src": src, "alt": alt.isEmpty ? "Plot thumbnail" : alt]
    }

    private static func thumbnailAlt(test: String, harmonic: Int?) -> String {
        if test == "AHE", let harmonic { return "\(harmonic)ω harmonic loop" }
        switch test {
        case "RT": return "R–T curve"
        case "MR": return "MR curve"
        case "rotation": return "Rotation curve"
        case "IV": return "I–V curve"
        default: return "\(testLabel[test] ?? test) plot"
        }
    }

    private static func displayTemperature(_ value: Any?) -> Double? {
        guard let num = WebLibraryRawPlotsExporter.finiteNumber(value), num > 0 else { return nil }
        let nearest = num.rounded()
        return abs(num - nearest) <= 0.05 ? nearest : (num * 10).rounded() / 10
    }

    private static func formatNum(_ value: Double) -> String {
        if value.rounded() == value && abs(value) < Double(Int64.max) {
            return String(Int64(value))
        }
        return String(format: "%g", value)
    }

    private static func joinEnglish(_ parts: [String]) -> String {
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        case 2: return "\(parts[0]) and \(parts[1])"
        default: return "\(parts.dropLast().joined(separator: ", ")), and \(parts.last!)"
        }
    }

    static func formatNewDataMessage(
        sampleName: String,
        angles: Set<Double>,
        hasHarmonics: Bool,
        hasAHE: Bool,
        temps: Set<Double>,
        otherTests: Set<String>,
        paused: Bool
    ) -> String {
        var clauses: [String] = []
        if hasHarmonics {
            let angleLabels = angles.sorted().map { "\(formatNum($0))°" }
            let tempLabels = temps.sorted().map { "\(formatNum($0)) K" }
            var ahe = "harmonic loops"
            if !angleLabels.isEmpty { ahe = "\(joinEnglish(angleLabels)) harmonic loops" }
            if !tempLabels.isEmpty { ahe = "\(ahe) at \(joinEnglish(tempLabels))" }
            clauses.append(ahe)
        } else if hasAHE {
            let tempLabels = temps.sorted().map { "\(formatNum($0)) K" }
            clauses.append(tempLabels.isEmpty ? "AHE data" : "AHE data at \(joinEnglish(tempLabels))")
        }
        let orderedOthers = testOrder.filter { $0 != "AHE" && otherTests.contains($0) }.compactMap { testLabel[$0] }
        if !orderedOthers.isEmpty {
            clauses.append("\(joinEnglish(orderedOthers)) data")
        }
        var message = "\(sampleName) added \(joinEnglish(clauses))"
        if paused { message += " (marked Paused, remains hidden in Library)" }
        return message + "."
    }

    static func collectNews(
        libraryRoot: URL,
        indexSamples: [[String: Any]],
        uidToKey: [String: String],
        diskSamples: [String: [String: Any]],
        rawPictures: [String: URL],
        exportedAt: String
    ) -> (payload: [String: Any], warnings: [[String: Any]]) {
        var liveByUID: [String: [String: Any]] = [:]
        for sample in indexSamples where sample["deletedAt"] == nil || sample["deletedAt"] is NSNull {
            if let uid = (sample["sampleUID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !uid.isEmpty, uidToKey[uid] != nil {
                liveByUID[uid] = sample
            }
        }
        let newData = collectNewDataItems(
            libraryRoot: libraryRoot, liveByUID: liveByUID, uidToKey: uidToKey,
            diskSamples: diskSamples, rawPictures: rawPictures
        )
        let (notes, warnings) = collectNoteItems(
            libraryRoot: libraryRoot, liveByUID: liveByUID, uidToKey: uidToKey,
            diskSamples: diskSamples, rawPictures: rawPictures
        )
        var items = newData + notes
        items.sort { lhs, rhs in
            let lTime = lhs["createdAt"] as? String ?? ""
            let rTime = rhs["createdAt"] as? String ?? ""
            if lTime != rTime { return lTime > rTime }
            return (lhs["id"] as? String ?? "") < (rhs["id"] as? String ?? "")
        }
        let latestTS = items.compactMap { $0["createdAt"] as? String }.filter { !$0.isEmpty }.max() ?? ""
        let generatedAt = !latestTS.isEmpty ? latestTS : (!exportedAt.isEmpty ? exportedAt : "1970-01-01T00:00:00Z")
        return (["schema": newsSchema, "generatedAt": generatedAt, "items": items], warnings)
    }

    private static func collectNewDataItems(
        libraryRoot: URL,
        liveByUID: [String: [String: Any]],
        uidToKey: [String: String],
        diskSamples: [String: [String: Any]],
        rawPictures: [String: URL]
    ) -> [[String: Any]] {
        let rawIndex = libraryRoot.appending(path: "_spinlab/raw_plots/index")
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rawIndex.path, isDirectory: &isDir), isDir.boolValue else { return [] }

        var groups: [String: NewDataGroup] = [:]
        var groupKeys: [String: (uid: String, day: String)] = [:]

        for uid in liveByUID.keys.sorted() {
            guard matches(safeUIDRegex, uid), uidToKey[uid] != nil else { continue }
            let folder = rawIndex.appending(path: uid)
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for path in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let stem = path.deletingPathExtension().lastPathComponent
                guard let data = try? Data(contentsOf: path),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (record["schema"] as? String) == WebLibraryRawPlotsExporter.recordSchema,
                      (record["sampleUID"] as? String) == uid,
                      (record["sourceID"] as? String) == stem else { continue }
                let measuredAt = (record["measuredAt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let mRange = NSRange(measuredAt.startIndex..<measuredAt.endIndex, in: measuredAt)
                guard let dayMatch = dayRegex.firstMatch(in: measuredAt, range: mRange),
                      let dRange = Range(dayMatch.range(at: 1), in: measuredAt) else { continue }
                let day = String(measuredAt[dRange])
                guard let rawPlots = record["plots"] as? [Any], !rawPlots.isEmpty else { continue }

                let device = (record["device"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let devRange = NSRange(device.startIndex..<device.endIndex, in: device)
                let angleVal: Double? = angleRegex.firstMatch(in: device, range: devRange)
                    .flatMap { Range($0.range(at: 1), in: device) }
                    .flatMap { Double(device[$0]) }

                let method = record["method"] as? String
                let fileName = record["fileName"] as? String
                let siblingInfo: [(harmonic: Int?, component: String?, signal: String?)] = rawPlots.compactMap { item in
                    guard let p = item as? [String: Any] else { return nil }
                    return (
                        harmonic: WebLibraryRawPlotsExporter.harmonicInt(p["harmonic"]),
                        component: p["component"] as? String,
                        signal: p["signal"] as? String
                    )
                }

                var validPlots: [([String: Any], String)] = []
                for item in rawPlots {
                    guard let plot = item as? [String: Any],
                          let test = WebLibraryMeasuredKind.measuredKind(
                              method: method,
                              xQuantity: plot["xQuantity"] as? String,
                              fileName: fileName,
                              signal: plot["signal"] as? String
                          ) else { continue }
                    validPlots.append((plot, test))
                }
                guard !validPlots.isEmpty else { continue }

                let key = "\(uid)|\(day)"
                var group = groups[key] ?? NewDataGroup(createdAt: measuredAt)
                groupKeys[key] = (uid, day)
                if measuredAt > group.createdAt { group.createdAt = measuredAt }

                for (plot, test) in validPlots {
                    let harmonic = WebLibraryRawPlotsExporter.harmonicInt(plot["harmonic"])
                    if test == "AHE" {
                        group.hasAHE = true
                        if harmonic != nil { group.hasHarmonics = true }
                        if let angleVal { group.angles.insert(angleVal) }
                        let rawTemp = plot["temperatureK"] ?? record["temperatureK"]
                        if let temp = displayTemperature(rawTemp) { group.temps.insert(temp) }
                    } else {
                        group.otherTests.insert(test)
                    }
                    let sha = plot["sha256"] as? String ?? ""
                    if matches(safeSHARegex, sha), rawPictures[sha] != nil {
                        let isBeside = WebLibraryMeasuredKind.isBesidePlot(
                            plotHarmonic: harmonic,
                            plotComponent: plot["component"] as? String,
                            plotSignal: plot["signal"] as? String,
                            test: test,
                            siblingPlots: siblingInfo
                        )
                        let testRank = testOrder.firstIndex(of: test) ?? testOrder.count
                        let harmRank = test == "AHE" ? (harmonicRank[harmonic] ?? 3) : 0
                        let cand = ThumbCandidate(
                            measuredAt: measuredAt,
                            besideRank: isBeside ? 1 : 0,
                            testRank: testRank,
                            harmRank: harmRank,
                            plotID: plot["id"] as? String ?? "",
                            sha: sha,
                            alt: thumbnailAlt(test: test, harmonic: harmonic)
                        )
                        if let prev = group.thumbCandidate {
                            if cand.isBetter(than: prev) { group.thumbCandidate = cand }
                        } else {
                            group.thumbCandidate = cand
                        }
                    }
                }
                groups[key] = group
            }
        }

        return groups.compactMap { key, group -> [String: Any]? in
            guard let pair = groupKeys[key], let sample = liveByUID[pair.uid], let sampleKey = uidToKey[pair.uid] else { return nil }
            let sampleName = (sample["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? sampleKey
            let paused = (diskSamples[pair.uid]?["paused"] as? Bool) == true
            var sampleRef: [String: Any] = ["uid": pair.uid, "id": sampleKey, "name": sampleName]
            if paused { sampleRef["paused"] = true }
            var item: [String: Any] = [
                "id": "newdata/\(pair.uid)/\(pair.day)",
                "category": "new-data",
                "createdAt": group.createdAt,
                "message": formatNewDataMessage(
                    sampleName: sampleName, angles: group.angles, hasHarmonics: group.hasHarmonics,
                    hasAHE: group.hasAHE, temps: group.temps, otherTests: group.otherTests, paused: paused
                ),
                "samples": [sampleRef],
            ]
            if let cand = group.thumbCandidate {
                item["thumbnail"] = [
                    "src": "./raw-plots/images/\(cand.sha.prefix(2))/\(cand.sha).png",
                    "alt": cand.alt,
                ]
            }
            return item
        }
    }

    private static func collectNoteItems(
        libraryRoot: URL,
        liveByUID: [String: [String: Any]],
        uidToKey: [String: String],
        diskSamples: [String: [String: Any]],
        rawPictures: [String: URL]
    ) -> (items: [[String: Any]], warnings: [[String: Any]]) {
        let notesURL = libraryRoot.appending(path: "_spinlab/\(notesFilename)")
        guard FileManager.default.fileExists(atPath: notesURL.path) else { return ([], []) }
        guard let data = try? Data(contentsOf: notesURL),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [["code": "news_notes_unreadable", "message": "Optional _spinlab/news_notes.json could not be read."]])
        }
        guard (payload["schema"] as? String) == notesSchema, let rawNotes = payload["notes"] as? [Any] else {
            return ([], [["code": "news_notes_unreadable", "message": "Optional _spinlab/news_notes.json has an unexpected schema."]])
        }

        var items: [[String: Any]] = []
        var warnings: [[String: Any]] = []
        var seenIDs: Set<String> = []

        for (index, rawItem) in rawNotes.enumerated() {
            guard let raw = rawItem as? [String: Any] else {
                warnings.append(["code": "news_note_invalid", "message": "Skipped invalid news note at index \(index)."])
                continue
            }
            var rawID = (raw["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawID.hasPrefix("note/") { rawID = String(rawID.dropFirst(5)) }
            let createdAt = (raw["createdAt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (raw["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty, matches(safeNoteIDRegex, rawID), matches(dayRegex, createdAt), !message.isEmpty else {
                warnings.append(["code": "news_note_invalid", "message": "Skipped incomplete news note at index \(index)."])
                continue
            }
            let itemID = "note/\(rawID)"
            if seenIDs.contains(itemID) {
                warnings.append(["code": "news_note_invalid", "message": "Skipped duplicate news note '\(itemID)'."])
                continue
            }

            var rawUIDs: [Any]? = raw["sampleUIDs"] as? [Any]
            if rawUIDs == nil, let samplesArr = raw["samples"] as? [Any] {
                rawUIDs = samplesArr.map { ($0 as? [String: Any])?["uid"] ?? $0 }
            }
            var samplesOut: [[String: Any]] = []
            if let rawUIDs, !rawUIDs.isEmpty {
                for ref in rawUIDs {
                    guard let refUID = ref as? String,
                          let sample = liveByUID[refUID],
                          let sampleKey = uidToKey[refUID] else { continue }
                    let name = (sample["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? sampleKey
                    var sampleRef: [String: Any] = ["uid": refUID, "id": sampleKey, "name": name]
                    if (diskSamples[refUID]?["paused"] as? Bool) == true { sampleRef["paused"] = true }
                    samplesOut.append(sampleRef)
                }
                if samplesOut.isEmpty { continue }
            }

            seenIDs.insert(itemID)
            var item: [String: Any] = [
                "id": itemID,
                "category": "analysis-note",
                "createdAt": createdAt,
                "message": message,
                "samples": samplesOut,
            ]
            let author = (raw["author"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !author.isEmpty { item["author"] = author }
            let basis = (raw["basis"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !basis.isEmpty { item["basis"] = basis }
            if let thumb = safeThumbnail(raw["thumbnail"], rawPictures: rawPictures) {
                item["thumbnail"] = thumb
            }
            items.append(item)
        }
        return (items, warnings)
    }
}
