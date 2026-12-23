import Foundation
import Security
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

/// A keychain file of its own, so these tests never touch the login Keychain.
private final class TemporaryKeychain {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("proxlock-\(UUID().uuidString).keychain-db").path
    let keychain: SecKeychain
    private static let service = "com.jn04dev.proxlock.tests"

    init() throws {
        var created: SecKeychain?
        #expect(SecKeychainCreate(path, 4, "test", false, nil, &created) == errSecSuccess)
        keychain = try #require(created)
    }

    deinit { SecKeychainDelete(keychain) }

    func makeStore(account: String = "me") -> KeychainPasswordStore {
        KeychainPasswordStore(service: Self.service, account: account) { [path] in
            var opened: SecKeychain?
            guard SecKeychainOpen(path, &opened) == errSecSuccess, let opened else { throw KeychainPasswordError.itemNotFound }
            return opened
        }
    }

    /// Adds an item trusted by the listed apps (nil path means current process), or every app when `trustedPaths` is nil.
    func addItem(account: String = "me", trustedPaths: [String?]?) throws {
        var trustedApps: [SecTrustedApplication] = []
        for path in trustedPaths ?? [nil] {
            var app: SecTrustedApplication?
            #expect(SecTrustedApplicationCreateFromPath(path, &app) == errSecSuccess)
            trustedApps.append(try #require(app))
        }
        var created: SecAccess?
        #expect(SecAccessCreate("test" as CFString, trustedApps as CFArray, &created) == errSecSuccess)
        let access = try #require(created)
        if trustedPaths == nil {
            for acl in try #require(SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL]) {
                #expect(SecACLSetContents(acl, nil, "test" as CFString, []) == errSecSuccess)
            }
        }
        #expect(SecItemAdd([
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: account,
            kSecValueData: Data("foreign".utf8), kSecAttrAccess: access, kSecUseKeychain: keychain
        ] as CFDictionary, nil) == errSecSuccess)
    }

    func items() throws -> [SecKeychainItem] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitAll, kSecMatchSearchList: [keychain]
        ] as CFDictionary, &result)
        return status == errSecItemNotFound ? [] : try #require(result as? [SecKeychainItem])
    }
}

@Suite("KeychainPasswordStore item ownership")
struct KeychainItemOwnershipTests {
    private func save(_ password: String, in store: KeychainPasswordStore) throws {
        var bytes = Array(password.utf8)
        try store.savePasswordBytes(&bytes)
        #expect(bytes.allSatisfy { $0 == 0 })
    }

    private func savedPassword(in store: KeychainPasswordStore) throws -> String {
        let chunks = try #require(try store.retrievePasswordBytes().extractUTF16ScalarChunks())
        return String(decoding: chunks.flatMap { $0 }, as: UTF16.self)
    }

    @Test("Replacing a password leaves exactly one new item and does not touch another account's")
    func cleanReplacement() throws {
        let keychain = try TemporaryKeychain()
        let store = keychain.makeStore()
        let other = keychain.makeStore(account: "someone else")
        try save("other", in: other)
        try save("first", in: store)
        try save("second", in: store)
        #expect(try savedPassword(in: store) == "second")
        #expect(try savedPassword(in: other) == "other")
        #expect(try keychain.items().count == 2)

        try store.deletePassword()
        #expect(!store.hasPassword())
        #expect(other.hasPassword())
        try store.deletePassword() // nothing left to delete is not an error
    }

    @Test("An item that belongs to another app, is shared with another app, or every app may read, is refused and kept")
    func foreignOrSharedItemIsKept() throws {
        let cases: [[String?]?] = [
            ["/bin/ls"],          // another app only
            [nil, "/bin/ls"],     // current app + another app (shared ACL)
            nil                   // every app allowed
        ]
        for trustedPaths in cases {
            let keychain = try TemporaryKeychain()
            try keychain.addItem(trustedPaths: trustedPaths)
            let store = keychain.makeStore()
            #expect(throws: KeychainPasswordError.unexpectedItemOwner) { try save("mine", in: store) }
            #expect(throws: KeychainPasswordError.unexpectedItemOwner) { try store.deletePassword() }
            #expect(try keychain.items().count == 1)
        }
    }

    @Test("Several matching items are refused, even when ProxLock owns them")
    func ambiguousItemsAreRefused() throws {
        // One keychain file can't hold two items with the same service and account, so use two accounts.
        let keychain = try TemporaryKeychain()
        try save("a", in: keychain.makeStore(account: "a"))
        try save("b", in: keychain.makeStore(account: "b"))
        let items = try keychain.items()
        #expect(items.count == 2)
        #expect(throws: KeychainPasswordError.ambiguousItems) { try KeychainPasswordStore.soleOwnedItem(in: items) }
        #expect(try KeychainPasswordStore.soleOwnedItem(in: [items[0]]) != nil)
        #expect(try KeychainPasswordStore.soleOwnedItem(in: []) == nil)
    }
}
