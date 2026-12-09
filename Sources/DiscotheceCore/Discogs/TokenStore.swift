import Foundation
import Security

/// Keeps the Discogs personal access token in the login Keychain, one item per Discogs username.
/// The token is never written to UserDefaults or to a file.
public struct TokenStore: Sendable {
    public enum StoreError: Error, Equatable {
        case keychain(OSStatus)
    }

    public let service: String

    public init(service: String = "\(AppInfo.bundleIdentifier).discogs-token") {
        self.service = service
    }

    public func token(for username: String) -> String? {
        var query = baseQuery(username)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String, for username: String) throws {
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data] as CFDictionary
        var status = SecItemUpdate(baseQuery(username) as CFDictionary, update)
        if status == errSecItemNotFound {
            var add = baseQuery(username)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecAttrLabel as String] = "Discothēcē — Discogs token (\(username))"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    public func delete(for username: String) {
        SecItemDelete(baseQuery(username) as CFDictionary)
    }

    private func baseQuery(_ username: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: username.lowercased(),
        ]
    }
}
