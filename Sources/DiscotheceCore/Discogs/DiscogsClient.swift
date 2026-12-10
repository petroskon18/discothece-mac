import Foundation

public struct DiscogsIdentity: Decodable, Sendable, Equatable {
    public let id: Int
    public let username: String
}

public enum DiscogsError: Error, Equatable, LocalizedError {
    /// 401: the token is wrong or was revoked.
    case unauthorized
    /// 429 more times than we are willing to wait for.
    case rateLimited
    case http(status: Int, message: String?)
    case network(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return String(localized: "Discogs didn't accept the sign-in. Sign in again, or check the token you pasted.")
        case .rateLimited:
            return String(localized: "Discogs is asking us to slow down. Try again in a minute.")
        case let .http(status, message):
            return message.map { "Discogs: \($0) (\(status))" } ?? String(localized: "Discogs answered with error \(status).")
        case let .network(message):
            return String(localized: "Couldn't reach Discogs: \(message)")
        case .decoding:
            return String(localized: "Discogs sent an answer the app couldn't read.")
        }
    }
}

/// Talks to `https://api.discogs.com` with a personal access token or OAuth.
///
/// Every request goes through the shared `RateLimiter`, carries the app's User-Agent, and
/// carries the token only when the host is `api.discogs.com` (so cover image hosts never see it).
public actor DiscogsClient {
    public static let baseURL = URL(string: "https://api.discogs.com")!
    public static let apiHost = "api.discogs.com"

    public static var userAgent: String {
        "Discothece-Mac/\(AppInfo.version) +\(AppInfo.repositoryURL)"
    }

    private let auth: DiscogsAuth?
    private let keys: DiscogsAppKeys?
    private let session: URLSession
    private let limiter: RateLimiter
    private let maxRetries: Int

    public init(auth: DiscogsAuth?, keys: DiscogsAppKeys? = nil, session: URLSession = .shared,
                limiter: RateLimiter, maxRetries: Int = 4) {
        self.auth = auth
        self.keys = keys
        self.session = session
        self.limiter = limiter
        self.maxRetries = maxRetries
    }

    public init(token: String?, session: URLSession = .shared, limiter: RateLimiter, maxRetries: Int = 4) {
        self.init(auth: token.map { .personalToken($0) }, session: session, limiter: limiter, maxRetries: maxRetries)
    }

    // MARK: Endpoints

    /// `GET /oauth/identity`: checks the token and returns the account's username.
    public func identity() async throws -> DiscogsIdentity {
        try await get("/oauth/identity")
    }

    /// One page of the whole collection (folder 0 = All), 100 copies per page.
    public func collectionPage(username: String, page: Int) async throws -> CollectionPage {
        try await get("/users/\(username)/collection/folders/0/releases", query: [
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "page", value: String(page)),
        ])
    }

    /// The collection's custom notes fields (where "Digitized" lives).
    public func fields(username: String) async throws -> [CollectionField] {
        let response: FieldsResponse = try await get("/users/\(username)/collection/fields")
        return response.fields
    }

    public func release(id: Int) async throws -> DiscogsRelease {
        try await get("/releases/\(id)")
    }

    /// The copies of one release in the collection, with the folder each is in.
    public func instances(username: String, releaseId: Int) async throws -> [CollectionInstance] {
        let response: InstancesResponse = try await get("/users/\(username)/collection/releases/\(releaseId)")
        return response.releases
    }

    /// Sets one custom field on one copy. Discogs answers 204. This is the only write the app makes
    /// (the `Digitized` date, brief §6.2); folders are never changed.
    public func setField(username: String, folderId: Int, releaseId: Int, instanceId: Int, fieldId: Int,
                         value: String) async throws {
        let path = "/users/\(username)/collection/folders/\(folderId)/releases/\(releaseId)/instances/\(instanceId)/fields/\(fieldId)"
        let request = Self.makeRequest(method: "POST", path: path, query: [URLQueryItem(name: "value", value: value)],
                                       token: nil)
        _ = try await send(request)
    }

    // MARK: Plumbing

    public func get<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let request = Self.makeRequest(method: "GET", path: path, query: query, token: nil)
        let (data, _) = try await send(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw DiscogsError.decoding(String(describing: error))
        }
    }

    /// Builds a request with the headers Discogs requires.
    public static func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        token: String?,
        jsonBody: [String: String]? = nil
    ) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.discogs.v2.discogs+json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty, components.host == apiHost {
            request.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        }
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        return request
    }

    func send(_ unsigned: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempts = 0
        while true {
            try await limiter.acquire()
            // Signed after the limiter lets it go, so an OAuth timestamp is never stale.
            var request = unsigned
            if request.url?.host == Self.apiHost, request.value(forHTTPHeaderField: "Authorization") == nil,
               let header = auth?.header(keys: keys) {
                request.setValue(header, forHTTPHeaderField: "Authorization")
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw DiscogsError.network(error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else {
                throw DiscogsError.network("no HTTP response")
            }
            if http.statusCode == 429 {
                attempts += 1
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                await limiter.onTooManyRequests(retryAfter: retryAfter)
                if attempts > maxRetries { throw DiscogsError.rateLimited }
                continue
            }
            await limiter.onResponse(
                limit: http.value(forHTTPHeaderField: "X-Discogs-Ratelimit").flatMap(Int.init),
                used: http.value(forHTTPHeaderField: "X-Discogs-Ratelimit-Used").flatMap(Int.init),
                remaining: http.value(forHTTPHeaderField: "X-Discogs-Ratelimit-Remaining").flatMap(Int.init)
            )
            switch http.statusCode {
            case 200..<300:
                return (data, http)
            case 401:
                throw DiscogsError.unauthorized
            default:
                let message = (try? JSONDecoder().decode(DiscogsMessage.self, from: data))?.message
                throw DiscogsError.http(status: http.statusCode, message: message)
            }
        }
    }
}

private struct DiscogsMessage: Decodable {
    let message: String
}
