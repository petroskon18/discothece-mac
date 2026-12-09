import Foundation
import Testing
@testable import DiscotheceCore

/// A trimmed real-shaped collection page (Discogs `GET /users/{u}/collection/folders/0/releases`).
let collectionPageJSON = #"""
{
  "pagination": {"page": 1, "pages": 2, "per_page": 100, "items": 3, "urls": {}},
  "releases": [
    {"id": 2210, "instance_id": 501, "folder_id": 1, "rating": 0, "date_added": "2026-01-02T10:00:00-08:00",
     "basic_information": {"id": 2210, "title": "Anime", "year": 2022, "thumb": "https://i.discogs.com/t.jpg",
       "cover_image": "https://i.discogs.com/c.jpg",
       "formats": [{"name": "Vinyl", "qty": "2", "descriptions": ["LP", "Album"]}],
       "labels": [{"id": 1, "name": "Inner Ear", "catno": "INN 227L"}],
       "artists": [{"id": 7, "name": "Φοίβος Δεληβοριάς", "anv": "", "join": ""}],
       "genres": ["Rock"], "styles": ["Indie Rock"]},
     "notes": [{"field_id": 1, "value": "Mint (M)"}, {"field_id": 4, "value": "2026-12-09"}]},
    {"id": 3300, "instance_id": 502, "folder_id": 1,
     "basic_information": {"id": 3300, "title": "Beyoncé", "year": 2013,
       "formats": [{"name": "Vinyl", "qty": "1", "descriptions": ["7\"", "Single"]}],
       "labels": [], "artists": [{"name": "Beyoncé"}]}}
  ]
}
"""#

let collectionPage2JSON = #"""
{"pagination": {"page": 2, "pages": 2, "items": 3},
 "releases": [{"id": 4400, "instance_id": 503, "folder_id": 5,
   "basic_information": {"id": 4400, "title": "Abbey Road", "year": 1969,
     "formats": [{"name": "Vinyl", "descriptions": ["LP"]}], "artists": [{"name": "The Beatles"}]}}]}
"""#

let fieldsJSON = #"""
{"fields": [{"id": 1, "name": "Media Condition", "type": "dropdown", "options": ["Mint (M)"]},
            {"id": 4, "name": "digitized ", "type": "textarea", "lines": 1}]}
"""#

private func items() throws -> [CollectionItem] {
    try JSONDecoder().decode(CollectionPage.self, from: Data(collectionPageJSON.utf8)).releases
        + JSONDecoder().decode(CollectionPage.self, from: Data(collectionPage2JSON.utf8)).releases
}

@Suite struct CollectionDecodingTests {
    @Test func decodesPageWithMissingFields() throws {
        let page = try JSONDecoder().decode(CollectionPage.self, from: Data(collectionPageJSON.utf8))
        #expect(page.pagination.pages == 2)
        #expect(page.releases.count == 2)
        #expect(page.releases[0].note(4) == "2026-12-09")
        #expect(page.releases[1].basic.coverImage == "")
        #expect(page.releases[1].notes.isEmpty)
    }

    @Test func releaseDecodes() throws {
        let json = #"""
        {"id": 2210, "title": "Anime", "year": 2022, "country": "Greece",
         "artists": [{"name": "Φοίβος Δεληβοριάς", "join": ""}],
         "tracklist": [{"position": "A1", "type_": "track", "title": "Μόνο Ψέματα", "duration": "3:41"},
                       {"position": "", "type_": "index", "title": "Suite",
                        "sub_tracks": [{"position": "B1a", "type_": "track", "title": "x", "duration": ""}]}],
         "images": [{"type": "secondary", "uri": "s"}, {"type": "primary", "uri": "p", "width": 600, "height": 600}]}
        """#
        let release = try JSONDecoder().decode(DiscogsRelease.self, from: Data(json.utf8))
        #expect(release.primaryImage?.uri == "p")
        #expect(release.tracklist[1].subTracks.count == 1)
        let parsed = TracklistParser.parse(release.tracklist, albumArtists: release.artists)
        #expect(parsed.sides.map(\.letter) == ["A", "B"])
    }
}

@Suite struct LibraryQueryTests {
    func entries() throws -> [LibraryEntry] {
        try items().map { LibraryEntry(item: $0, digitizedFieldId: 4) }
    }

    @Test func digitizedComesFromTheField() throws {
        let e = try entries()
        #expect(e[0].digitized == "2026-12-09")
        #expect(e[1].digitized == nil)
        // Local export history is the fallback.
        let local = LibraryEntry(item: try items()[1], digitizedFieldId: 4, locallyDigitized: [502])
        #expect(local.isDigitized)
    }

    @Test func searchIgnoresCaseAndAccents() throws {
        let e = try entries()
        #expect(LibraryQuery(text: "δεληβοριας").apply(to: e).map(\.title) == ["Anime"])
        #expect(LibraryQuery(text: "beyonce").apply(to: e).map(\.title) == ["Beyoncé"])
        #expect(LibraryQuery(text: "inn 227").apply(to: e).map(\.title) == ["Anime"])
        #expect(LibraryQuery(text: "beatles abbey").apply(to: e).map(\.title) == ["Abbey Road"])
        #expect(LibraryQuery(text: "nothing like this").apply(to: e).isEmpty)
    }

    @Test func statusAndFormatFilters() throws {
        let e = try entries()
        #expect(LibraryQuery(status: .digitized).apply(to: e).map(\.title) == ["Anime"])
        #expect(Set(LibraryQuery(status: .notDigitized).apply(to: e).map(\.title)) == ["Beyoncé", "Abbey Road"])
        #expect(LibraryQuery(format: .sevenInch).apply(to: e).map(\.title) == ["Beyoncé"])
        #expect(Set(LibraryQuery(format: .lp).apply(to: e).map(\.title)) == ["Anime", "Abbey Road"])
    }

    @Test func sortsByArtistIgnoringThe() throws {
        let titles = LibraryQuery(sort: .artist).apply(to: try entries()).map(\.title)
        #expect(titles == ["Abbey Road", "Beyoncé", "Anime"])   // beatles, beyoncé, φοίβος
        #expect(LibraryQuery(sort: .year).apply(to: try entries()).map(\.year) == [2022, 2013, 1969])
    }

    @Test func digitizedFieldLookup() throws {
        let fields = try JSONDecoder().decode(FieldsResponse.self, from: Data(fieldsJSON.utf8)).fields
        #expect(DigitizedField.status(in: fields, name: "Digitized") == .found(CollectionField(id: 4, name: "digitized ", type: "textarea")))
        #expect(DigitizedField.status(in: fields, name: "Media Condition") == .wrongType(fields[0]))
        #expect(DigitizedField.status(in: fields, name: "Ripped") == .missing)
    }
}

@Suite struct LibraryStoreTests {
    @Test func syncPullsEveryPageThenCaches() async throws {
        let stub = StubURLProtocol.make([
            .init(status: 200, body: collectionPageJSON),
            .init(status: 200, body: collectionPage2JSON),
            .init(status: 200, body: fieldsJSON),
        ])
        let clock = FakeClock()
        let client = DiscogsClient(token: "t", session: stub.session,
                                   limiter: RateLimiter(now: { clock.now }, sleep: { clock.sleep($0) }))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("discothece-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        let progress = ProgressLog()

        let snapshot = try await store.sync(client: client, username: "someone", progress: { progress.add($0) })

        #expect(snapshot.items.map(\.instanceId) == [501, 502, 503])
        #expect(snapshot.fields.count == 2)
        #expect(progress.values == [SyncProgress(fetched: 2, total: 3), SyncProgress(fetched: 3, total: 3)])
        let urls = stub.seen.map { $0.url!.absoluteString }
        #expect(urls[0] == "https://api.discogs.com/users/someone/collection/folders/0/releases?per_page=100&page=1")
        #expect(urls[1].hasSuffix("page=2"))
        #expect(urls[2] == "https://api.discogs.com/users/someone/collection/fields")

        let cached = await store.cachedCollection(for: "SomeOne")
        #expect(cached?.items.count == 3)
        #expect(await store.cachedCollection(for: "someone-else") == nil)
    }

    @Test func releaseIsFetchedOnceThenServedFromCache() async throws {
        let stub = StubURLProtocol.make([.init(status: 200, body: #"{"id": 9, "title": "Cached"}"#)])
        let client = DiscogsClient(token: "t", session: stub.session, limiter: RateLimiter(now: { 0 }, sleep: { _ in }))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("discothece-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        #expect(try await store.release(id: 9, client: client).title == "Cached")
        #expect(try await store.release(id: 9, client: nil).title == "Cached")   // offline: from disk
        #expect(stub.seen.count == 1)
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [SyncProgress] = []
    var values: [SyncProgress] { lock.withLock { _values } }
    func add(_ p: SyncProgress) { lock.withLock { _values.append(p) } }
}
