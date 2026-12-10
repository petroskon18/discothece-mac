import Foundation
import Security

/// Keeps the Discogs sign-in (personal token or OAuth token and secret) in the login Keychain,
/// one item per Discogs username. It is never written to UserDefaults or to a file.
public struct TokenStore: Sendable {
    public enum StoreError: Error, Equatable, LocalizedError {
        case keychain(OSStatus)

        public var errorDescription: String? {
            switch self {
            case let .keychain(status):
                let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
                return String(localized: "Couldn't read the Discogs token from the Keychain (\(reason)). If macOS asked for access, allow it and check again; otherwise remove the token and paste it again.")
            }
        }
    }

    public let service: String

    public init(service: String = "\(AppInfo.bundleIdentifier).discogs-token") {
        self.service = service
    }

    /// The saved token, or nil if there is none. Throws if one exists but can't be read
    /// (e.g. macOS denied access because the app's signature changed since it was saved).
    public func token(for username: String) throws -> String? {
        var query = baseQuery(username)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StoreError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a token is saved, without reading it (never triggers a Keychain access prompt).
    public func hasToken(for username: String) -> Bool {
        var query = baseQuery(username)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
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

    /// The saved sign-in. Older items hold a bare personal token; newer ones hold JSON.
    public func auth(for username: String) throws -> DiscogsAuth? {
        guard let stored = try token(for: username) else { return nil }
        if stored.hasPrefix("{"), let auth = try? JSONDecoder().decode(DiscogsAuth.self, from: Data(stored.utf8)) {
            return auth
        }
        return .personalToken(stored)
    }

    public func save(_ auth: DiscogsAuth, for username: String) throws {
        let json = try JSONEncoder().encode(auth)
        try save(String(decoding: json, as: UTF8.self), for: username)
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
