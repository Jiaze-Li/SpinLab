import Foundation

/// Exports `_spinlab/raw_plots/` into `raw-plots/samples/`, `raw-plots/overview.json`, `raw-plots/curves/`, and content-addressed images.
enum WebLibraryRawPlotsExporter {
    static let recordSchema = "spinlab.raw-plots/v1"
    static let webSchema = "spinlab.raw-plots-web/v1"
    static let curvesSchema = "spinlab.raw-plot-curves/v1"
    static let overviewSchema = "spinlab.raw-plot-overview/v1"
    static let groupsSchema = "spinlab.raw-plots-groups/v1"
    static let outputName = "raw-plots"
    static let failRawPlotCount = 15000
    static let warnRawPlotCount = 12000

    private static let uidRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_-]+$"#)
    private static let imageRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9._-]+\.png$"#)
    private static let shaRegex = try! NSRegularExpression(pattern: #"^[0-9a-f]{64}$"#)

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    static func finiteNumber(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        return nil
    }

    static func harmonicInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            if let i = value as? Int { return i }
            return nil
        }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(trimmed)
        }
        return nil
    }

    private static func resolvedTemperature(record: [String: Any], plot: [String: Any]) -> Double? {
        var temp: Any? = plot["temperatureK"]
        if temp == nil || temp is NSNull { temp = record["temperatureK"] }
        if (temp == nil || temp is NSNull) && (plot["xQuantity"] as? String) != "temperature" {
            temp = WebLibraryMeasuredKind.temperatureFromFilename(record["fileName"] as? String)
        }
        return finiteNumber(temp)
    }

    private static func plotID(record: [String: Any], plot: [String: Any]) -> String {
        "\(record["sourceID"] as? String ?? "")/\(plot["id"] as? String ?? "")"
    }

    private static func loadSampleGroups(
        root: URL,
        uid: String,
        expectedFingerprints: [String: String]
    ) -> (doc: [String: Any]?, errorCode: String?) {
        let url = root.appending(path: "groups/\(uid).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, "raw_plot_groups_missing") }
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (stored["schema"] as? String) == groupsSchema,
              (stored["sampleUID"] as? String) == uid,
              stored["groups"] is [Any],
              let storedFPs = stored["sourceFingerprints"] as? [String: String],
              storedFPs == expectedFingerprints else {
            return (nil, "raw_plot_groups_stale")
        }
        return (stored, nil)
    }

    private static func loadCurves(
        root: URL,
        uid: String,
        sourceID: String,
        digest: Any?
    ) -> (curves: [String: [String: Any]], errorCode: String?, badIDs: Set<String>, hasUnindexedError: Bool) {
        let url = root.appending(path: "curves/\(uid)/\(sourceID).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return ([:], nil, [], false) }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return ([:], "raw_plot_curve_unreadable", [], false)
        }
        if let expected = digest as? String, WebLibraryChartAssets.sha256Hex(of: data) != expected {
            return ([:], "raw_plot_curve_digest_mismatch", [], false)
        }
        guard let stored = obj as? [String: Any],
              (stored["schema"] as? String) == curvesSchema else {
            return ([:], "raw_plot_curve_unreadable", [], false)
        }
        guard (stored["sampleUID"] as? String) == uid,
              (stored["sourceID"] as? String) == sourceID else {
            return ([:], "raw_plot_curve_identity_mismatch", [], false)
        }
        guard let rawCurves = stored["curves"] as? [Any] else {
            return ([:], "raw_plot_curve_unreadable", [], false)
        }
        var out: [String: [String: Any]] = [:]
        var seenIDs: Set<String> = []
        var badIDs: Set<String> = []
        var hasUnindexed = false
        for item in rawCurves {
            guard let curve = item as? [String: Any],
                  let cid = curve["id"] as? String, !cid.isEmpty else {
                hasUnindexed = true
                continue
            }
            if seenIDs.contains(cid) {
                out.removeValue(forKey: cid)
                badIDs.insert(cid)
                continue
            }
            seenIDs.insert(cid)
            guard let x = curve["x"] as? [Any], let y = curve["y"] as? [Any], x.count == y.count else {
                badIDs.insert(cid)
                continue
            }
            var entry: [String: Any] = ["x": x, "y": y]
            if let mrRaw = curve["mr"], !(mrRaw is NSNull) {
                guard let mr = mrRaw as? [Any], mr.count == x.count else {
                    badIDs.insert(cid)
                    continue
                }
                entry["mr"] = mr
            }
            out[cid] = entry
        }
        return (out, nil, badIDs, hasUnindexed)
    }

    private static func loopEntry(record: [String: Any], plot: [String: Any], test: String?) -> [String: Any]? {
        guard let loop = plot["loop"] as? [String: Any],
              let component = plot["component"] as? String else { return nil }
        let compNorm = component.lowercased()
        let harmonic = harmonicInt(plot["harmonic"])
        guard WebLibraryMeasuredKind.isSignalComponent(
            harmonic: harmonic, component: compNorm, signal: plot["signal"] as? String, test: nil
        ) else { return nil }
        var entry: [String: Any] = [
            "id": plotID(record: record, plot: plot),
            "harmonic": harmonic ?? NSNull(),
            "component": compNorm,
            "device": record["device"] ?? NSNull(),
            "temperatureK": resolvedTemperature(record: record, plot: plot) ?? NSNull(),
            "currentMA": plot["currentMA"] ?? NSNull(),
            "deltaR": loop["height"] ?? NSNull(),
            "unit": loop["unit"] ?? NSNull(),
            "ratio": loop["ratio"] ?? NSNull(),
            "centre": loop["centre"] ?? NSNull(),
            "measuredAt": record["measuredAt"] ?? NSNull(),
            "file": record["fileName"] ?? NSNull(),
            "review": [] as [Any],
            "origins": (plot["origins"] as? [String: Any]) ?? [:],
            "test": test ?? NSNull(),
        ]
        if let freq = finiteNumber(plot["frequencyHz"]), freq > 0 { entry["frequencyHz"] = freq }
        if let hcT = finiteNumber(loop["hcT"]) { entry["hcT"] = hcT }
        if let absent = loop["absent"], isTruthy(absent) { entry["absent"] = absent }
        return entry
    }

    private static func seriesEntry(record: [String: Any], plot: [String: Any], test: String?) -> [String: Any]? {
        guard let xQuantity = plot["xQuantity"] as? String,
              xQuantity != "position", xQuantity != "reciprocal" else { return nil }
        let compNorm = (plot["component"] as? String)?.lowercased()
        let harmonic = harmonicInt(plot["harmonic"])
        if let compNorm, !WebLibraryMeasuredKind.isSignalComponent(
            harmonic: harmonic, component: compNorm, signal: plot["signal"] as? String, test: nil
        ) {
            return nil
        }
        let signalName = plot["signal"] as? String
        let fileName = record["fileName"] as? String
        let geometry = WebLibraryMeasuredKind.channelGeometry(fileName: fileName ?? "", signal: signalName ?? "")
        var entry: [String: Any] = [
            "id": plotID(record: record, plot: plot),
            "test": test ?? NSNull(),
            "xQuantity": xQuantity,
            "signal": signalName ?? NSNull(),
            "harmonic": harmonic ?? NSNull(),
            "component": compNorm ?? NSNull(),
            "device": record["device"] ?? NSNull(),
            "temperatureK": resolvedTemperature(record: record, plot: plot) ?? NSNull(),
            "currentMA": plot["currentMA"] ?? NSNull(),
            "fieldT": plot["fieldT"] ?? NSNull(),
            "geometry": geometry ?? NSNull(),
            "measuredAt": record["measuredAt"] ?? NSNull(),
            "file": fileName ?? NSNull(),
            "review": [] as [Any],
            "origins": (plot["origins"] as? [String: Any]) ?? [:],
        ]
        if let freq = finiteNumber(plot["frequencyHz"]), freq > 0 { entry["frequencyHz"] = freq }
        if test == "rotation" {
            let plane = WebLibraryMeasuredKind.rotationPlane(method: record["method"] as? String, fileName: fileName)
            entry["plane"] = plane ?? "XY"
            if plane == nil { entry["planeDefaulted"] = true }
        }
        if let loop = plot["loop"] as? [String: Any] {
            entry["deltaR"] = loop["height"] ?? NSNull()
            entry["unit"] = loop["unit"] ?? NSNull()
            entry["ratio"] = loop["ratio"] ?? NSNull()
            entry["centre"] = loop["centre"] ?? NSNull()
            if let hcT = finiteNumber(loop["hcT"]) { entry["hcT"] = hcT }
            if let absent = loop["absent"], isTruthy(absent) { entry["absent"] = absent }
        }
        if let mrR0 = finiteNumber(plot["mrR0"]) { entry["mrR0"] = mrR0 }
        if let ivFit = plot["ivFit"] as? [String: Any],
           let slope = finiteNumber(ivFit["slope"]),
           let intercept = finiteNumber(ivFit["intercept"]) {
            entry["ivFit"] = ["slope": slope, "intercept": intercept]
        }
        return entry
    }

    private static func isTruthy(_ value: Any) -> Bool {
        if let b = value as? Bool { return b }
        if let s = value as? String { return !s.isEmpty }
        if let n = value as? NSNumber { return n.doubleValue != 0 }
        if let a = value as? [Any] { return !a.isEmpty }
        if let d = value as? [String: Any] { return !d.isEmpty }
        return false
    }

    private static func plotEntry(record: [String: Any], plot: [String: Any], test: String?, isBeside: Bool) -> [String: Any] {
        let sha = plot["sha256"] as? String ?? ""
        var entry: [String: Any] = [
            "id": plotID(record: record, plot: plot),
            "image": "images/\(sha.prefix(2))/\(sha).png",
            "method": (record["method"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown",
            "temperatureK": resolvedTemperature(record: record, plot: plot) ?? NSNull(),
            "device": record["device"] ?? NSNull(),
            "harmonic": plot["harmonic"] ?? NSNull(),
            "signal": plot["signal"] ?? NSNull(),
            "file": record["fileName"] ?? NSNull(),
            "review": [] as [Any],
            "test": test ?? NSNull(),
        ]
        if let segments = harmonicInt(plot["segments"]), segments > 1 {
            entry["part"] = [plot["segment"] ?? NSNull(), segments]
        }
        if isBeside { entry["beside"] = true }
        return entry
    }

    private static func plotOrderLessThan(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
        let lm = (lhs["method"] as? String ?? "").lowercased()
        let rm = (rhs["method"] as? String ?? "").lowercased()
        if lm != rm { return lm < rm }

        let lt = finiteNumber(lhs["temperatureK"])
        let rt = finiteNumber(rhs["temperatureK"])
        if (lt == nil) != (rt == nil) { return lt != nil }
        if let lt, let rt, lt != rt { return lt < rt }

        let ld = (lhs["device"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "~"
        let rd = (rhs["device"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "~"
        if ld != rd { return WebLibraryChartAssets.naturalLessThan(ld, rd) }

        let lf = lhs["file"] as? String ?? ""
        let rf = rhs["file"] as? String ?? ""
        if lf != rf { return lf < rf }

        let lPart = (lhs["part"] as? [Any]) ?? [0, 0]
        let rPart = (rhs["part"] as? [Any]) ?? [0, 0]
        let lp0 = harmonicInt(lPart.first) ?? 0
        let rp0 = harmonicInt(rPart.first) ?? 0
        if lp0 != rp0 { return lp0 < rp0 }
        let lp1 = harmonicInt(lPart.count > 1 ? lPart[1] : nil) ?? 0
        let rp1 = harmonicInt(rPart.count > 1 ? rPart[1] : nil) ?? 0
        if lp1 != rp1 { return lp1 < rp1 }

        let lh = harmonicInt(lhs["harmonic"]) ?? 0
        let rh = harmonicInt(rhs["harmonic"]) ?? 0
        if lh != rh { return lh < rh }

        let ls = lhs["signal"] as? String ?? ""
        let rs = rhs["signal"] as? String ?? ""
        return WebLibraryChartAssets.naturalLessThan(ls, rs)
    }

    static func collectRawPlots(
        libraryRoot: URL,
        uidToKey: [String: String]
    ) -> (samples: [String: [String: Any]], pictures: [String: URL], warnings: [[String: Any]]) {
        let root = libraryRoot.appending(path: "_spinlab/raw_plots")
        let indexRoot = root.appending(path: "index")
        let fm = FileManager.default
        var samples: [String: [String: Any]] = [:]
        var samplePlots: [String: [[String: Any]]] = [:]
        var pictures: [String: URL] = [:]
        var warnings: [[String: Any]] = []

        func warn(_ code: String, _ message: String, _ rel: String) {
            warnings.append(["code": code, "message": message, "asset_key": rel])
        }

        guard let uidDirs = try? fm.contentsOfDirectory(at: indexRoot, includingPropertiesForKeys: nil) else {
            return ([:], [:], [])
        }
        let sortedUIDDirs = uidDirs.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for uidDir in sortedUIDDirs {
            let uid = uidDir.lastPathComponent
            guard let jsonFiles = try? fm.contentsOfDirectory(at: uidDir, includingPropertiesForKeys: nil) else { continue }
            for path in jsonFiles.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let stem = path.deletingPathExtension().lastPathComponent
                let rel = "index/\(uid)/\(path.lastPathComponent)"
                guard let data = try? Data(contentsOf: path),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (record["schema"] as? String) == recordSchema,
                      (record["sampleUID"] as? String) == uid,
                      (record["sourceID"] as? String) == stem,
                      matches(uidRegex, uid) else {
                    warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", rel)
                    continue
                }
                guard uidToKey[uid] != nil else { continue }
                guard let rawPlotsRaw = record["plots"] else { continue }
                if rawPlotsRaw is NSNull { continue }
                guard let rawPlotsList = rawPlotsRaw as? [Any] else {
                    warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", rel)
                    continue
                }
                let siblingInfo: [(harmonic: Int?, component: String?, signal: String?)] = rawPlotsList.compactMap { item in
                    guard let p = item as? [String: Any] else { return nil }
                    return (
                        harmonic: harmonicInt(p["harmonic"]),
                        component: p["component"] as? String,
                        signal: p["signal"] as? String
                    )
                }
                let method = record["method"] as? String
                let fileName = record["fileName"] as? String
                for item in rawPlotsList {
                    guard let plot = item as? [String: Any] else {
                        warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", rel)
                        continue
                    }
                    let image = plot["image"] as? String ?? ""
                    let sha = plot["sha256"] as? String ?? ""
                    let sourceURL = root.appending(path: "images/\(uid)/\(stem)/\(image)")
                    let sourceRel = "images/\(uid)/\(stem)/\(image)"
                    guard matches(imageRegex, image), matches(shaRegex, sha), fm.fileExists(atPath: sourceURL.path) else {
                        warn("raw_plot_picture_missing", "A raw-value plot has no picture and is not published.", sourceRel)
                        continue
                    }
                    if pictures[sha] == nil { pictures[sha] = sourceURL }
                    let test = WebLibraryMeasuredKind.measuredKind(
                        method: method,
                        xQuantity: plot["xQuantity"] as? String,
                        fileName: fileName,
                        signal: plot["signal"] as? String
                    )
                    let isBeside = WebLibraryMeasuredKind.isBesidePlot(
                        plotHarmonic: harmonicInt(plot["harmonic"]),
                        plotComponent: plot["component"] as? String,
                        plotSignal: plot["signal"] as? String,
                        test: test,
                        siblingPlots: siblingInfo
                    )
                    samplePlots[uid, default: []].append(plotEntry(record: record, plot: plot, test: test, isBeside: isBeside))
                }
            }
        }
        for (uid, plots) in samplePlots {
            let sortedPlots = plots.sorted(by: plotOrderLessThan)
            samples[uid] = ["schema": webSchema, "sampleUID": uid, "plots": sortedPlots]
        }
        return (samples, pictures, warnings)
    }

    static func collectOverview(
        libraryRoot: URL,
        indexSamples: [[String: Any]],
        uidToKey: [String: String],
        diskSamples: [String: [String: Any]]
    ) -> (overview: [[String: Any]], curves: [String: [String: Any]], warnings: [[String: Any]]) {
        let root = libraryRoot.appending(path: "_spinlab/raw_plots")
        let fm = FileManager.default
        var overview: [[String: Any]] = []
        var curves: [String: [String: Any]] = [:]
        var warnings: [[String: Any]] = []
        var unverified = 0

        var facts: [String: [String: Any]] = [:]
        for sample in indexSamples {
            if let id = sample["id"] as? String { facts[id] = sample }
        }

        var orderedPairs: [(uid: String, key: String)] = []
        var seenUIDs: Set<String> = []
        for sample in indexSamples {
            guard let id = sample["id"] as? String else { continue }
            if let uid = uidToKey.first(where: { $0.value == id })?.key, !seenUIDs.contains(uid) {
                seenUIDs.insert(uid)
                orderedPairs.append((uid: uid, key: id))
            }
        }
        for (uid, key) in uidToKey where !seenUIDs.contains(uid) {
            orderedPairs.append((uid: uid, key: key))
        }

        for (uid, key) in orderedPairs {
            guard matches(uidRegex, uid), let sample = facts[key],
                  sample["deletedAt"] == nil || sample["deletedAt"] is NSNull else { continue }
            var loops: [[String: Any]] = []
            var series: [[String: Any]] = []
            var files: [String: Set<String>] = [:]
            var plotIDs: [String] = []
            var sourceFingerprints: [String: String] = [:]
            var newest = ""

            let uidDir = root.appending(path: "index/\(uid)")
            let jsonFiles = ((try? fm.contentsOfDirectory(at: uidDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            for path in jsonFiles {
                let stem = path.deletingPathExtension().lastPathComponent
                let rel = "index/\(uid)/\(path.lastPathComponent)"
                guard let data = try? Data(contentsOf: path),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (record["schema"] as? String) == recordSchema,
                      (record["sampleUID"] as? String) == uid,
                      (record["sourceID"] as? String) == stem else { continue }
                if let fp = record["fingerprint"] as? String { sourceFingerprints[stem] = fp }
                let rawPlotsList: [Any]
                if let raw = record["plots"], !(raw is NSNull) {
                    guard let arr = raw as? [Any] else {
                        warnings.append([
                            "code": "raw_plot_record_unreadable",
                            "message": "A raw-value plot record could not be read, so its plots are not published.",
                            "asset_key": rel,
                        ])
                        continue
                    }
                    rawPlotsList = arr
                } else {
                    rawPlotsList = []
                }
                let loaded = loadCurves(root: root, uid: uid, sourceID: stem, digest: record["curvesSHA256"])
                if !loaded.curves.isEmpty && (record["curvesSHA256"] == nil || record["curvesSHA256"] is NSNull) {
                    unverified += 1
                }
                let method = record["method"] as? String
                let fileName = record["fileName"] as? String
                var warnedIDs: Set<String> = []
                for item in rawPlotsList {
                    guard let plot = item as? [String: Any] else {
                        warnings.append([
                            "code": "raw_plot_record_unreadable",
                            "message": "A raw-value plot record could not be read, so its plots are not published.",
                            "asset_key": rel,
                        ])
                        continue
                    }
                    let test = WebLibraryMeasuredKind.measuredKind(
                        method: method,
                        xQuantity: plot["xQuantity"] as? String,
                        fileName: fileName,
                        signal: plot["signal"] as? String
                    )
                    files[test ?? "unknown", default: []].insert(stem)
                    plotIDs.append(plotID(record: record, plot: plot))
                    let mAt = record["measuredAt"] as? String ?? ""
                    if mAt > newest { newest = mAt }
                    let loop = loopEntry(record: record, plot: plot, test: test)
                    let ser = seriesEntry(record: record, plot: plot, test: test)
                    let pid = plot["id"] as? String ?? ""
                    if (loop != nil || ser != nil) && loaded.curves[pid] == nil {
                        if !warnedIDs.contains(pid) {
                            warnedIDs.insert(pid)
                            let code: String
                            if let curveErr = loaded.errorCode {
                                code = curveErr
                            } else if loaded.badIDs.contains(pid) || loaded.hasUnindexedError {
                                code = "raw_plot_curve_unreadable"
                            } else {
                                code = "raw_plot_curve_missing"
                            }
                            let message: String
                            switch code {
                            case "raw_plot_curve_identity_mismatch":
                                message = "A recorded loop curve file belongs to another Sample or Source and was rejected."
                            case "raw_plot_curve_digest_mismatch":
                                message = "A recorded loop curve file was changed after it was drawn; run raw-plots draw to rebuild it."
                            case "raw_plot_curve_unreadable":
                                message = "A recorded loop curve file could not be read or has an unexpected schema."
                            default:
                                message = "A recorded loop has no curve and is not on the overview page."
                            }
                            warnings.append(["code": code, "message": message, "asset_key": rel])
                        }
                        continue
                    }
                    if let loop, let pts = loaded.curves[pid] {
                        loops.append(loop)
                        var sampleCurves = curves[uid] ?? ["schema": curvesSchema, "sampleUID": uid, "curves": [String: Any]()]
                        var map = (sampleCurves["curves"] as? [String: Any]) ?? [:]
                        map[loop["id"] as? String ?? ""] = pts
                        sampleCurves["curves"] = map
                        curves[uid] = sampleCurves
                    }
                    if let ser, let pts = loaded.curves[pid] {
                        series.append(ser)
                        var sampleCurves = curves[uid] ?? ["schema": curvesSchema, "sampleUID": uid, "curves": [String: Any]()]
                        var map = (sampleCurves["curves"] as? [String: Any]) ?? [:]
                        map[ser["id"] as? String ?? ""] = pts
                        sampleCurves["curves"] = map
                        curves[uid] = sampleCurves
                    }
                }
            }

            var conditionGroups: [[String: Any]]?
            if !loops.isEmpty {
                let (groupDoc, groupError) = loadSampleGroups(root: root, uid: uid, expectedFingerprints: sourceFingerprints)
                if let groupDoc, let rawGroups = groupDoc["groups"] as? [Any] {
                    var built: [[String: Any]] = []
                    var byPlot: [String: [String: Any]] = [:]
                    for item in rawGroups {
                        guard let grp = item as? [String: Any], let groupID = grp["groupID"] as? String else { continue }
                        built.append([
                            "groupID": groupID,
                            "excitationGroupID": grp["excitationGroupID"] ?? NSNull(),
                            "temperatureK": grp["temperatureK"] ?? NSNull(),
                            "currentMA": grp["currentMA"] ?? NSNull(),
                            "frequencyHz": grp["frequencyHz"] ?? NSNull(),
                            "harmonics": (grp["harmonics"] as? [String: Any]) ?? [:],
                        ])
                        for gPID in (grp["plotIDs"] as? [String]) ?? [] {
                            byPlot[gPID] = grp
                        }
                    }
                    conditionGroups = built
                    for i in loops.indices {
                        if let pid = loops[i]["id"] as? String, let grp = byPlot[pid] {
                            loops[i]["conditionGroupID"] = grp["groupID"]
                            if let ex = grp["excitationGroupID"], !(ex is NSNull) { loops[i]["excitationGroupID"] = ex }
                            if let t = grp["temperatureK"], !(t is NSNull) { loops[i]["groupTemperatureK"] = t }
                            if let c = grp["currentMA"], !(c is NSNull) { loops[i]["groupCurrentMA"] = c }
                            if let f = grp["frequencyHz"], !(f is NSNull) { loops[i]["groupFrequencyHz"] = f }
                        }
                    }
                    for i in series.indices {
                        if let pid = series[i]["id"] as? String, let grp = byPlot[pid] {
                            series[i]["conditionGroupID"] = grp["groupID"]
                            if let ex = grp["excitationGroupID"], !(ex is NSNull) { series[i]["excitationGroupID"] = ex }
                            if let t = grp["temperatureK"], !(t is NSNull) { series[i]["groupTemperatureK"] = t }
                            if let c = grp["currentMA"], !(c is NSNull) { series[i]["groupCurrentMA"] = c }
                            if let f = grp["frequencyHz"], !(f is NSNull) { series[i]["groupFrequencyHz"] = f }
                        }
                    }
                } else if let groupError {
                    let msg = groupError == "raw_plot_groups_missing"
                        ? "Swift condition groups are missing; run raw-plots draw to rebuild them."
                        : "Swift condition groups are stale or unreadable; run raw-plots draw to rebuild them."
                    warnings.append(["code": groupError, "message": msg, "asset_key": "groups/\(uid).json"])
                }
            }

            let diskEntry = diskSamples[uid] ?? [:]
            let starred = (diskEntry["starred"] as? Bool) == true
            let paused = (diskEntry["paused"] as? Bool) == true
            let needAngles = (diskEntry["needAngles"] as? Bool) == true
            if !files.isEmpty || starred || paused || needAngles {
                var testsMap: [String: Int] = [:]
                for (name, names) in files { testsMap[name] = names.count }
                let stamp = String(WebLibraryChartAssets.sha256Hex(of: Data(plotIDs.sorted().joined(separator: "\n").utf8)).prefix(12))
                var sampleObj: [String: Any] = [
                    "uid": uid,
                    "id": key,
                    "name": (sample["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key,
                    "batch": sample["batchId"] ?? NSNull(),
                    "loops": loops,
                    "series": series,
                    "tests": testsMap,
                    "newest": newest,
                    "stamp": stamp,
                ]
                if let conditionGroups { sampleObj["conditionGroups"] = conditionGroups }
                if starred { sampleObj["starred"] = true }
                if paused { sampleObj["paused"] = true }
                if needAngles { sampleObj["needAngles"] = true }
                overview.append(sampleObj)
            }
        }
        if unverified > 0 {
            warnings.append([
                "code": "raw_plot_curves_unverified",
                "message": "Curve files drawn before their digest was recorded cannot be verified; run raw-plots draw to rebuild them.",
                "value": unverified,
            ])
        }
        return (overview, curves, warnings)
    }

    static func rawPlotLimits(count: Int) -> (warnings: [[String: Any]], errors: [[String: Any]]) {
        if count > failRawPlotCount {
            return ([], [[
                "code": "raw_plot_count_fail",
                "message": "The raw-value plots exceed what the site can hold.",
                "value": count,
                "limit": failRawPlotCount,
            ]])
        }
        if count > warnRawPlotCount {
            return ([[
                "code": "raw_plot_count_warn",
                "message": "The raw-value plots come close to what the site can hold.",
                "value": count,
                "limit": warnRawPlotCount,
            ]], [])
        }
        return ([], [])
    }

    static func writeRawPlots(outputDir: URL, samples: [String: [String: Any]], pictures: [String: URL]) throws -> Int {
        let fm = FileManager.default
        let target = outputDir.appending(path: outputName, directoryHint: .isDirectory)
        if samples.isEmpty {
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            return 0
        }
        var added = 0
        for (sha, sourceURL) in pictures {
            let dest = target.appending(path: "images/\(sha.prefix(2))/\(sha).png")
            if fm.fileExists(atPath: dest.path),
               let existing = try? Data(contentsOf: dest),
               WebLibraryChartAssets.sha256Hex(of: existing) == sha {
                continue
            }
            let data = try Data(contentsOf: sourceURL)
            guard WebLibraryChartAssets.sha256Hex(of: data) == sha else {
                throw NSError(
                    domain: "WebLibraryExport",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "the picture \(sourceURL.lastPathComponent) of a raw-value plot is not the one its record names"]
                )
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partial = dest.appendingPathExtension("partial")
            try data.write(to: partial)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: partial, to: dest)
            added += 1
        }
        let samplesDir = target.appending(path: "samples", directoryHint: .isDirectory)
        try fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
        for (uid, payload) in samples {
            try WebLibrarySnapshotExporter.writePrettyJSON(payload, to: samplesDir.appending(path: "\(uid).json"))
        }
        let imagesDir = target.appending(path: "images", directoryHint: .isDirectory)
        if let enumerator = fm.enumerator(at: imagesDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let fileURL as URL in enumerator {
                let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                if isFile {
                    let stem = fileURL.deletingPathExtension().lastPathComponent
                    if pictures[stem] == nil { try? fm.removeItem(at: fileURL) }
                }
            }
        }
        if let existingSamples = try? fm.contentsOfDirectory(at: samplesDir, includingPropertiesForKeys: nil) {
            for url in existingSamples where url.pathExtension == "json" {
                let stem = url.deletingPathExtension().lastPathComponent
                if samples[stem] == nil { try? fm.removeItem(at: url) }
            }
        }
        return added
    }

    static func writeOverview(outputDir: URL, overview: [[String: Any]], curves: [String: [String: Any]], libraryID: String?) throws {
        let fm = FileManager.default
        let target = outputDir.appending(path: outputName, directoryHint: .isDirectory)
        let overviewURL = target.appending(path: "overview.json")
        let curvesDir = target.appending(path: "curves", directoryHint: .isDirectory)
        if overview.isEmpty {
            try? fm.removeItem(at: overviewURL)
            try? fm.removeItem(at: curvesDir)
            return
        }
        let overviewDoc: [String: Any] = [
            "schema": overviewSchema,
            "libraryId": libraryID ?? NSNull(),
            "samples": overview,
        ]
        try WebLibrarySnapshotExporter.writeCompactJSON(overviewDoc, to: overviewURL)
        try fm.createDirectory(at: curvesDir, withIntermediateDirectories: true)
        for (uid, payload) in curves {
            try WebLibrarySnapshotExporter.writeCompactJSON(payload, to: curvesDir.appending(path: "\(uid).json"))
        }
        if let existingCurves = try? fm.contentsOfDirectory(at: curvesDir, includingPropertiesForKeys: nil) {
            for url in existingCurves where url.pathExtension == "json" {
                let stem = url.deletingPathExtension().lastPathComponent
                if curves[stem] == nil { try? fm.removeItem(at: url) }
            }
        }
    }
}
