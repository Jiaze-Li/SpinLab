import Foundation
import Security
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
/// The read goes through Apple's own `security` tool first. A rebuilt SpinLab has a new code hash, and the
/// Keychain re-asks for the login password for any app it does not recognise by hash; the tool is already on
/// the item's access list and always allowed, so rebuilds never prompt. Only if the tool route yields nothing
/// does it fall back to a direct Keychain read (which may prompt, as before).
struct KeychainPhoneAccessTokenStore: PhoneAccessTokenProviding {
    static let service = "SpinLab.WebLibraryAccess"
    static let clientIdAccount = "client-id"
    static let clientSecretAccount = "client-secret"
    /// A stuck tool must never freeze the app.
    static let toolTimeoutSeconds: Double = 5

    /// Both readers take an account name and return its trimmed value, or nil.
    var readViaSecurityTool: (String) -> String? = KeychainPhoneAccessTokenStore.readWithSecurityTool
    var readDirectly: (String) -> String? = KeychainPhoneAccessTokenStore.readWithKeychainAPI
    var isIsolated: () -> Bool = { IsolatedLaunch.active != nil }

    func token() -> PhoneAccessToken? {
        guard !isIsolated() else { return nil }
        guard let id = read(account: Self.clientIdAccount),
              let secret = read(account: Self.clientSecretAccount),
              !id.isEmpty, !secret.isEmpty else { return nil }
        return PhoneAccessToken(clientId: id, clientSecret: secret)
    }

    private func read(account: String) -> String? {
        if let value = readViaSecurityTool(account), !value.isEmpty { return value }
        return readDirectly(account)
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

    static func readWithKeychainAPI(account: String) -> String? {
        guard IsolatedLaunch.active == nil else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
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
    static func pickUpOperations(
        transport: any PhoneOperationTransport,
        rootURL: URL,
        libraryStore: LibraryStore,
        libraryId: String,
        choices: NativeSampleSubstrateChoices,
        knownSampleIDs: () -> Set<String> = { [] },
        applyGrowth: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)? = nil,
        create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome
    ) async throws -> PhonePickupSummary {
        var summary = PhonePickupSummary()
        var known: Set<String>?
        var journal = try PhoneOpsJournal.load(rootURL: rootURL)
        let iso = ISO8601DateFormatter()

        for op in try await transport.fetchOperations(statuses: ["accepted", "held"]) {
            // Crash-safe replay & post-retention protection: if already terminal in local journal, never re-mutate.
            if let recorded = journal.entries[op.operationId], recorded.isTerminal {
                if recorded.operationHash != op.operationHash {
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .rejected,
                            receipt: PhoneOperationReceipt(
                                reasonCode: "operation_id_hash_mismatch",
                                message: "Operation ID was already recorded with a different hash.",
                                appliedAt: nil,
                                desktopVersion: AppVersion.current
                            )
                        )
                    } catch {
                        summary.markFailures += 1
                    }
                    continue
                }
                if let ackStatus = PhoneOperationAckStatus(rawValue: recorded.status) {
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: ackStatus,
                            receipt: PhoneOperationReceipt(
                                reasonCode: recorded.reasonCode,
                                message: recorded.message,
                                appliedAt: recorded.recordedAt,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? PhoneOpsJournal.markCloudAcked(
                            rootURL: rootURL,
                            operationId: op.operationId,
                            ackedAt: iso.string(from: Date()),
                            libraryStore: libraryStore
                        )
                    } catch {
                        summary.markFailures += 1
                    }
                }
                continue
            }

            // Phase 1-3: newSample, addLayer, editGrowth, resultSet, noteSet.
            guard op.kind == "newSample" || op.kind == "addLayer" || op.kind == "editGrowth" || op.kind == "resultSet" || op.kind == "noteSet" else {
                continue
            }

            // Library identity guard: refuse/hold operations targeting a different Library.
            if op.targetLibraryId != libraryId {
                let reason = PhoneHoldReason.targetInvalid(
                    "Submission targets a different Library (\(op.targetLibraryId); current is \(libraryId))."
                )
                let fallbackEnvelope = op.growthEnvelope ?? PhoneGrowthEnvelope(
                    kind: PhoneGrowthEnvelope.Kind(rawValue: op.kind) ?? .newSample,
                    batch: op.newSampleFields?.batch ?? "-",
                    growthType: "-",
                    growth: [:]
                )
                summary.held.append(HeldPhoneSubmission(
                    submissionId: op.operationId,
                    envelope: fallbackEnvelope,
                    reason: reason,
                    unifiedOperation: op
                ))
                if op.status != "held" {
                    try? await transport.ackOperation(
                        operationId: op.operationId,
                        status: .held,
                        receipt: PhoneOperationReceipt(
                            reasonCode: "library_id_mismatch",
                            message: reason.message,
                            appliedAt: nil,
                            desktopVersion: AppVersion.current
                        )
                    )
                }
                continue
            }

            if op.kind == "resultSet" {
                let applier = PhoneResultApplier(rootURL: rootURL, store: libraryStore)
                switch applier.apply(op: op, decision: .normal) {
                case let .applied(sample, appliedAt), let .alreadyApplied(sample, appliedAt):
                    let appliedAtString = iso.string(from: appliedAt)
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .applied,
                            receipt: PhoneOperationReceipt(
                                reasonCode: nil,
                                message: "Saved in SpinLab.",
                                appliedAt: appliedAtString,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? LibraryResultService(libraryStore: libraryStore).markPhoneOpCloudAcked(
                            sample: sample,
                            operationId: op.operationId,
                            rootURL: rootURL
                        )
                    } catch {
                        summary.markFailures += 1
                    }
                case let .held(reason, detail):
                    let placeholder = PhoneGrowthEnvelope(kind: .newSample, batch: detail?.sampleUID ?? "-", growthType: "resultSet", growth: [:])
                    await recordAndSurfaceHeld(
                        op: op,
                        envelope: placeholder,
                        reason: reason,
                        resultDetail: detail,
                        transport: transport,
                        summary: &summary
                    )
                case let .rejected(reasonCode, message):
                    summary.rejected.append("\(op.operationId): \(message)")
                    let now = iso.string(from: Date())
                    let entry = PhoneOpJournalEntry(
                        operationId: op.operationId,
                        operationHash: op.operationHash,
                        kind: op.kind,
                        status: "rejected",
                        reasonCode: reasonCode,
                        message: message,
                        recordedAt: now,
                        cloudAckedAt: nil
                    )
                    try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryStore)
                    journal.entries[op.operationId] = entry
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .rejected,
                            receipt: PhoneOperationReceipt(
                                reasonCode: reasonCode,
                                message: message,
                                appliedAt: nil,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? PhoneOpsJournal.markCloudAcked(rootURL: rootURL, operationId: op.operationId, ackedAt: iso.string(from: Date()), libraryStore: libraryStore)
                    } catch {
                        summary.markFailures += 1
                    }
                case let .failed(message):
                    summary.failed.append("\(op.operationId): \(message)")
                }
                continue
            }

            if op.kind == "noteSet" {
                let applier = PhoneNoteApplier(rootURL: rootURL, store: libraryStore)
                switch applier.apply(op: op, decision: .normal) {
                case let .applied(sample, appliedAt), let .alreadyApplied(sample, appliedAt):
                    let appliedAtString = iso.string(from: appliedAt)
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .applied,
                            receipt: PhoneOperationReceipt(
                                reasonCode: nil,
                                message: "Saved in SpinLab.",
                                appliedAt: appliedAtString,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? LibraryNoteService(libraryStore: libraryStore).markPhoneOpCloudAcked(
                            sample: sample,
                            operationId: op.operationId,
                            rootURL: rootURL
                        )
                    } catch {
                        summary.markFailures += 1
                    }
                case let .held(reason, detail):
                    let placeholder = PhoneGrowthEnvelope(kind: .newSample, batch: detail?.sampleUID ?? "-", growthType: "noteSet", growth: [:])
                    await recordAndSurfaceHeld(
                        op: op,
                        envelope: placeholder,
                        reason: reason,
                        noteDetail: detail,
                        transport: transport,
                        summary: &summary
                    )
                case let .rejected(reasonCode, message):
                    summary.rejected.append("\(op.operationId): \(message)")
                    let now = iso.string(from: Date())
                    let entry = PhoneOpJournalEntry(
                        operationId: op.operationId,
                        operationHash: op.operationHash,
                        kind: op.kind,
                        status: "rejected",
                        reasonCode: reasonCode,
                        message: message,
                        recordedAt: now,
                        cloudAckedAt: nil
                    )
                    try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryStore)
                    journal.entries[op.operationId] = entry
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .rejected,
                            receipt: PhoneOperationReceipt(
                                reasonCode: reasonCode,
                                message: message,
                                appliedAt: nil,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? PhoneOpsJournal.markCloudAcked(rootURL: rootURL, operationId: op.operationId, ackedAt: iso.string(from: Date()), libraryStore: libraryStore)
                    } catch {
                        summary.markFailures += 1
                    }
                case let .failed(message):
                    summary.failed.append("\(op.operationId): \(message)")
                }
                continue
            }

            if op.kind == "newSample" {
                if let growthEnv = op.growthEnvelope, let applyGrowth {
                    switch applyGrowth(op.operationId, growthEnv) {
                    case let .applied(created, index):
                        if known != nil && created > 0 { known = nil }
                        summary.created += created
                        if let index { summary.lastIndex = index }
                        await recordAndAckApplied(
                            op: op,
                            rootURL: rootURL,
                            libraryStore: libraryStore,
                            transport: transport,
                            iso: iso,
                            journal: &journal,
                            summary: &summary
                        )
                    case let .held(reason):
                        await recordAndSurfaceHeld(
                            op: op,
                            envelope: growthEnv,
                            reason: reason,
                            transport: transport,
                            summary: &summary
                        )
                    case let .failed(message):
                        summary.failed.append("\(op.operationId): \(message)")
                    }
                    continue
                }

                // V1 New Sample path (or fallback when fields are plain NewSampleFields).
                guard let fields = op.newSampleFields else {
                    let msg = "content could not be read"
                    summary.rejected.append("\(op.operationId): \(msg)")
                    let now = iso.string(from: Date())
                    let entry = PhoneOpJournalEntry(
                        operationId: op.operationId,
                        operationHash: op.operationHash,
                        kind: op.kind,
                        status: "rejected",
                        reasonCode: "invalid_payload",
                        message: msg,
                        recordedAt: now,
                        cloudAckedAt: nil
                    )
                    try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryStore)
                    journal.entries[op.operationId] = entry
                    do {
                        try await transport.ackOperation(
                            operationId: op.operationId,
                            status: .rejected,
                            receipt: PhoneOperationReceipt(
                                reasonCode: "invalid_payload",
                                message: msg,
                                appliedAt: nil,
                                desktopVersion: AppVersion.current
                            )
                        )
                        try? PhoneOpsJournal.markCloudAcked(rootURL: rootURL, operationId: op.operationId, ackedAt: iso.string(from: Date()), libraryStore: libraryStore)
                    } catch {
                        summary.markFailures += 1
                    }
                    continue
                }

                let drafts: [CreateNativeSampleDraft]
                switch fields.makeDrafts(sampleUID: sampleUID(forSubmission: op.operationId), choices: choices) {
                case let .success(made): drafts = made
                case let .failure(error):
                    summary.rejected.append("\(op.operationId): \(error.localizedDescription)")
                    continue
                }
                var allSaved = true
                for draft in drafts {
                    if known == nil { known = knownSampleIDs() }
                    switch create(draft) {
                    case let .failure(error):
                        summary.failed.append("\(op.operationId): \(error.localizedDescription)")
                        allSaved = false
                    case let .success(_, _, index):
                        if known?.insert(draft.sampleUID).inserted ?? true { summary.created += 1 }
                        summary.lastIndex = index
                    }
                }
                guard allSaved else { continue }
                await recordAndAckApplied(
                    op: op,
                    rootURL: rootURL,
                    libraryStore: libraryStore,
                    transport: transport,
                    iso: iso,
                    journal: &journal,
                    summary: &summary
                )
                continue
            }

            // addLayer / editGrowth
            guard let growthEnv = op.growthEnvelope else {
                summary.rejected.append("\(op.operationId): content could not be read")
                continue
            }
            guard let applyGrowth else {
                let reason = PhoneHoldReason.targetInvalid("Growth submissions require a V2 Library.")
                await recordAndSurfaceHeld(op: op, envelope: growthEnv, reason: reason, transport: transport, summary: &summary)
                continue
            }
            switch applyGrowth(op.operationId, growthEnv) {
            case let .applied(created, index):
                if known != nil && created > 0 { known = nil }
                summary.created += created
                if let index { summary.lastIndex = index }
                await recordAndAckApplied(
                    op: op,
                    rootURL: rootURL,
                    libraryStore: libraryStore,
                    transport: transport,
                    iso: iso,
                    journal: &journal,
                    summary: &summary
                )
            case let .held(reason):
                await recordAndSurfaceHeld(op: op, envelope: growthEnv, reason: reason, transport: transport, summary: &summary)
            case let .failed(message):
                summary.failed.append("\(op.operationId): \(message)")
            }
        }
        return summary
    }

    private static func recordAndAckApplied(
        op: PhonePendingOperation,
        rootURL: URL,
        libraryStore: LibraryStore,
        transport: any PhoneOperationTransport,
        iso: ISO8601DateFormatter,
        journal: inout PhoneOpsJournalFile,
        summary: inout PhonePickupSummary
    ) async {
        let now = iso.string(from: Date())
        let entry = PhoneOpJournalEntry(
            operationId: op.operationId,
            operationHash: op.operationHash,
            kind: op.kind,
            status: "applied",
            reasonCode: nil,
            message: nil,
            recordedAt: now,
            cloudAckedAt: nil
        )
        do {
            try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryStore)
            journal.entries[op.operationId] = entry
        } catch {
            summary.failed.append("\(op.operationId): \(error.localizedDescription)")
            return
        }
        do {
            try await transport.ackOperation(
                operationId: op.operationId,
                status: .applied,
                receipt: PhoneOperationReceipt(
                    reasonCode: nil,
                    message: "Saved in SpinLab.",
                    appliedAt: now,
                    desktopVersion: AppVersion.current
                )
            )
            try? PhoneOpsJournal.markCloudAcked(rootURL: rootURL, operationId: op.operationId, ackedAt: iso.string(from: Date()), libraryStore: libraryStore)
        } catch {
            summary.markFailures += 1
        }
    }

    private static func recordAndSurfaceHeld(
        op: PhonePendingOperation,
        envelope: PhoneGrowthEnvelope,
        reason: PhoneHoldReason,
        resultDetail: PhoneHeldResultDetail? = nil,
        noteDetail: PhoneHeldNoteDetail? = nil,
        transport: any PhoneOperationTransport,
        summary: inout PhonePickupSummary
    ) async {
        summary.held.append(HeldPhoneSubmission(
            submissionId: op.operationId,
            envelope: envelope,
            reason: reason,
            unifiedOperation: op,
            resultDetail: resultDetail,
            noteDetail: noteDetail
        ))
        if op.status != "held" || op.receipt?.reasonCode != reason.reasonCode {
            try? await transport.ackOperation(
                operationId: op.operationId,
                status: .held,
                receipt: PhoneOperationReceipt(
                    reasonCode: reason.reasonCode,
                    message: reason.message,
                    appliedAt: nil,
                    desktopVersion: AppVersion.current
                )
            )
        }
    }
}
