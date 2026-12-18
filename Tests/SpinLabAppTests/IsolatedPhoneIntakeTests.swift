import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Isolated launch phone intake boundary", .serialized, .isolatedWriteLease, .rulesGlobalState)
struct IsolatedPhoneIntakeTests {
    private final class SpyTokenProvider: PhoneAccessTokenProviding, @unchecked Sendable {
        var readCount = 0
        var tokenToReturn: PhoneAccessToken? = PhoneAccessToken(clientId: "spy-id", clientSecret: "spy-secret")

        func token() -> PhoneAccessToken? {
            readCount += 1
            return tokenToReturn
        }
    }

    private final class SpyLegacyTransport: PendingSampleTransport, @unchecked Sendable {
        var fetchCount = 0
        var markReceivedCount = 0

        func fetchPending() async throws -> [PendingPhoneSample] {
            fetchCount += 1
            return []
        }

        func markReceived(submissionId: String) async throws {
            markReceivedCount += 1
        }
    }

    private final class SpyOpsTransport: PhoneOperationTransport, @unchecked Sendable {
        var fetchCount = 0
        var ackCount = 0

        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            fetchCount += 1
            return []
        }

        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            ackCount += 1
        }

        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
        }
    }

    private final class TransportFactoryCounters: @unchecked Sendable {
        var legacyCreated = 0
        var opsCreated = 0
    }

    @MainActor
    private func makeAppState(
        isIsolated: Bool,
        tokenProvider: SpyTokenProvider,
        legacyTransport: SpyLegacyTransport,
        opsTransport: SpyOpsTransport,
        factoryCounters: TransportFactoryCounters
    ) throws -> (appState: SpinLabAppState, rootURL: URL) {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "SpinLabIsolatedPhone-\(UUID().uuidString)", directoryHint: .isDirectory)
        let rootURL = base.appending(path: "library", directoryHint: .isDirectory)
        let settingsURL = base.appending(path: "config/library_settings.json")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootURL.appending(path: "_spinlab"), withIntermediateDirectories: true)
        try "{\"layoutVersion\":2,\"upgradedAt\":\"2026-12-05T00:00:00Z\"}"
            .write(to: rootURL.appending(path: "_spinlab/layout_version.json"), atomically: true, encoding: .utf8)

        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        store.ensureRoot(at: rootURL)
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        let settingsStore = LibrarySettingsStore(settingsURL: settingsURL)
        var settings = LibrarySettings.default
        settings.rootPath = rootURL.path
        try settingsStore.save(settings)

        var env = AppEnvironment.live()
        env.isIsolatedLaunch = { isIsolated }
        env.phoneAccessTokenProvider = { tokenProvider }
        env.makePendingSampleTransport = { _ in
            factoryCounters.legacyCreated += 1
            return legacyTransport
        }
        env.makePhoneOperationTransport = { _ in
            factoryCounters.opsCreated += 1
            return opsTransport
        }

        let appState = try withTempRulesBook { paths, _ in
            let rulesBookSettings = RulesBookSettings(
                internalPaths: AppInternalPaths(appSupportDirectoryURL: paths.configDirectoryURL)
            )
            return SpinLabAppState(
                workflowBundle: WorkflowRegistry.shared.defaultBundle(),
                environment: env,
                rulesBookSettings: rulesBookSettings,
                librarySettingsStore: settingsStore
            )
        }
        appState.libraryFeatureStore.librarySettings = settings
        appState.libraryFeatureStore.refreshLibraryWriteLease()
        return (appState, rootURL)
    }

    @MainActor
    @Test("Isolated launch blocks background and manual phone pickup before credential read or transport creation")
    func isolatedBlocksPickup() throws {
        let tokenSpy = SpyTokenProvider()
        let legacySpy = SpyLegacyTransport()
        let opsSpy = SpyOpsTransport()
        let factories = TransportFactoryCounters()

        let (appState, _) = try makeAppState(
            isIsolated: true,
            tokenProvider: tokenSpy,
            legacyTransport: legacySpy,
            opsTransport: opsSpy,
            factoryCounters: factories
        )

        appState.pickUpPhoneSamples(manual: false)
        #expect(appState.libraryFeatureStore.libraryDrawerMessage == nil)
        #expect(appState.libraryFeatureStore.libraryDrawerError == nil)

        appState.pickUpPhoneSamples(manual: true)
        #expect(appState.libraryFeatureStore.libraryDrawerMessage == "Isolated test mode: production phone intake is disabled.")
        #expect(appState.libraryFeatureStore.libraryDrawerError == nil)

        #expect(tokenSpy.readCount == 0)
        #expect(factories.legacyCreated == 0)
        #expect(factories.opsCreated == 0)
        #expect(legacySpy.fetchCount == 0)
        #expect(opsSpy.fetchCount == 0)
    }

    @MainActor
    @Test("Isolated launch blocks held-submission cloud mark/ack on discard")
    func isolatedBlocksHeldSubmissionDiscardCloudCalls() throws {
        let tokenSpy = SpyTokenProvider()
        let legacySpy = SpyLegacyTransport()
        let opsSpy = SpyOpsTransport()
        let factories = TransportFactoryCounters()

        let (appState, rootURL) = try makeAppState(
            isIsolated: true,
            tokenProvider: tokenSpy,
            legacyTransport: legacySpy,
            opsTransport: opsSpy,
            factoryCounters: factories
        )
        let libraryId = try LibraryIdentityService.readLibraryId(rootURL: rootURL) ?? "lib-test"

        let envelope = PhoneGrowthEnvelope(
            kind: .newSample,
            batch: "PN100",
            growthType: "PLD",
            growth: [:],
            rulesVersion: nil
        )
        let legacyHeld = HeldPhoneSubmission(
            submissionId: "legacy-1",
            envelope: envelope,
            reason: .targetInvalid("PN100"),
            unifiedOperation: nil
        )
        let unifiedOp = PhonePendingOperation(
            operationId: "op-held-1",
            kind: "growth",
            schemaVersion: 1,
            targetLibraryId: libraryId,
            operationHash: "sha256:held",
            status: "held",
            envelope: nil,
            payloadData: nil,
            growthEnvelope: nil,
            newSampleFields: nil,
            receipt: nil
        )
        let unifiedHeld = HeldPhoneSubmission(
            submissionId: "op-held-1",
            envelope: envelope,
            reason: .targetInvalid("PN100"),
            unifiedOperation: unifiedOp
        )
        appState.heldPhoneSubmissions = [legacyHeld, unifiedHeld]

        appState.discardHeldPhoneSubmission(legacyHeld)
        appState.discardHeldPhoneSubmission(unifiedHeld)

        #expect(appState.heldPhoneSubmissions.isEmpty)
        #expect(tokenSpy.readCount == 0)
        #expect(factories.legacyCreated == 0)
        #expect(factories.opsCreated == 0)
        #expect(legacySpy.markReceivedCount == 0)
        #expect(opsSpy.ackCount == 0)
    }

    @MainActor
    @Test("Ordinary launch preserves phone pickup credential read and transport invocation")
    func ordinaryLaunchPreservesPickup() async throws {
        let tokenSpy = SpyTokenProvider()
        let legacySpy = SpyLegacyTransport()
        let opsSpy = SpyOpsTransport()
        let factories = TransportFactoryCounters()

        let (appState, _) = try makeAppState(
            isIsolated: false,
            tokenProvider: tokenSpy,
            legacyTransport: legacySpy,
            opsTransport: opsSpy,
            factoryCounters: factories
        )

        appState.pickUpPhoneSamples(manual: true)
        for _ in 0..<250 where appState.phonePickupInFlight {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(tokenSpy.readCount == 1)
        #expect(factories.legacyCreated == 1)
        #expect(factories.opsCreated == 1)
        #expect(legacySpy.fetchCount == 1)
        #expect(opsSpy.fetchCount == 1)
    }

    @Test("KeychainPhoneAccessTokenStore refuses credential reads in isolated mode")
    func keychainStoreRefusesIsolatedReads() {
        var securityToolCalls = 0
        var directCalls = 0
        let isolatedStore = KeychainPhoneAccessTokenStore(
            readViaSecurityTool: { _ in securityToolCalls += 1; return "secret" },
            readDirectly: { _ in directCalls += 1; return "secret" },
            isIsolated: { true }
        )
        #expect(isolatedStore.token() == nil)
        #expect(securityToolCalls == 0)
        #expect(directCalls == 0)

        let ordinaryStore = KeychainPhoneAccessTokenStore(
            readViaSecurityTool: { _ in securityToolCalls += 1; return "val" },
            readDirectly: { _ in directCalls += 1; return "val" },
            isIsolated: { false }
        )
        #expect(ordinaryStore.token() == PhoneAccessToken(clientId: "val", clientSecret: "val"))
        #expect(securityToolCalls == 2)
        #expect(directCalls == 0)
    }

    private final class SpyNetworkURLProtocol: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var _requestCount = 0

        static var requestCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _requestCount
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.lock()
            Self._requestCount += 1
            Self.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }

        override func stopLoading() {}
    }

    @Test("URLSession transports refuse requests in isolated mode before network access")
    func urlSessionTransportsRefuseIsolatedRequests() async {
        let beforeRequests = SpyNetworkURLProtocol.requestCount
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpyNetworkURLProtocol.self]
        let spySession = URLSession(configuration: config)
        let dummySiteURL = URL(string: "https://example.test")!
        let token = PhoneAccessToken(clientId: "id", clientSecret: "sec")
        let legacyTransport = URLSessionPendingSampleTransport(
            siteURL: dummySiteURL,
            token: token,
            session: spySession,
            isIsolated: { true }
        )
        let opsTransport = URLSessionPhoneOperationTransport(
            siteURL: dummySiteURL,
            token: token,
            session: spySession,
            isIsolated: { true }
        )

        await #expect(throws: PhonePickupTransportError.isolatedLaunchDisabled) {
            try await legacyTransport.fetchPending()
        }
        await #expect(throws: PhonePickupTransportError.isolatedLaunchDisabled) {
            try await legacyTransport.markReceived(submissionId: "sub-1")
        }
        await #expect(throws: PhonePickupTransportError.isolatedLaunchDisabled) {
            try await opsTransport.fetchOperations(statuses: ["accepted"])
        }
        await #expect(throws: PhonePickupTransportError.isolatedLaunchDisabled) {
            try await opsTransport.ackOperation(operationId: "op-1", status: .applied, receipt: nil)
        }
        #expect(SpyNetworkURLProtocol.requestCount - beforeRequests == 0)
    }
}
