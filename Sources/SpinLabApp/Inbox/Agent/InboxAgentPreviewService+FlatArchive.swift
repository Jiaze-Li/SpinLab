import Foundation

/// Where a measurement goes in the personal archive (#563, #567):
/// `<type folder>/<batch face>/<device>/…`, each folder an existing one when there is one.
/// A flat file keeps its name; a measurement that sits in an instrument output folder (`PPMS_<time>/` with its
/// companion files and `details/`) keeps that folder and everything in it unchanged below the device folder.
/// An input already laid out as `<type>/<batch face>/<device>/…` keeps that layout.
extension InboxAgentPreviewService {
    /// The archive path of an input file below `destination`: its instrument output folder and what is inside it
    /// stay as they are. A folder that already starts with the destination (an input laid out by the archive's
    /// own convention) adds nothing twice.
    static func placedPath(of path: String, folder: String, destination: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let folderParts = folder == "." ? [] : folder.split(separator: "/").map(String.init)
        let destParts = destination.split(separator: "/").map(String.init)
        // A folder that spells (loosely) the destination, or the start of it, adds nothing: "3W/PN999_110" in
        // front of destination "3w/PN999 110/0deg" is the same place, never a second "PN999 110" below it.
        let shared = zip(folderParts, destParts).prefix { looseKey($0) == looseKey($1) }.count
        if shared > 0, shared == min(folderParts.count, destParts.count) {
            return (destParts + parts.dropFirst(shared)).joined(separator: "/")
        }
        let keep = folderParts.isEmpty ? parts : Array(parts.dropFirst(folderParts.count - 1))
        return (destParts + keep).joined(separator: "/")
    }

    static let pendingPlan = InboxAgentPreview.ArchivePlan(
        plan: "pending", destination: nil,
        detail: "The measurement type, sample or device is not settled yet, so there is no archive destination. The files stay in the input folder."
    )

    /// Settles the destination of one flat measurement, asking about whatever the rule and the archive cannot settle.
    func placeByRule(
        _ book: inout QuestionBook, measurement m: inout InboxAgentPreview.Measurement, archive: InboxAgentArchivePlanner,
        library: LoadedLibrary, answers: InboxAgentAnswers?
    ) {
        func pending(_ why: String) {
            m.personalArchive = .init(plan: "pending", destination: nil, detail: why)
        }
        guard let workflowID = m.workflow.value.flatMap({ draftBuilder.canonicalWorkflowID(from: $0) }) else {
            return pending("The measurement type is not settled yet.")
        }
        guard let uid = m.sample.sampleUID, let sample = library.sample(uid: uid) else {
            return pending("The sample is not settled yet.")
        }
        func ask(_ question: InboxAgentPreview.Question) -> InboxAgentPreview.Value? {
            let answer = book.ask(question, for: &m, answers: answers) { Self.safeFolderName($0.archiveFolder) != nil }
            if answer?.skip == true { m.status = "skipped"; return nil }
            guard let name = Self.safeFolderName(answer?.archiveFolder) else { return nil }
            return .init(value: name, source: "answer", rule: nil)
        }
        func existing(_ names: [String], matching wanted: [String]) -> [String] {
            let keys = Set(wanted.map(Self.looseKey))
            return names.filter { keys.contains(Self.looseKey($0)) }
        }

        // 1. The measurement type's folder at the archive root.
        let definition = draftBuilder.workflowDefinitions.first { $0.id == workflowID }
        let rootFolders = archive.subfolders(at: "")
        let typeMatches = existing(rootFolders, matching: [workflowID, definition?.displayName ?? workflowID])
        let type: InboxAgentPreview.Value
        if typeMatches.count == 1 {
            type = .init(value: typeMatches[0], source: "folder", rule: nil)
        } else {
            let why = typeMatches.isEmpty
                ? "No folder of the personal archive matches the measurement type \(workflowID)."
                : "Several archive folders match the measurement type \(workflowID)."
            guard let answered = ask(.init(
                id: "archive-type:\(workflowID.lowercased())", kind: "archiveTypeFolder", subject: workflowID, why: why,
                measurementIDs: [], accepts: ["archiveFolder", "skip"],
                candidates: (typeMatches.isEmpty ? rootFolders : typeMatches).map { .init(value: $0, label: $0) }
            )) else { return pending("The archive folder for the measurement type is not settled yet.") }
            type = answered
        }
        let typePath = type.value ?? ""

        // 2. The sample's folder: batch and crystal face, as the Library names the sample. A batch ID that names
        //    several identifiers ("PN108/SRO3", #637) fits a folder of any of them; a new folder takes the first.
        let facet = Self.facet(of: sample.substrateDisplay)
        let batchNames = Self.batchNames(of: sample.batchId)
        let batchKeys = batchNames.map(Self.tokens)
        let siblings = archive.subfolders(at: typePath)
        let sampleFolder: InboxAgentPreview.Value
        let reused = siblings.filter { name in
            let tokens = Self.tokens(name)
            return facet.map { facet in batchKeys.contains { tokens.starts(with: $0 + Self.tokens(facet)) } } ?? false
        }
        let newName = facet.flatMap { facet in batchNames.first.flatMap { Self.safeFolderName("\($0) \(facet)") } }
        if reused.count == 1 {
            sampleFolder = .init(value: reused[0], source: "folder", rule: nil)
        } else if reused.isEmpty, let newName {
            sampleFolder = .init(value: newName, source: "rule", rule: "Library sample \(sample.displayName): batch and crystal face")
        } else {
            let why = facet == nil
                ? "The Library sample \(sample.displayName) shows no crystal face, so its archive folder name cannot be made."
                : reused.isEmpty
                    ? "The batch ID \(sample.batchId) of the Library sample \(sample.displayName) cannot be an archive folder name."
                    : "Several archive folders already belong to \(sample.displayName)."
            let near = siblings.filter { name in batchKeys.contains { Self.tokens(name).starts(with: $0) } }
            let candidates = !reused.isEmpty ? reused : !near.isEmpty ? near : siblings
            guard let answered = ask(.init(
                id: "archive-sample:\(uid)", kind: "archiveSampleFolder", subject: sample.displayName, why: why,
                measurementIDs: [], accepts: ["archiveFolder", "skip"], candidates: candidates.map { .init(value: $0, label: $0) }
            )) else { return pending("The archive folder for the sample is not settled yet.") }
            sampleFolder = answered
        }
        let samplePath = typePath + "/" + (sampleFolder.value ?? "")

        // 3. The device, as the Inbox rule read it from the file name.
        let device: InboxAgentPreview.Value
        if let read = m.conditions["device"], let name = Self.safeFolderName(read.value) {
            let same = archive.subfolders(at: samplePath).filter { Self.looseKey($0) == Self.looseKey(name) }
            device = same.count == 1 ? .init(value: same[0], source: "folder", rule: nil) : .init(value: name, source: read.source, rule: read.rule)
        } else {
            guard let answered = ask(.init(
                id: "archive-device:\(m.analysisInput)", kind: "archiveDevice", subject: m.analysisInput,
                why: "No Rules Book rule reads a device from this file name, so its archive folder is not known.",
                measurementIDs: [], accepts: ["archiveFolder", "skip"],
                candidates: archive.subfolders(at: samplePath).map { .init(value: $0, label: $0) }
            )) else { return pending("The device folder is not settled yet.") }
            device = answered
        }

        let destination = samplePath + "/" + (device.value ?? "")
        m.files = m.files.map { file in
            var placed = file
            placed.archivePath = Self.placedPath(of: file.path, folder: m.folder, destination: destination)
            return placed
        }
        var plan = archive.plan(for: m.files, folder: destination)
        plan.segments = .init(typeFolder: type, sampleFolder: sampleFolder, deviceFolder: device)
        m.personalArchive = plan
    }

    /// The batch names a Library batch ID gives, in order: each identifier of a cell such as "PN108/SRO3" (the same
    /// reading as the Registry's), or the whole ID when it names none.
    static func batchNames(of batchId: String) -> [String] {
        let names = RegistryIdentifierCell.parse(batchId).identifiers.map(\.raw)
        return names.isEmpty ? [batchId] : names
    }

    /// A single safe folder name: no separators, not hidden, not "." or "..".
    static func safeFolderName(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.count <= 120,
              !name.hasPrefix("."), !name.contains("/"), !name.contains(":"), !name.contains("\0") else { return nil }
        return name
    }

    /// Letters and digits only, lowercased: "3w", "3W" and "3-w" are the same folder.
    static func looseKey(_ name: String) -> String { tokens(name).joined() }

    static func tokens(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// The crystal face written in brackets in the substrate: "STO(001)" gives "001".
    static func facet(of substrate: String) -> String? {
        guard let open = substrate.firstIndex(of: "("), let close = substrate[open...].firstIndex(of: ")") else { return nil }
        let inner = substrate[substrate.index(after: open)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
        return safeFolderName(inner)
    }
}
