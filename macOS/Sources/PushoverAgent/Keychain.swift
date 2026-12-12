import Foundation
import Security
import LocalAuthentication
import PushoverCore

enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.ramirm-notch.PushoverAgent",
        kSecAttrAccount as String: "Pushover"
    ]

    static func read(interactive: Bool) throws -> LocalKeys {
        var attributes = query
        attributes[kSecReturnData as String] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            attributes[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return LocalKeys() }
        guard status == errSecSuccess, let data = result as? Data else { throw AccessError() }
        return try JSONDecoder().decode(LocalKeys.self, from: data)
    }

    static func save(_ keys: LocalKeys) throws {
        let data = try JSONEncoder().encode(keys)
        let fresh = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, fresh as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw AccessError() }
        } else if status != errSecSuccess { throw AccessError() }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccessError() }
    }
    private struct AccessError: LocalizedError {
        var errorDescription: String? { "O macOS não liberou o acesso às chaves do Pushover." }
    }
}
