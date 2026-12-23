import Foundation
import Security

/// Token 只存 Keychain，按服务器地址区分；不写入 UserDefaults 和日志。
enum TokenStore {
    private static let service = "local.jason.qwenpaw.token"

    private static func query(_ server: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: server.absoluteString]
    }

    static func load(for server: URL) -> String? {
        var q = query(server)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func save(_ token: String, for server: URL) -> Bool {
        delete(for: server)
        var q = query(server)
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete(for server: URL) {
        SecItemDelete(query(server) as CFDictionary)
    }
}
