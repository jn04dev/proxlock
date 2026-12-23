import Foundation
import Testing
@testable import ProxLockApp

/// Writes a throwaway item to the login Keychain, so it only runs in CI and never on a developer's Mac.
@Suite("KeychainPasswordStore", .enabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
struct KeychainPasswordStoreTests {
    private func savedPassword(in store: KeychainPasswordStore) throws -> String {
        let chunks = try #require(try store.retrievePasswordBytes().extractUTF16ScalarChunks())
        return String(decoding: chunks.flatMap { $0 }, as: UTF16.self)
    }

    @Test("A saved password can be replaced, read back and cleared")
    func replaceSavedPassword() throws {
        let store = KeychainPasswordStore(service: "com.jn04dev.proxlock.tests.\(UUID().uuidString)")
        defer { try? store.deletePassword() }

        var first = Array("first pässword".utf8)
        try store.savePasswordBytes(&first)
        #expect(try savedPassword(in: store) == "first pässword")

        var second = Array("second pässword 🔑".utf8)
        try store.savePasswordBytes(&second)
        #expect(try savedPassword(in: store) == "second pässword 🔑")

        try store.deletePassword()
        #expect(!store.hasPassword())
    }
}
