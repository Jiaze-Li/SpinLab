import Foundation
import SpinLabCore

/// Cloudflare Access service token the desktop uses to collect phone submissions.
struct PhoneAccessToken: Equatable, Sendable {
    var clientId: String
    var clientSecret: String
}

protocol PhoneAccessTokenProviding {
    /// nil when the token has not been set up (or cannot be read).
    func token() -> PhoneAccessToken?
}

/// Reads the token from the macOS Keychain (two generic passwords under one service name).
///
/// The only read is through Apple's own `security` tool, which is on the item's access list and always allowed.
/// SpinLab never reads the item itself: the Keychain recognises a locally signed app by the hash of one build, so
/// after every rebuild a direct read opens the login-password dialog. When the tool gives no answer (missing
/// item, or a very busy Mac) there is no token for this attempt; the callers say so or try again later.
struct KeychainPhoneAccessTokenStore: PhoneAccessTokenProviding {
    static let service = "SpinLab.WebLibraryAccess"
    static let clientIdAccount = "client-id"
    static let clientSecretAccount = "client-secret"
    /// A stuck tool must never freeze the app.
    static let toolTimeoutSeconds: Double = 5

    /// Takes an account name and returns its trimmed value, or nil.
    var readViaSecurityTool: (String) -> String? = KeychainPhoneAccessTokenStore.readWithSecurityTool
    var isIsolated: () -> Bool = { IsolatedLaunch.active != nil }

    func token() -> PhoneAccessToken? {
        guard !isIsolated() else { return nil }
        guard let id = readViaSecurityTool(Self.clientIdAccount),
              let secret = readViaSecurityTool(Self.clientSecretAccount),
              !id.isEmpty, !secret.isEmpty else { return nil }
        return PhoneAccessToken(clientId: id, clientSecret: secret)
    }

    /// Only the service and account names are on the command line; the value comes back on stdout and is never logged.
    static func readWithSecurityTool(account: String) -> String? {
        guard IsolatedLaunch.active == nil else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        if finished.wait(timeout: .now() + toolTimeoutSeconds) == .timedOut {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One submission waiting in the cloud. `fields` is nil when the stored content cannot be read.
struct PendingPhoneSample: Equatable, Sendable {
    var submissionId: String
    var fields: NewSampleFields?
    /// Present for Growth-contract submissions (`kind` in `fields`); nil for the legacy New Sample payload.
    var envelope: PhoneGrowthEnvelope? = nil
}

enum PhonePickupTransportError: LocalizedError, Equatable {
    case isolatedLaunchDisabled
    case notAuthorized
    case unexpectedResponse(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .isolatedLaunchDisabled:
            return "Production phone intake is disabled in isolated test mode."
        case .notAuthorized:
            return "The web library refused the pickup token (not signed in or token invalid)."
        case let .unexpectedResponse(reason):
            return "Unexpected response from the web library: \(reason)"
        case let .network(reason):
            return "Could not reach the web library: \(reason)"
        }
    }
}

protocol PendingSampleTransport {
    func fetchPending() async throws -> [PendingPhoneSample]
    func markReceived(submissionId: String) async throws
}

/// Talks to `/api/samples` on the web library through Cloudflare Access with the service token.
struct URLSessionPendingSampleTransport: PendingSampleTransport {
    static let defaultSiteURL = URL(string: "https://spinlab-web-library.pages.dev")!

    var siteURL: URL = Self.defaultSiteURL
    var token: PhoneAccessToken
    var session: URLSession = .shared
    var isIsolated: @Sendable () -> Bool = { IsolatedLaunch.active != nil }

    private struct ListResponse: Decodable {
        struct Item: Decodable {
            var submissionId: String
            var fields: NewSampleFields?
            var envelope: PhoneGrowthEnvelope?

            enum CodingKeys: String, CodingKey { case submissionId = "submission_id", fields }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                submissionId = try c.decode(String.self, forKey: .submissionId)
                fields = try? c.decode(NewSampleFields.self, forKey: .fields)
                if let raw = try? c.decode(AnyJSON.self, forKey: .fields), JSONSerialization.isValidJSONObject(raw.value),
                   let data = try? JSONSerialization.data(withJSONObject: raw.value) {
                    envelope = PhoneGrowthEnvelope.decode(fromFields: data)
                }
            }
        }
        var submissions: [Item]
    }

    func fetchPending() async throws -> [PendingPhoneSample] {
        let data: Data
        do {
            data = try await send(path: "api/desktop/samples", method: "GET", body: nil)
        } catch PhonePickupTransportError.unexpectedResponse(let msg) where msg == "status 404" {
            data = try await send(path: "api/samples", method: "GET", body: nil)
        }
        do {
            let list = try JSONDecoder().decode(ListResponse.self, from: data)
            return list.submissions.map { PendingPhoneSample(submissionId: $0.submissionId, fields: $0.fields, envelope: $0.envelope) }
        } catch {
            throw PhonePickupTransportError.unexpectedResponse("the pending list could not be read")
        }
    }

    func markReceived(submissionId: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["submission_id": submissionId])
        do {
            _ = try await send(path: "api/desktop/samples", method: "PUT", body: body)
        } catch PhonePickupTransportError.unexpectedResponse(let msg) where msg == "status 404" {
            _ = try await send(path: "api/samples", method: "PUT", body: body)
        }
    }

    private func send(path: String, method: String, body: Data?) async throws -> Data {
        guard !isIsolated() else {
            throw PhonePickupTransportError.isolatedLaunchDisabled
        }
        var request = URLRequest(url: siteURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(token.clientId, forHTTPHeaderField: "CF-Access-Client-Id")
        request.setValue(token.clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw PhonePickupTransportError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PhonePickupTransportError.unexpectedResponse("no HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw PhonePickupTransportError.notAuthorized
        }
        // A refused token is redirected to the login page, which answers 200 with HTML: never trust that.
        let sameHost = http.url?.host == siteURL.host
        let isJSON = (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("json")
        guard http.statusCode == 200, sameHost, isJSON else {
            if !sameHost { throw PhonePickupTransportError.notAuthorized }
            throw PhonePickupTransportError.unexpectedResponse("status \(http.statusCode)")
        }
        return data
    }
}

/// Any JSON value, only used to hand `fields` on to `PhoneGrowthEnvelope.decode`.
struct AnyJSON: Decodable {
    let value: Any
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = NSNull() }
        else if let v = try? c.decode(Bool.self) { value = v }
        else if let v = try? c.decode(Double.self) { value = v }
        else if let v = try? c.decode(String.self) { value = v }
        else if let v = try? c.decode([AnyJSON].self) { value = v.map(\.value) }
        else { value = try c.decode([String: AnyJSON].self).mapValues(\.value) }
    }
}

struct PhonePickupSummary: Equatable {
    var created = 0
    /// Phone operations of any kind saved in the Library by this pickup (journaled as applied).
    var applied = 0
    var appliedPlans = 0
    var needsLibraryPublish: Bool { applied > appliedPlans }
    /// Submissions left waiting because their content is invalid (listed with the reason).
    var rejected: [String] = []
    /// Submissions left waiting because the sample could not be saved.
    var failed: [String] = []
    /// Samples that were saved but could not be marked received (picked up again next time, skipped by id).
    var markFailures = 0
    var lastIndex: LibraryIndex?
    /// Growth submissions waiting for the user's confirmation or discard. They stay in the cloud queue.
    var held: [HeldPhoneSubmission] = []

    var message: String {
        var parts: [String] = []
        if created > 0 { parts.append("Collected \(created) phone sample\(created == 1 ? "" : "s").") }
        if !rejected.isEmpty { parts.append("Left waiting (invalid): \(rejected.joined(separator: "; ")).") }
        if !failed.isEmpty { parts.append("Left waiting (not saved): \(failed.joined(separator: "; ")).") }
        if !held.isEmpty { parts.append("\(held.count) phone submission\(held.count == 1 ? "" : "s") need\(held.count == 1 ? "s" : "") your confirmation.") }
        if markFailures > 0 { parts.append("\(markFailures) could not be marked received; they will be skipped next time.") }
        return parts.isEmpty ? "No new phone samples." : parts.joined(separator: " ")
    }

    var hasProblems: Bool { !rejected.isEmpty || !failed.isEmpty || markFailures > 0 || !held.isEmpty }
}

enum PhoneSamplePickup {
    /// An edit of the Library's Research Plan (`ResearchPlanStore`): the one kind that changes nothing on the published site.
    static let researchPlanKind = "researchPlanSet"

    /// The sample's permanent id is its submission id (random, made when the phone form opened) with
    /// the library's `smp_` prefix; nothing else is mixed in (K1, K2).
    static func sampleUID(forSubmission submissionId: String) -> String {
        SampleIdentityRule.uid(forSubmissionId: submissionId)
    }

    /// Collects every waiting submission. Each one goes through the same atomic creation path as the
    /// desktop New Sample window, with the submission id as the sample id (K1/K4), so a repeated
    /// pickup finds the sample already there and creates nothing. A submission is marked received
    /// only after its sample exists; any failure leaves it waiting and never blocks the others.
    static func pickUp(
        transport: any PendingSampleTransport,
        choices: NativeSampleSubstrateChoices,
        knownSampleIDs: () -> Set<String> = { [] },
        applyGrowth: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)? = nil,
        create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome
    ) async throws -> PhonePickupSummary {
        var summary = PhonePickupSummary()
        // Ids already in the Library, read once and only when there is something to create, so a retry
        // after a partial failure does not report earlier samples as newly collected.
        var known: Set<String>?
        for item in try await transport.fetchPending() {
            if let envelope = item.envelope {
                // Growth-contract submission: one atomic apply; replays are no-ops, so re-sends are safe.
                guard let applyGrowth else {
                    summary.failed.append("\(item.submissionId): Growth submissions need a V2 Library")
                    continue
                }
                switch applyGrowth(item.submissionId, envelope) {
                case let .applied(created, index):
                    if known != nil && created > 0 { known = nil }
                    summary.created += created
                    summary.applied += 1
                    if let index { summary.lastIndex = index }
                    do { try await transport.markReceived(submissionId: item.submissionId) } catch { summary.markFailures += 1 }
                case let .held(reason):
                    summary.held.append(HeldPhoneSubmission(submissionId: item.submissionId, envelope: envelope, reason: reason))
                case let .failed(message):
                    summary.failed.append("\(item.submissionId): \(message)")
                }
                continue
            }
            guard let fields = item.fields else {
                summary.rejected.append("\(item.submissionId): content could not be read")
                continue
            }
            let drafts: [CreateNativeSampleDraft]
            switch fields.makeDrafts(sampleUID: sampleUID(forSubmission: item.submissionId), choices: choices) {
            case let .success(value):
                drafts = value
            case let .failure(error):
                summary.rejected.append("\(item.submissionId): \(error.localizedDescription)")
                continue
            }
            // One sample per substrate. Each has its own stable id, so a retry after a partial failure
            // finds the ones already saved and only creates the rest.
            var allSaved = true
            for draft in drafts {
                if known == nil { known = knownSampleIDs() }
                switch create(draft) {
                case let .failure(error):
                    summary.failed.append("\(item.submissionId): \(error.localizedDescription)")
                    allSaved = false
                case let .success(_, _, index):
                    if known?.insert(draft.sampleUID).inserted ?? true { summary.created += 1 }
                    summary.lastIndex = index
                }
            }
            guard allSaved else { continue }
            summary.applied += 1
            do {
                try await transport.markReceived(submissionId: item.submissionId)
            } catch {
                summary.markFailures += 1
            }
        }
        return summary
    }

    /// Collects unified `/api/desktop/ops` operations with permanent compact idempotency (`PhoneOpsJournal`),
    /// `target_library_id` verification, and write-before-ACK crash safety.
    ///
    /// Every kind goes through one table (`applyOperation`) and ends in one `PhoneOpOutcome`, which `finish`
    /// turns into the same journal entry and acknowledgement: applied and rejected are journaled before the
    /// ACK; held is shown and acknowledged as held; failed stays waiting and is reported. A kind this Desktop
    /// does not know is held visibly, never skipped.
    static func pickUpOperations(
        transport: any PhoneOperationTransport,
        rootURL: URL,
        libraryStore: LibraryStore,
        libraryId: String,
        lease: LibraryWriteLease = .shared,
        stopReason: () -> String? = { nil },
        choices: NativeSampleSubstrateChoices,
        knownSampleIDs: () -> Set<String> = { [] },
        applyGrowth: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)? = nil,
        create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome
    ) async throws -> PhonePickupSummary {
        var summary = PhonePickupSummary()
        var known: Set<String>?
        var journal = try PhoneOpsJournal.load(rootURL: rootURL)
        let sink = PhoneOpOutcomeSink(transport: transport, rootURL: rootURL, libraryStore: libraryStore)

        for op in try await transport.fetchOperations(statuses: ["accepted", "held"]) {
            // Crash-safe replay & post-retention protection: if already terminal in local journal, never re-mutate.
            if let recorded = journal.entries[op.operationId], recorded.isTerminal {
                await sink.replay(op, recorded: recorded, summary: &summary)
                continue
            }
            // Library identity guard: hold operations targeting a different Library.
            if op.targetLibraryId != libraryId {
                let reason = PhoneHoldReason.targetInvalid(
                    "Submission targets a different Library (\(op.targetLibraryId); current is \(libraryId))."
                )
                await sink.surfaceHeld(
                    HeldPhoneSubmission(submissionId: op.operationId, envelope: op.growthEnvelope, reason: reason, unifiedOperation: op),
                    op: op, reasonCode: "library_id_mismatch", summary: &summary
                )
                continue
            }
            if let reason = stopReason() {
                summary.failed.append(reason)
                break
            }
            let outcome = await applyOperation(
                op, rootURL: rootURL, libraryStore: libraryStore, lease: lease, transport: transport, choices: choices,
                knownSampleIDs: knownSampleIDs, applyGrowth: applyGrowth, create: create, known: &known, summary: &summary
            )
            await sink.finish(op, outcome, journal: &journal, summary: &summary)
        }
        return summary
    }

    /// The one table from operation kind to its applier.
    private static func applyOperation(
        _ op: PhonePendingOperation,
        rootURL: URL,
        libraryStore: LibraryStore,
        lease: LibraryWriteLease,
        transport: any PhoneOperationTransport,
        choices: NativeSampleSubstrateChoices,
        knownSampleIDs: () -> Set<String>,
        applyGrowth: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)?,
        create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome,
        known: inout Set<String>?,
        summary: inout PhonePickupSummary
    ) async -> PhoneOpOutcome {
        switch op.kind {
        case researchPlanKind:
            guard let envelope = op.envelope, envelope.schemaVersion == 1, envelope.kind == op.kind,
                  envelope.targetLibraryId == op.targetLibraryId, envelope.operationId == op.operationId,
                  let markdown = envelope.payload["markdown"]?.stringValue,
                  let raw = envelope.baseline?["revision"]?.stringValue, let base = Int(raw), String(base) == raw else {
                return .rejected(reasonCode: "invalid_plan", message: "Invalid Research Plan submission.")
            }
            do {
                switch try ResearchPlanStore(rootURL: rootURL).append(markdown, basedOn: base, lease: lease) {
                case .saved: return .applied()
                case .invalid: return .rejected(reasonCode: "invalid_plan", message: "Check Research Plan text and length.")
                case .stale: return .rejected(reasonCode: "stale_plan", message: "Research Plan changed. Reload and review your edit.")
                }
            } catch {
                return .failed("Research Plan: \(error.localizedDescription)")
            }
        case "newSample":
            if let envelope = op.growthEnvelope, let applyGrowth {
                return growthOutcome(op, envelope, applyGrowth(op.operationId, envelope), known: &known, summary: &summary)
            }
            return createNewSample(op, choices: choices, knownSampleIDs: knownSampleIDs, create: create, known: &known, summary: &summary)
        case "addLayer", "editGrowth":
            guard let envelope = op.growthEnvelope else { return unreadable(op) }
            guard let applyGrowth else {
                return .held(HeldPhoneSubmission(
                    submissionId: op.operationId, envelope: envelope,
                    reason: .targetInvalid("Growth submissions require a V2 Library."), unifiedOperation: op
                ))
            }
            return growthOutcome(op, envelope, applyGrowth(op.operationId, envelope), known: &known, summary: &summary)
        case "resultSet":
            return PhoneOpOutcome(op, PhoneResultApplier(rootURL: rootURL, store: libraryStore).apply(op: op, decision: .normal)) { sample in
                try LibraryResultService(libraryStore: libraryStore).markPhoneOpCloudAcked(sample: sample, operationId: op.operationId, rootURL: rootURL)
            }
        case "noteSet":
            return PhoneOpOutcome(op, PhoneNoteApplier(rootURL: rootURL, store: libraryStore).apply(op: op, decision: .normal)) { sample in
                try LibraryNoteService(libraryStore: libraryStore).markPhoneOpCloudAcked(sample: sample, operationId: op.operationId, rootURL: rootURL)
            }
        case PhoneStarApplier.kind:
            return PhoneStarApplier(rootURL: rootURL, store: libraryStore).apply(op)
        case PhoneAttachmentApplier.kind:
            return await PhoneAttachmentApplier(rootURL: rootURL, store: libraryStore).apply(op, transport: transport)
        default:
            return .held(HeldPhoneSubmission(
                submissionId: op.operationId, envelope: nil,
                reason: .invalidInput("This phone submission (\(op.kind)) needs a newer SpinLab. It keeps waiting in the cloud."),
                unifiedOperation: op
            ), reasonCode: "unsupported_kind")
        }
    }

    /// Content this Desktop cannot read may come from a newer phone page, so it waits visibly.
    private static func unreadable(_ op: PhonePendingOperation) -> PhoneOpOutcome {
        .held(HeldPhoneSubmission(
            submissionId: op.operationId, envelope: op.growthEnvelope,
            reason: .invalidInput("The content of this phone submission could not be read by this SpinLab version."),
            unifiedOperation: op
        ))
    }

    private static func growthOutcome(
        _ op: PhonePendingOperation, _ envelope: PhoneGrowthEnvelope, _ outcome: PhoneGrowthOutcome,
        known: inout Set<String>?, summary: inout PhonePickupSummary
    ) -> PhoneOpOutcome {
        switch outcome {
        case let .applied(created, index):
            if known != nil && created > 0 { known = nil }
            summary.created += created
            if let index { summary.lastIndex = index }
            return .applied()
        case let .held(reason):
            return .held(HeldPhoneSubmission(submissionId: op.operationId, envelope: envelope, reason: reason, unifiedOperation: op))
        case let .failed(message):
            return .failed(message)
        }
    }

    /// Plain New Sample fields: one sample per substrate through the desktop creation path.
    private static func createNewSample(
        _ op: PhonePendingOperation,
        choices: NativeSampleSubstrateChoices,
        knownSampleIDs: () -> Set<String>,
        create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome,
        known: inout Set<String>?,
        summary: inout PhonePickupSummary
    ) -> PhoneOpOutcome {
        guard let fields = op.newSampleFields else { return unreadable(op) }
        let drafts: [CreateNativeSampleDraft]
        switch fields.makeDrafts(sampleUID: sampleUID(forSubmission: op.operationId), choices: choices) {
        case let .success(made): drafts = made
        case let .failure(error):
            // Usually the Rules Book's substrate choices: it waits until they change or the user discards it.
            return .held(HeldPhoneSubmission(
                submissionId: op.operationId,
                envelope: PhoneGrowthEnvelope(kind: .newSample, batch: fields.batch, growthType: "-", growth: [:]),
                reason: .invalidInput(error.localizedDescription), unifiedOperation: op
            ))
        }
        var problems: [String] = []
        for draft in drafts {
            if known == nil { known = knownSampleIDs() }
            switch create(draft) {
            case let .failure(error):
                problems.append(error.localizedDescription)
            case let .success(_, _, index):
                if known?.insert(draft.sampleUID).inserted ?? true { summary.created += 1 }
                summary.lastIndex = index
            }
        }
        return problems.isEmpty ? .applied() : .failed(problems.joined(separator: "; "))
    }
}

/// One phone operation's result, the same for every kind.
enum PhoneOpOutcome {
    /// Saved in the Library. `afterAck` updates a kind's own record once the cloud knows.
    case applied(afterAck: (() throws -> Void)? = nil)
    /// Waits, visibly, for the user or for the Library to change. `reasonCode` overrides the hold reason's code.
    case held(HeldPhoneSubmission, reasonCode: String? = nil)
    /// Can never be applied; journaled and acknowledged so the phone shows why.
    case rejected(reasonCode: String, message: String)
    /// Not saved this time; it stays waiting in the cloud and is retried at the next pickup.
    case failed(String)
}

extension PhoneOpOutcome {
    init(_ op: PhonePendingOperation, _ outcome: PhoneResultOutcome, markAcked: @escaping (LibrarySample) throws -> Void) {
        switch outcome {
        case let .applied(sample, _), let .alreadyApplied(sample, _): self = .applied(afterAck: { try markAcked(sample) })
        case let .held(reason, detail):
            self = .held(HeldPhoneSubmission(submissionId: op.operationId, envelope: nil, reason: reason, unifiedOperation: op, resultDetail: detail))
        case let .rejected(code, message): self = .rejected(reasonCode: code, message: message)
        case let .failed(message): self = .failed(message)
        }
    }

    init(_ op: PhonePendingOperation, _ outcome: PhoneNoteOutcome, markAcked: @escaping (LibrarySample) throws -> Void) {
        switch outcome {
        case let .applied(sample, _), let .alreadyApplied(sample, _): self = .applied(afterAck: { try markAcked(sample) })
        case let .held(reason, detail):
            self = .held(HeldPhoneSubmission(submissionId: op.operationId, envelope: nil, reason: reason, unifiedOperation: op, noteDetail: detail))
        case let .rejected(code, message): self = .rejected(reasonCode: code, message: message)
        case let .failed(message): self = .failed(message)
        }
    }
}

/// Turns outcomes into journal entries and acknowledgements, the same way for every kind.
struct PhoneOpOutcomeSink {
    let transport: any PhoneOperationTransport
    let rootURL: URL
    let libraryStore: LibraryStore

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    func finish(_ op: PhonePendingOperation, _ outcome: PhoneOpOutcome, journal: inout PhoneOpsJournalFile, summary: inout PhonePickupSummary) async {
        switch outcome {
        case let .applied(afterAck):
            guard record(op, status: .applied, reasonCode: nil, message: nil, journal: &journal, summary: &summary) else { return }
            summary.applied += 1
            if op.kind == PhoneSamplePickup.researchPlanKind { summary.appliedPlans += 1 }
            if await ack(op, .applied, reasonCode: nil, message: "Saved in SpinLab.", appliedAt: journal.entries[op.operationId]?.recordedAt, summary: &summary) {
                do { try afterAck?() } catch { summary.failed.append("\(op.operationId): saved, but its local receipt was not updated: \(error.localizedDescription)") }
            }
        case let .held(held, reasonCode):
            await surfaceHeld(held, op: op, reasonCode: reasonCode, summary: &summary)
        case let .rejected(code, message):
            summary.rejected.append("\(op.operationId): \(message)")
            guard record(op, status: .rejected, reasonCode: code, message: message, journal: &journal, summary: &summary) else { return }
            _ = await ack(op, .rejected, reasonCode: code, message: message, appliedAt: nil, summary: &summary)
        case let .failed(message):
            summary.failed.append("\(op.operationId): \(message)")
        }
    }

    /// An operation already terminal in the journal: never re-applied, only acknowledged again.
    func replay(_ op: PhonePendingOperation, recorded: PhoneOpJournalEntry, summary: inout PhonePickupSummary) async {
        guard recorded.operationHash == op.operationHash else {
            _ = await ack(op, .rejected, reasonCode: "operation_id_hash_mismatch",
                          message: "Operation ID was already recorded with a different hash.", appliedAt: nil, summary: &summary,
                          journalAck: false)
            return
        }
        guard let status = PhoneOperationAckStatus(rawValue: recorded.status) else { return }
        _ = await ack(op, status, reasonCode: recorded.reasonCode, message: recorded.message, appliedAt: recorded.recordedAt, summary: &summary)
    }

    func surfaceHeld(_ held: HeldPhoneSubmission, op: PhonePendingOperation, reasonCode: String?, summary: inout PhonePickupSummary) async {
        summary.held.append(held)
        let code = reasonCode ?? held.reason.reasonCode
        guard op.status != "held" || op.receipt?.reasonCode != code else { return }
        do {
            try await transport.ackOperation(
                operationId: op.operationId, status: .held,
                receipt: PhoneOperationReceipt(reasonCode: code, message: held.reason.message, appliedAt: nil, desktopVersion: AppVersion.current)
            )
        } catch {
            summary.markFailures += 1
        }
    }

    /// Journals a terminal outcome before any ACK. A journal that cannot be written stops the ACK.
    private func record(
        _ op: PhonePendingOperation, status: PhoneOperationAckStatus, reasonCode: String?, message: String?,
        journal: inout PhoneOpsJournalFile, summary: inout PhonePickupSummary
    ) -> Bool {
        let entry = PhoneOpJournalEntry(
            operationId: op.operationId, operationHash: op.operationHash, kind: op.kind, status: status.rawValue,
            reasonCode: reasonCode, message: message, recordedAt: Self.now(), cloudAckedAt: nil
        )
        do {
            try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryStore)
            journal.entries[op.operationId] = entry
            return true
        } catch {
            summary.failed.append("\(op.operationId): \(error.localizedDescription)")
            return false
        }
    }

    private func ack(
        _ op: PhonePendingOperation, _ status: PhoneOperationAckStatus, reasonCode: String?, message: String?,
        appliedAt: String?, summary: inout PhonePickupSummary, journalAck: Bool = true
    ) async -> Bool {
        do {
            try await transport.ackOperation(
                operationId: op.operationId, status: status,
                receipt: PhoneOperationReceipt(reasonCode: reasonCode, message: message, appliedAt: appliedAt, desktopVersion: AppVersion.current)
            )
        } catch {
            summary.markFailures += 1
            return false
        }
        guard journalAck else { return true }
        do {
            try PhoneOpsJournal.markCloudAcked(rootURL: rootURL, operationId: op.operationId, ackedAt: Self.now(), libraryStore: libraryStore)
        } catch {
            summary.failed.append("\(op.operationId): acknowledged, but the local journal was not updated: \(error.localizedDescription)")
        }
        return true
    }
}
