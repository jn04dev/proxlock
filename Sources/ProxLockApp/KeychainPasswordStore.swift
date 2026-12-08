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
            return "Existing Keychain item is not exclusively owned by this ProxLock build. Clear or delete it in Keychain Access first."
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
/// - Before updating an existing item, this store scopes the lookup to the default Login Keychain,
///   verifies that EVERY decrypt and change-ACL entry lists ONLY ProxLock's exact trusted-app
///   identity (`SecTrustedApplicationCopyData` byte equality), and updates ONLY that inspected item
///   by `kSecValueRef`. If another app (or a previous differently signed build) owns the item, it
///   rejects the update without overwriting or deleting it.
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

    init(service: String = KeychainPasswordStore.serviceName, account: String = NSUserName()) {
        self.service = service
        self.account = account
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

        let baseQuery = try loginKeychainBaseQuery()

        // Inspect any existing item in the default Login Keychain by reference before writing.
        var existingRefQuery = baseQuery
        existingRefQuery[kSecReturnRef as String] = true
        existingRefQuery[kSecMatchLimit as String] = kSecMatchLimitOne

        var existingItemRef: CFTypeRef?
        let lookupStatus = SecItemCopyMatching(existingRefQuery as CFDictionary, &existingItemRef)

        switch lookupStatus {
        case errSecSuccess:
            guard let itemRef = existingItemRef,
                  CFGetTypeID(itemRef) == SecKeychainItemGetTypeID() else {
                throw KeychainPasswordError.unexpectedItemOwner
            }
            let keychainItem = itemRef as! SecKeychainItem
            guard Self.isItemExclusiveToCurrentProxLock(keychainItem) else {
                throw KeychainPasswordError.unexpectedItemOwner
            }

            // Target the exact inspected SecKeychainItem reference (never re-query by attributes).
            let updateTarget: [String: Any] = [
                kSecValueRef as String: keychainItem
            ]
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: mutableSecret
            ]
            let updateStatus = SecItemUpdate(updateTarget as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainPasswordError.osStatus(updateStatus)
            }

        case errSecItemNotFound:
            let exclusiveAccess = try Self.makeExclusiveSecAccess()
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = mutableSecret
            addQuery[kSecAttrAccess as String] = exclusiveAccess
            addQuery[kSecAttrLabel as String] = "ProxLock Login Password"

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainPasswordError.osStatus(addStatus)
            }

        default:
            throw KeychainPasswordError.osStatus(lookupStatus)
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
        let query = try loginKeychainBaseQuery()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainPasswordError.osStatus(status)
        }
    }

    // MARK: - Login Keychain & ACL Ownership Helpers

    private func loginKeychainBaseQuery() throws -> [String: Any] {
        var defaultKeychain: SecKeychain?
        let status = SecKeychainCopyDefault(&defaultKeychain)
        guard status == errSecSuccess, let kc = defaultKeychain else {
            throw KeychainPasswordError.osStatus(status)
        }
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

    /// Verifies that every decrypt AND change-ACL entry on an existing Login Keychain item lists
    /// ONLY one trusted application whose data matches this binary AND cryptographically proves
    /// (via a non-interactive decrypt probe on the exact `SecKeychainItem` ref) that this running
    /// ProxLock executable's code signature satisfies that single-app ACL without user interaction.
    private static func isItemExclusiveToCurrentProxLock(_ item: SecKeychainItem) -> Bool {
        var selfAppRef: SecTrustedApplication?
        guard SecTrustedApplicationCreateFromPath(nil, &selfAppRef) == errSecSuccess,
              let selfApp = selfAppRef else {
            return false
        }
        var selfDataRef: CFData?
        guard SecTrustedApplicationCopyData(selfApp, &selfDataRef) == errSecSuccess,
              let selfData = selfDataRef as Data?, !selfData.isEmpty else {
            return false
        }

        var accessRef: SecAccess?
        guard SecKeychainItemCopyAccess(item, &accessRef) == errSecSuccess,
              let access = accessRef else {
            return false
        }

        let authorizationsToCheck: [CFString] = [
            kSecACLAuthorizationDecrypt,
            kSecACLAuthorizationChangeACL
        ]

        for authorization in authorizationsToCheck {
            guard let acls = SecAccessCopyMatchingACLList(access, authorization) as? [SecACL],
                  !acls.isEmpty else {
                return false
            }
            for acl in acls {
                var appListRef: CFArray?
                var descriptionRef: CFString?
                var promptSelector = SecKeychainPromptSelector()
                guard SecACLCopyContents(acl, &appListRef, &descriptionRef, &promptSelector) == errSecSuccess else {
                    return false
                }
                // Nil list = "allow all applications"; empty or >1 app = unexpected ACL.
                guard let appList = appListRef as? [SecTrustedApplication], appList.count == 1 else {
                    return false
                }
                var listedDataRef: CFData?
                guard SecTrustedApplicationCopyData(appList[0], &listedDataRef) == errSecSuccess,
                      let listedData = listedDataRef as Data?,
                      listedData == selfData else {
                    return false
                }
            }
        }

        // Non-interactive decrypt probe against the exact inspected item reference proves macOS
        // validates THIS process's code signature against that single trusted-application ACL.
        return autoreleasepool {
            let context = LAContext()
            context.interactionNotAllowed = true
            let probeQuery: [String: Any] = [
                kSecValueRef as String: item,
                kSecReturnData as String: true,
                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
                kSecUseAuthenticationContext as String: context
            ]
            var probeResult: CFTypeRef?
            let status = SecItemCopyMatching(probeQuery as CFDictionary, &probeResult)
            return status == errSecSuccess
        }
    }
}
