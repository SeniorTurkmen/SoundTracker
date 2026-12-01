import Foundation
import Security

/// Pairing codes in the Keychain (one per Mac), last used Mac in UserDefaults.
struct PairingStore {
    private let service = "com.soundtracker.pairing"
    private let lastHostKey = "remote.lastHost"

    var lastHost: String? {
        UserDefaults.standard.string(forKey: lastHostKey)
    }

    func code(for host: String) -> String? {
        var query = baseQuery(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(code: String, for host: String) {
        UserDefaults.standard.set(host, forKey: lastHostKey)
        let data = Data(code.utf8)
        let status = SecItemUpdate(baseQuery(host) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery(host)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    func removeCode(for host: String) {
        SecItemDelete(baseQuery(host) as CFDictionary)
    }

    private func baseQuery(_ host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: host,
        ]
    }
}
