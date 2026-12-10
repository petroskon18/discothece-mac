import Foundation
import Security

/// OAuth 1.0a with the PLAINTEXT signature method, as Discogs recommends over HTTPS:
/// the signature is `consumer_secret&token_secret` (token secret empty for the request-token step).
/// Same rules as the Android app's `OAuth1`, which was checked against the live API.
public enum OAuth1 {
    private static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)

    /// RFC 3986 percent-encoding (space → %20, not +).
    public static func encode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            if unreserved.contains(byte) {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    public static func signature(consumerSecret: String, tokenSecret: String?) -> String {
        encode(consumerSecret) + "&" + encode(tokenSecret ?? "")
    }

    public static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func timestamp(_ now: Date = Date()) -> String {
        String(Int(now.timeIntervalSince1970))
    }

    /// The `Authorization: OAuth …` header value. Nil parameters are left out.
    public static func header(consumerKey: String, consumerSecret: String, token: String? = nil,
                              tokenSecret: String? = nil, callback: String? = nil, verifier: String? = nil,
                              nonce: String = nonce(), timestamp: String = timestamp()) -> String {
        let params: [(String, String?)] = [
            ("oauth_consumer_key", consumerKey),
            ("oauth_nonce", nonce),
            ("oauth_token", token),
            ("oauth_signature", signature(consumerSecret: consumerSecret, tokenSecret: tokenSecret)),
            ("oauth_signature_method", "PLAINTEXT"),
            ("oauth_timestamp", timestamp),
            ("oauth_callback", callback),
            ("oauth_verifier", verifier),
            ("oauth_version", "1.0"),
        ]
        return "OAuth " + params.compactMap { key, value in value.map { "\(key)=\"\(encode($0))\"" } }
            .joined(separator: ", ")
    }

    /// `a=1&b=2`: Discogs' token responses are form-encoded, not JSON.
    public static func parseForm(_ body: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in body.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let decode = { (s: Substring) in s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s) }
            out[decode(parts[0])] = decode(parts[1])
        }
        return out
    }

    public enum Callback: Equatable, Sendable {
        case approved(token: String, verifier: String)
        case denied
        case invalid
    }

    /// What Discogs sent back to `discothece://oauth?...`.
    public static func parseCallback(_ url: URL) -> Callback {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if items.contains(where: { $0.name == "denied" }) { return .denied }
        if let token = value("oauth_token"), !token.isEmpty, let verifier = value("oauth_verifier"), !verifier.isEmpty {
            return .approved(token: token, verifier: verifier)
        }
        return .invalid
    }
}

/// The app's registration with Discogs (Settings → Developers → Create an Application).
public struct DiscogsAppKeys: Sendable, Equatable {
    public let consumerKey: String
    public let consumerSecret: String

    public init(consumerKey: String, consumerSecret: String) {
        self.consumerKey = consumerKey
        self.consumerSecret = consumerSecret
    }

    /// Read from the app's Info.plist, where `scripts/bundle.sh` puts them from the git-ignored
    /// `Config/discogs-app.env`. Nil if this build has none: then only a personal token works.
    public static func fromBundle(_ bundle: Bundle = .main) -> DiscogsAppKeys? {
        guard let key = bundle.object(forInfoDictionaryKey: "DiscogsConsumerKey") as? String,
              let secret = bundle.object(forInfoDictionaryKey: "DiscogsConsumerSecret") as? String,
              !key.isEmpty, !secret.isEmpty, !key.hasPrefix("__") else { return nil }
        return DiscogsAppKeys(consumerKey: key, consumerSecret: secret)
    }
}

/// How requests to api.discogs.com are authorised.
public enum DiscogsAuth: Sendable, Equatable, Codable {
    /// Personal access token (Settings → Developers → Generate new token).
    case personalToken(String)
    /// OAuth access token and secret from "Sign in with Discogs". Access tokens don't expire.
    case oauth(token: String, tokenSecret: String)

    /// The `Authorization` header for one request; OAuth gets a fresh nonce and timestamp each time.
    public func header(keys: DiscogsAppKeys?) -> String? {
        switch self {
        case let .personalToken(token):
            return token.isEmpty ? nil : "Discogs token=\(token)"
        case let .oauth(token, secret):
            guard let keys else { return nil }
            return OAuth1.header(consumerKey: keys.consumerKey, consumerSecret: keys.consumerSecret,
                                 token: token, tokenSecret: secret)
        }
    }

    public var isOAuth: Bool {
        if case .oauth = self { return true }
        return false
    }
}

/// The three-legged sign-in: request token → the owner approves in the browser → access token.
public struct DiscogsOAuthFlow: Sendable {
    public static let callbackScheme = "discothece"
    public static let callbackURL = "discothece://oauth"

    public struct RequestToken: Sendable, Equatable {
        public let token: String
        public let secret: String
    }

    let keys: DiscogsAppKeys
    let session: URLSession
    let limiter: RateLimiter

    public init(keys: DiscogsAppKeys, session: URLSession = .shared, limiter: RateLimiter) {
        self.keys = keys
        self.session = session
        self.limiter = limiter
    }

    public func requestToken() async throws -> RequestToken {
        var request = URLRequest(url: DiscogsClient.baseURL.appendingPathComponent("/oauth/request_token"))
        request.httpMethod = "GET"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(OAuth1.header(consumerKey: keys.consumerKey, consumerSecret: keys.consumerSecret,
                                       callback: Self.callbackURL), forHTTPHeaderField: "Authorization")
        let form = try await send(request)
        guard let token = form["oauth_token"], let secret = form["oauth_token_secret"] else {
            throw DiscogsError.decoding("request_token")
        }
        return RequestToken(token: token, secret: secret)
    }

    public func authorizeURL(_ token: RequestToken) -> URL {
        URL(string: "https://www.discogs.com/oauth/authorize?oauth_token=" + OAuth1.encode(token.token))!
    }

    public func accessToken(_ request: RequestToken, verifier: String) async throws -> DiscogsAuth {
        var http = URLRequest(url: DiscogsClient.baseURL.appendingPathComponent("/oauth/access_token"))
        http.httpMethod = "POST"
        http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        http.setValue(OAuth1.header(consumerKey: keys.consumerKey, consumerSecret: keys.consumerSecret,
                                    token: request.token, tokenSecret: request.secret, verifier: verifier),
                      forHTTPHeaderField: "Authorization")
        let form = try await send(http)
        guard let token = form["oauth_token"], let secret = form["oauth_token_secret"] else {
            throw DiscogsError.decoding("access_token")
        }
        return .oauth(token: token, tokenSecret: secret)
    }

    private func send(_ request: URLRequest) async throws -> [String: String] {
        var request = request
        request.setValue(DiscogsClient.userAgent, forHTTPHeaderField: "User-Agent")
        try await limiter.acquire()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DiscogsError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(decoding: data, as: UTF8.self)
        switch status {
        case 200..<300: return OAuth1.parseForm(body)
        case 401: throw DiscogsError.http(status: 401, message: body.isEmpty ? nil : body)
        default: throw DiscogsError.http(status: status, message: body.isEmpty ? nil : String(body.prefix(200)))
        }
    }
}
