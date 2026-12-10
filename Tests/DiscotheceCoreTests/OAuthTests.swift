import Foundation
import Testing
@testable import DiscotheceCore

@Suite struct OAuthTests {
    @Test func encodingFollowsRFC3986() {
        #expect(OAuth1.encode("a b&c=d~e") == "a%20b%26c%3Dd~e")
        #expect(OAuth1.encode("discothece://oauth") == "discothece%3A%2F%2Foauth")
        #expect(OAuth1.encode("Δ") == "%CE%94")
    }

    @Test func plaintextSignature() {
        #expect(OAuth1.signature(consumerSecret: "cs", tokenSecret: nil) == "cs&")
        #expect(OAuth1.signature(consumerSecret: "c&s", tokenSecret: "ts") == "c%26s&ts")
    }

    @Test func headerLeavesOutMissingParameters() {
        let header = OAuth1.header(consumerKey: "ck", consumerSecret: "cs", callback: "discothece://oauth",
                                   nonce: "n1", timestamp: "100")
        #expect(header == #"OAuth oauth_consumer_key="ck", oauth_nonce="n1", oauth_signature="cs%26", oauth_signature_method="PLAINTEXT", oauth_timestamp="100", oauth_callback="discothece%3A%2F%2Foauth", oauth_version="1.0""#)
        #expect(!header.contains("oauth_token="))
    }

    @Test func nonceIsFresh() {
        #expect(OAuth1.nonce() != OAuth1.nonce())
        #expect(OAuth1.nonce().count == 32)
    }

    @Test func formAndCallbackParsing() {
        #expect(OAuth1.parseForm("oauth_token=abc&oauth_token_secret=d%2Fe&x") == ["oauth_token": "abc", "oauth_token_secret": "d/e"])
        #expect(OAuth1.parseCallback(URL(string: "discothece://oauth?oauth_token=t&oauth_verifier=v")!) == .approved(token: "t", verifier: "v"))
        #expect(OAuth1.parseCallback(URL(string: "discothece://oauth?denied=t")!) == .denied)
        #expect(OAuth1.parseCallback(URL(string: "discothece://oauth?oauth_token=t")!) == .invalid)
    }

    @Test func authHeaders() {
        let keys = DiscogsAppKeys(consumerKey: "ck", consumerSecret: "cs")
        #expect(DiscogsAuth.personalToken("abc").header(keys: nil) == "Discogs token=abc")
        #expect(DiscogsAuth.oauth(token: "t", tokenSecret: "s").header(keys: nil) == nil)
        let header = DiscogsAuth.oauth(token: "t", tokenSecret: "s").header(keys: keys)!
        #expect(header.contains(#"oauth_token="t""#))
        #expect(header.contains(#"oauth_signature="cs%26s""#))
    }

    @Test func clientSignsOnlyApiRequests() async throws {
        let stub = StubURLProtocol.make([.init(status: 200, body: #"{"id": 1, "username": "someone"}"#)])
        let keys = DiscogsAppKeys(consumerKey: "ck", consumerSecret: "cs")
        let client = DiscogsClient(auth: .oauth(token: "t", tokenSecret: "s"), keys: keys, session: stub.session,
                                   limiter: RateLimiter(now: { 0 }, sleep: { _ in }))
        #expect(try await client.identity().username == "someone")
        let header = stub.seen[0].value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(header.hasPrefix("OAuth "))
        #expect(header.contains(#"oauth_consumer_key="ck""#))
    }

    @Test func flowGetsRequestAndAccessTokens() async throws {
        let stub = StubURLProtocol.make([
            .init(status: 200, body: "oauth_token=req&oauth_token_secret=reqsecret&oauth_callback_confirmed=true"),
            .init(status: 200, body: "oauth_token=acc&oauth_token_secret=accsecret"),
        ])
        let flow = DiscogsOAuthFlow(keys: DiscogsAppKeys(consumerKey: "ck", consumerSecret: "cs"), session: stub.session,
                                    limiter: RateLimiter(now: { 0 }, sleep: { _ in }))
        let request = try await flow.requestToken()
        #expect(request == .init(token: "req", secret: "reqsecret"))
        #expect(flow.authorizeURL(request).absoluteString == "https://www.discogs.com/oauth/authorize?oauth_token=req")
        let auth = try await flow.accessToken(request, verifier: "ver")
        #expect(auth == .oauth(token: "acc", tokenSecret: "accsecret"))
        let first = stub.seen[0].value(forHTTPHeaderField: "Authorization") ?? ""
        let second = stub.seen[1].value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(first.contains(#"oauth_callback="discothece%3A%2F%2Foauth""#))
        #expect(second.contains(#"oauth_verifier="ver""#) && second.contains(#"oauth_signature="cs%26reqsecret""#))
        #expect(stub.seen[1].httpMethod == "POST")
    }

    @Test func tokenStoreKeepsBothKinds() throws {
        let store = TokenStore(service: "app.discothece.tests.\(UUID().uuidString)")
        defer { store.delete(for: "a"); store.delete(for: "b") }
        try store.save(DiscogsAuth.oauth(token: "t", tokenSecret: "s"), for: "a")
        try store.save("legacy-token", for: "b")
        #expect(try store.auth(for: "a") == .oauth(token: "t", tokenSecret: "s"))
        #expect(try store.auth(for: "b") == .personalToken("legacy-token"))
    }
}
