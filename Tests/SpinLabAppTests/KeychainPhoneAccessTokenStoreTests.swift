import Foundation
import Testing
@testable import SpinLabApp

@Suite("Keychain phone access token store")
struct KeychainPhoneAccessTokenStoreTests {
    private func store(_ tool: [String: String]) -> KeychainPhoneAccessTokenStore {
        KeychainPhoneAccessTokenStore(readViaSecurityTool: { tool[$0] }, isIsolated: { false })
    }

    @Test("Both values from the security tool make the token")
    func toolGivesToken() {
        let token = store(["client-id": "abc", "client-secret": "xyz"]).token()
        #expect(token == PhoneAccessToken(clientId: "abc", clientSecret: "xyz"))
    }

    @Test("A value the tool does not give means no token", arguments: [
        [:], ["client-id": "abc"], ["client-secret": "xyz"], ["client-id": "", "client-secret": ""]
    ])
    func missingValueMeansNoToken(tool: [String: String]) {
        #expect(store(tool).token() == nil)
    }

    /// A direct Keychain read opens the login-password dialog after every rebuild, so no product code may contain one.
    @Test("No product code reads the Keychain directly")
    func noDirectKeychainRead() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources", directoryHint: .isDirectory)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("SecItemCopyMatching"), "\(file.lastPathComponent)")
        }
    }

    @Test("The real tool returns nil for an account that does not exist, without hanging")
    func realToolMissingAccount() {
        #expect(KeychainPhoneAccessTokenStore.readWithSecurityTool(account: "spinlab-test-account-that-does-not-exist") == nil)
    }
}
