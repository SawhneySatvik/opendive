import Foundation
import Security
import OpenDiveCore

/// Bring-your-own-key storage in the user's login Keychain. Keys never appear in logs, settings
/// files or traces; the UI only ever shows whether a key exists and its last four characters.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String
    public init(service: String = "dev.opendive.providers") { self.service = service }

    public func apiKey(for provider: String) -> String? {
        var q = base(provider)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func set(_ key: String, for provider: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlatformError("empty key") }
        SecItemDelete(base(provider) as CFDictionary)
        var q = base(provider)
        q[kSecValueData as String] = Data(trimmed.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrLabel as String] = service == "dev.opendive.history" ? "OpenDive — Recent instructions" : "OpenDive — \(provider) API key"
        let s = SecItemAdd(q as CFDictionary, nil)
        guard s == errSecSuccess else { throw PlatformError("Keychain error \(s)") }
    }

    public func delete(_ provider: String) {
        SecItemDelete(base(provider) as CFDictionary)
    }

    public func hasKey(_ provider: String) -> Bool { apiKey(for: provider) != nil }

    /// "••••abcd" — never more than the last four characters.
    public func masked(_ provider: String) -> String? {
        apiKey(for: provider).map { "••••" + String($0.suffix(4)) }
    }

    private func base(_ provider: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider]
    }
}
