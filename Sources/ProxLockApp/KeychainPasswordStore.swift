import Darwin
import Foundation
import LocalAuthentication
import ProxLockCore
import Security

enum KeychainPasswordError: Error, Equatable, Sendable {
    case emptyPassword
    case passwordTooLong
    case itemNotFound
    case interactionNotAllowed
    case unexpectedItemOwner
    case ambiguousItems
    case accessControlCreationFailed(OSStatus)
    case unexpectedPayload
    case osStatus(OSStatus)

    var userFacingMessage: String {
        switch self {
        case .emptyPassword:
            return "Password cannot be empty."
        case .passwordTooLong:
            return "Password exceeds maximum supported length."
        case .itemNotFound:
            return "No login password is saved in Keychain."
        case .interactionNotAllowed:
            return "Login Keychain requires unlock or app authorization; unlock manually to continue."
        case .unexpectedItemOwner:
            return "The saved Keychain item belongs to another app or ProxLock build. Delete it in Keychain Access first."
        case .ambiguousItems:
            return "More than one Keychain item matches ProxLock's saved password. Delete them in Keychain Access first."
        case let .accessControlCreationFailed(status):
            return "Could not create exclusive Keychain ACL (OSStatus \(status))."
        case .unexpectedPayload:
            return "Keychain returned an unexpected data format."
        case let .osStatus(status):
            return "Keychain error (OSStatus \(status))."
        }
    }
}

/// Stores the macOS login password strictly in the user's local file-based macOS Login Keychain.
///
/// Security model and honest boundaries:
/// - Standalone DMG macOS apps without a Mac App Store provisioning profile cannot use the
///   Data Protection Keychain (`kSecUseDataProtectionKeychain` returns `errSecMissingEntitlement`).
///   Therefore this store uses the default local Login Keychain (`login.keychain-db`) with
///   `kSecAttrSynchronizable = false`.
/// - New items are created with an explicit `SecAccess` ACL granting access ONLY to this running
///   ProxLock executable (`SecTrustedApplicationCreateFromPath(nil, ...)`).
/// - Saving always deletes the previous item and adds a new one with a fresh ACL, so a password is
///   never written into an item whose ACL another app could have loosened.
/// - Only that exact item is deleted, by reference. macOS compares its trusted apps with ProxLock's
///   code signature and refuses the delete (`errSecInvalidOwnerEdit`) when ProxLock is not one of
///   them. An item open to every app says nothing about its owner, so ProxLock refuses that itself.
/// - Background reads pass `LAContext.interactionNotAllowed = true` and `kSecUseAuthenticationUIFail`
///   so Keychain prompts cannot hang behind the lock screen.
/// - Owned buffers (`utf8Bytes`, `NSMutableData`, `SecureBytes`) are zeroed via `memset_s`.
///   Residual framework buffers (`NSSecureTextField.stringValue`, immutable `CFData` returned by
///   `SecItemCopyMatching`) are minimized in scope and released immediately inside `autoreleasepool`.
final class KeychainPasswordStore: Sendable {
    static let serviceName = "com.jn04dev.proxlock.login"
    static let maxPasswordByteLength = 1024

    private let service: String
    private let account: String
    private let openKeychain: @Sendable () throws -> SecKeychain

    init(
        service: String = KeychainPasswordStore.serviceName,
        account: String = NSUserName(),
        openKeychain: @escaping @Sendable () throws -> SecKeychain = KeychainPasswordStore.defaultKeychain
    ) {
        self.service = service
        self.account = account
        self.openKeychain = openKeychain
    }

    func hasPassword() -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true

        guard var query = try? loginKeychainBaseQuery() else {
            return false
        }
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        query[kSecUseAuthenticationContext as String] = context

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess
    }

    func savePasswordBytes(_ utf8Bytes: inout [UInt8]) throws {
        defer {
            SecureBytes.wipeArray(&utf8Bytes)
        }

        guard !utf8Bytes.isEmpty else {
            throw KeychainPasswordError.emptyPassword
        }
        guard utf8Bytes.count <= Self.maxPasswordByteLength else {
            throw KeychainPasswordError.passwordTooLong
        }

        let mutableSecret = NSMutableData(bytes: utf8Bytes, length: utf8Bytes.count)
        defer {
            if mutableSecret.length > 0 {
                _ = memset_s(mutableSecret.mutableBytes, mutableSecret.length, 0, mutableSecret.length)
            }
            mutableSecret.length = 0
        }

        // Prepare everything that can fail before removing the previous password.
        var addQuery = try loginKeychainBaseQuery()
        addQuery[kSecValueData as String] = mutableSecret
        addQuery[kSecAttrAccess as String] = try Self.makeExclusiveSecAccess()
        addQuery[kSecAttrLabel as String] = "ProxLock Login Password"

        try deletePassword()
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainPasswordError.osStatus(addStatus)
        }
    }

    func retrievePasswordBytes() throws -> SecureBytes {
        try autoreleasepool {
            let context = LAContext()
            context.interactionNotAllowed = true

            var query = try loginKeychainBaseQuery()
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            query[kSecUseAuthenticationContext as String] = context

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)

            switch status {
            case errSecSuccess:
                guard let cfData = result, CFGetTypeID(cfData) == CFDataGetTypeID() else {
                    throw KeychainPasswordError.unexpectedPayload
                }
                let data = cfData as! CFData
                let length = CFDataGetLength(data)
                guard length > 0 else {
                    throw KeychainPasswordError.emptyPassword
                }
                guard length <= Self.maxPasswordByteLength else {
                    throw KeychainPasswordError.passwordTooLong
                }
                let ptr = CFDataGetBytePtr(data)
                let buffer = UnsafeRawBufferPointer(start: ptr, count: length)
                return SecureBytes(copying: buffer)

            case errSecItemNotFound:
                throw KeychainPasswordError.itemNotFound

            case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
                throw KeychainPasswordError.interactionNotAllowed

            default:
                throw KeychainPasswordError.osStatus(status)
            }
        }
    }

    func deletePassword() throws {
        guard let item = try Self.soleOwnedItem(in: matchingItems()) else { return }
        var query = try loginKeychainBaseQuery()
        query[kSecValueRef as String] = item
        let status = SecItemDelete(query as CFDictionary)
        guard status != errSecInvalidOwnerEdit else {
            throw KeychainPasswordError.unexpectedItemOwner
        }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainPasswordError.osStatus(status)
        }
    }

    // MARK: - Login Keychain & ACL Helpers

    private func matchingItems() throws -> [SecKeychainItem] {
        var query = try loginKeychainBaseQuery()
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { return [] }
        guard status == errSecSuccess else {
            throw KeychainPasswordError.osStatus(status)
        }
        guard let items = result as? [SecKeychainItem] else {
            throw KeychainPasswordError.unexpectedPayload
        }
        return items
    }

    /// The one item that may be deleted, or `nil` when there is none.
    static func soleOwnedItem(in items: [SecKeychainItem]) throws -> SecKeychainItem? {
        guard items.count <= 1 else {
            throw KeychainPasswordError.ambiguousItems
        }
        guard let item = items.first else { return nil }

        var access: SecAccess?
        let status = SecKeychainItemCopyAccess(item, &access)
        guard status == errSecSuccess, let access else {
            throw KeychainPasswordError.osStatus(status)
        }
        let readACLs = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL] ?? []
        guard readACLs.count == 1, hasSingleTrustedApp(readACLs[0]) else {
            throw KeychainPasswordError.unexpectedItemOwner
        }
        return item
    }

    private static func hasSingleTrustedApp(_ acl: SecACL) -> Bool {
        var apps: CFArray? // stays nil when every app is allowed
        var description: CFString?
        var prompt = SecKeychainPromptSelector()
        guard SecACLCopyContents(acl, &apps, &description, &prompt) == errSecSuccess,
              let apps else {
            return false
        }
        return CFArrayGetCount(apps) == 1
    }

    static func defaultKeychain() throws -> SecKeychain {
        var defaultKeychain: SecKeychain?
        let status = SecKeychainCopyDefault(&defaultKeychain)
        guard status == errSecSuccess, let defaultKeychain else {
            throw KeychainPasswordError.osStatus(status)
        }
        return defaultKeychain
    }

    private func loginKeychainBaseQuery() throws -> [String: Any] {
        let kc = try openKeychain()
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecMatchSearchList as String: [kc] as CFArray,
            kSecUseKeychain as String: kc
        ]
    }

    private static func makeExclusiveSecAccess() throws -> SecAccess {
        var selfApp: SecTrustedApplication?
        let appStatus = SecTrustedApplicationCreateFromPath(nil, &selfApp)
        guard appStatus == errSecSuccess, let trustedApp = selfApp else {
            throw KeychainPasswordError.accessControlCreationFailed(appStatus)
        }

        var access: SecAccess?
        let accessStatus = SecAccessCreate(
            "ProxLock Login Password" as CFString,
            [trustedApp] as CFArray,
            &access
        )
        guard accessStatus == errSecSuccess, let createdAccess = access else {
            throw KeychainPasswordError.accessControlCreationFailed(accessStatus)
        }
        return createdAccess
    }
}
