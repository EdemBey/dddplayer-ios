import Foundation
import Security

/// Secrets of the user (API keys): they do not belong in UserDefaults, which a backup carries around.
enum Keychain {
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name, kSecAttrAccount as String: "api-key"]
    }

    static func read(_ name: String) -> String? {
        var result: CFTypeRef?
        guard SecItemCopyMatching(query(name).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// nil or an empty string removes it.
    static func write(_ value: String?, for name: String) {
        SecItemDelete(query(name) as CFDictionary)
        let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return }
        SecItemAdd(query(name).merging([kSecValueData as String: Data(value.utf8),
                                        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
    }
}
