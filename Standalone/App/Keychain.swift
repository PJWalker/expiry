import Foundation
import Security

/// Account passwords, and the refresh tokens that Microsoft accounts have instead. They are stored only in the user's Keychain.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.example.expiry.mail",
         kSecAttrAccount as String: account]
    }

    static func set(_ password: String, for account: String) throws {
        let value = [kSecValueData as String: Data(password.utf8)]
        var status = SecItemUpdate(query(account) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(value) { a, _ in a } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw error(status) }
    }

    static func password(for account: String) throws -> String {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { throw error(status) }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ account: String) { SecItemDelete(query(account) as CFDictionary) }

    private static func error(_ status: OSStatus) -> Error {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")",
        ])
    }
}
