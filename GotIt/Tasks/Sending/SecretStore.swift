import Foundation
import Security
import Synchronization

/// Somewhere to keep an access token.
nonisolated protocol SecretStore: Sendable {
    /// The secret kept under `name`, or nil when there is none.
    func secret(named name: String) throws(SecretStoreError) -> String?
    func keep(_ secret: String, named name: String) throws(SecretStoreError)
    func forget(named name: String) throws(SecretStoreError)
}

nonisolated enum SecretStoreError: Error, Equatable {
    /// The device is locked, so the keychain cannot be read. It can be once the device is unlocked.
    case locked
    case failed(String)
}

/// Keeps access tokens in the device's keychain.
///
/// A token is encrypted by the system under a key that exists only while the device is unlocked.
/// It is never copied to another device: not through iCloud Keychain, and not through a backup
/// restored somewhere else. The app holds it in memory only for as long as a request takes.
nonisolated struct KeychainSecretStore: SecretStore {
    /// What the tokens are filed under. Different for tests, so that they cannot touch a real one.
    var service = "dev.drc.gotit.task-manager"

    func secret(named name: String) throws(SecretStoreError) -> String? {
        var query = item(name)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        switch status {
        case errSecSuccess:
            return (found as? Data).map { String(decoding: $0, as: UTF8.self) }
        case errSecItemNotFound:
            return nil
        default:
            throw Self.error(status)
        }
    }

    func keep(_ secret: String, named name: String) throws(SecretStoreError) {
        // Replaced rather than updated, so that an item made by an earlier build takes on today's protection.
        try forget(named: name)
        var attributes = item(name)
        attributes[kSecValueData] = Data(secret.utf8)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    func forget(named name: String) throws(SecretStoreError) {
        let status = SecItemDelete(item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private func item(_ name: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: name,
            kSecAttrSynchronizable: false,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    private static func error(_ status: OSStatus) -> SecretStoreError {
        if status == errSecInteractionNotAllowed { return .locked }
        let message = SecCopyErrorMessageString(status, nil) as String?
        return .failed(message ?? "Keychain error \(status).")
    }
}

/// Keeps secrets for as long as the app runs and no longer. For tests, previews and scripted runs.
nonisolated final class TemporarySecretStore: SecretStore {
    private let secrets = Mutex<[String: String]>([:])
    /// Set to make every read fail, as the keychain's do while the device is locked.
    let isLocked = Mutex(false)

    func secret(named name: String) throws(SecretStoreError) -> String? {
        if isLocked.withLock({ $0 }) { throw .locked }
        return secrets.withLock { $0[name] }
    }

    func keep(_ secret: String, named name: String) throws(SecretStoreError) {
        secrets.withLock { $0[name] = secret }
    }

    func forget(named name: String) throws(SecretStoreError) {
        secrets.withLock { $0[name] = nil }
    }
}
