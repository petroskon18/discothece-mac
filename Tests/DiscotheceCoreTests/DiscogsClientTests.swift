import Foundation
import Testing
@testable import DiscotheceCore

/// Serves canned responses to a URLSession and records the requests it saw. Each stub session
/// has its own queue (keyed by a header), so suites running in parallel don't mix them up.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Canned: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body: String = "{}"
    }

    final class Stub: @unchecked Sendable {
        let session: URLSession
        fileprivate var responses: [Canned]
        fileprivate var _seen: [URLRequest] = []
        var seen: [URLRequest] { StubURLProtocol.lock.withLock { _seen } }

        fileprivate init(session: URLSession, responses: [Canned]) {
            self.session = session
            self.responses = responses
        }
    }

    static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    private static let header = "X-Stub-Session"

    static func make(_ responses: [Canned]) -> Stub {
        let id = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = [header: id]
        let stub = Stub(session: URLSession(configuration: config), responses: responses)
        lock.withLock { stubs[id] = stub }
        return stub
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.header) ?? ""
        let canned: Canned = Self.lock.withLock {
            guard let stub = Self.stubs[id] else { return Canned(status: 500) }
            stub._seen.append(request)
            return stub.responses.isEmpty ? Canned(status: 500) : stub.responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: canned.status, httpVersion: "HTTP/1.1",
                                       headerFields: canned.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(canned.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct DiscogsClientTests {
    /// Never really waits: "sleeping" just moves a fake clock forward.
    private func instantLimiter() -> RateLimiter {
        let clock = FakeClock()
        return RateLimiter(now: { clock.now }, sleep: { clock.sleep($0) })
    }

    @Test func requestCarriesUserAgentAndToken() {
        let request = DiscogsClient.makeRequest(method: "GET", path: "/oauth/identity", token: "abc123")
        #expect(request.url?.absoluteString == "https://api.discogs.com/oauth/identity")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Discogs token=abc123")
        let ua = request.value(forHTTPHeaderField: "User-Agent") ?? ""
        #expect(ua.hasPrefix("Discothece-Mac/"))
        #expect(ua.contains("+https://github.com/"))
    }

    @Test func noAuthorizationWithoutToken() {
        let request = DiscogsClient.makeRequest(method: "GET", path: "/releases/1", token: nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func jsonBodyForFieldWrites() throws {
        let request = DiscogsClient.makeRequest(method: "POST", path: "/x", token: "t", jsonBody: ["value": "2026-12-09"])
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
        #expect(body == ["value": "2026-12-09"])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func identityDecodesAndFeedsRateHeaders() async throws {
        let stub = StubURLProtocol.make([
            .init(status: 200,
                  headers: ["X-Discogs-Ratelimit": "60", "X-Discogs-Ratelimit-Used": "1", "X-Discogs-Ratelimit-Remaining": "59"],
                  body: #"{"id": 42, "username": "someone", "resource_url": "https://api.discogs.com/users/someone"}"#),
        ])
        let limiter = instantLimiter()
        let client = DiscogsClient(token: "t", session: stub.session, limiter: limiter)
        let me = try await client.identity()
        #expect(me == DiscogsIdentity(id: 42, username: "someone"))
        #expect(await limiter.status.remaining == 59)
    }

    @Test func unauthorizedIsReported() async {
        let stub = StubURLProtocol.make([.init(status: 401, body: #"{"message": "You must authenticate"}"#)])
        let client = DiscogsClient(token: "bad", session: stub.session, limiter: instantLimiter())
        await #expect(throws: DiscogsError.unauthorized) { try await client.identity() }
    }

    @Test func retriesAfter429() async throws {
        let stub = StubURLProtocol.make([
            .init(status: 429, headers: ["Retry-After": "1"]),
            .init(status: 200, body: #"{"id": 1, "username": "u"}"#),
        ])
        let client = DiscogsClient(token: "t", session: stub.session, limiter: instantLimiter())
        let me = try await client.identity()
        #expect(me.username == "u")
        #expect(stub.seen.count == 2)
    }

    @Test func givesUpAfterTooMany429s() async {
        let stub = StubURLProtocol.make(Array(repeating: .init(status: 429), count: 3))
        let client = DiscogsClient(token: "t", session: stub.session, limiter: instantLimiter(), maxRetries: 2)
        await #expect(throws: DiscogsError.rateLimited) { try await client.identity() }
    }

    @Test func serverMessageIsKept() async {
        let stub = StubURLProtocol.make([.init(status: 404, body: #"{"message": "Release not found."}"#)])
        let client = DiscogsClient(token: "t", session: stub.session, limiter: instantLimiter())
        await #expect(throws: DiscogsError.http(status: 404, message: "Release not found.")) {
            let _: DiscogsIdentity = try await client.get("/releases/0")
        }
    }
}
