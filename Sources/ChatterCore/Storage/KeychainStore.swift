import Foundation
import LocalAuthentication
import Security
import os

/// Secure macOS Keychain storage for Twitch OAuth token bundles (`xyz.rituraj.chatframe.oauth.bundle`).
/// Every Keychain query runs with `LAContext.interactionNotAllowed = true` so macOS never presents
/// a login password dialog on launch, token refresh, or unsigned app updates.
public enum KeychainStore {
    private static let bundleService = "xyz.rituraj.chatframe.oauth.bundle"

    private struct CacheState {
        var bundles: [String: TwitchTokenBundle] = [:]
        var missingAccounts: Set<String> = []
        var generation: UInt64 = 0
    }
    private static let cacheLock = OSAllocatedUnfairLock(initialState: CacheState())
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    private enum KeychainReadResult {
        case found(Data)
        case notFound
        case interactionNotAllowed
        case error(OSStatus)
    }

    /// Creates a fresh non-interactive `LAContext` that forbids macOS from showing any password UI.
    private static func nonInteractiveAuthContext() -> LAContext {
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        return ctx
    }

    public static func loadToken(forAccount username: String) -> String? {
        if let bundle = loadTokenBundle(forAccount: username), !bundle.accessToken.isEmpty {
            return bundle.accessToken
        }
        return nil
    }

    @discardableResult
    public static func saveTokenBundle(_ bundle: TwitchTokenBundle, forAccount username: String) -> Bool {
        let key = username.lowercased()
        guard let data = try? encoder.encode(bundle) else { return false }
        guard upsertRaw(data, service: bundleService, account: key) else { return false }
        cacheLock.withLock { state in
            state.generation &+= 1
            state.bundles[key] = bundle
            state.missingAccounts.remove(key)
        }
        return true
    }

    public static func loadTokenBundle(forAccount username: String) -> TwitchTokenBundle? {
        let key = username.lowercased()
        let snapshot: (found: TwitchTokenBundle?, isKnownMissing: Bool, generation: UInt64) = cacheLock.withLock { state in
            (state.bundles[key], state.missingAccounts.contains(key), state.generation)
        }
        if let found = snapshot.found {
            return found
        }
        if snapshot.isKnownMissing {
            return nil
        }

        switch loadRaw(service: bundleService, account: key) {
        case .found(let data):
            if let decoded = try? decoder.decode(TwitchTokenBundle.self, from: data) {
                cacheLock.withLock { state in
                    guard state.generation == snapshot.generation else { return }
                    state.bundles[key] = decoded
                    state.missingAccounts.remove(key)
                }
                return decoded
            }
            return nil
        case .notFound, .interactionNotAllowed:
            // Cache as missing when absent or blocked by ACL (e.g. after an unsigned rebuild)
            // so repeated SwiftUI redraws never retry or stall.
            cacheLock.withLock { state in
                guard state.generation == snapshot.generation else { return }
                _ = state.missingAccounts.insert(key)
            }
            return nil
        case .error:
            return nil
        }
    }

    public static func deleteToken(forAccount username: String) {
        let key = username.lowercased()
        cacheLock.withLock { state in
            state.generation &+= 1
            state.bundles.removeValue(forKey: key)
            state.missingAccounts.insert(key)
        }
        deleteRaw(service: bundleService, account: key)
    }

    /// Updates the Keychain item in place via `SecItemUpdate` (preserving ACLs), falling back
    /// to replacing or adding the item without ever triggering a macOS password dialog.
    private static func upsertRaw(_ data: Data, service: String, account: String) -> Bool {
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseAuthenticationContext as String: nonInteractiveAuthContext()
        ]
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        // If an older unsigned build owns the Keychain item, replace it silently rather than prompting.
        if updateStatus == errSecInteractionNotAllowed || updateStatus == errSecAuthFailed {
            deleteRaw(service: service, account: account)
        } else if updateStatus != errSecItemNotFound {
            return false
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecUseAuthenticationContext as String: nonInteractiveAuthContext()
        ]
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        return addStatus == errSecSuccess
    }

    private static func loadRaw(service: String, account: String) -> KeychainReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: nonInteractiveAuthContext()
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return .found(data)
        }
        if status == errSecItemNotFound {
            return .notFound
        }
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            return .interactionNotAllowed
        }
        return .error(status)
    }

    private static func deleteRaw(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseAuthenticationContext as String: nonInteractiveAuthContext()
        ]
        SecItemDelete(query as CFDictionary)
    }
}
