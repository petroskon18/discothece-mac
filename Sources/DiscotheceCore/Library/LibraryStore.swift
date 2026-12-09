import Foundation

/// What the library shows: the whole collection plus the custom fields, as of `syncedAt`.
public struct CollectionSnapshot: Codable, Sendable, Equatable {
    public var username: String
    public var items: [CollectionItem]
    public var fields: [CollectionField]
    public var syncedAt: Date

    public init(username: String, items: [CollectionItem], fields: [CollectionField], syncedAt: Date) {
        self.username = username
        self.items = items
        self.fields = fields
        self.syncedAt = syncedAt
    }
}

public struct SyncProgress: Sendable, Equatable {
    public var fetched: Int
    public var total: Int
}

/// Disk cache for the collection, release details and cover images (`~/Library/Caches/Discothece`).
/// The app opens from here instantly; "Refresh" re-syncs with Discogs.
public actor LibraryStore {
    public let directory: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(directory: URL = LibraryStore.defaultDirectory) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Discothece", isDirectory: true)
    }

    // MARK: Collection

    private var collectionURL: URL { directory.appendingPathComponent("collection.json") }

    /// The cached collection for this user, if any.
    public func cachedCollection(for username: String) -> CollectionSnapshot? {
        guard let data = try? Data(contentsOf: collectionURL),
              let snapshot = try? decoder.decode(CollectionSnapshot.self, from: data),
              snapshot.username.caseInsensitiveCompare(username) == .orderedSame
        else { return nil }
        return snapshot
    }

    /// Pulls the whole collection page by page (through the client's rate limiter, never in
    /// parallel), then the custom fields, and caches the result.
    public func sync(client: DiscogsClient, username: String,
                     progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> CollectionSnapshot {
        var items: [CollectionItem] = []
        var page = 1
        var pages = 1
        repeat {
            let result = try await client.collectionPage(username: username, page: page)
            items += result.releases
            pages = max(1, result.pagination.pages)
            progress(SyncProgress(fetched: items.count, total: max(result.pagination.items, items.count)))
            page += 1
        } while page <= pages
        let fields = try await client.fields(username: username)
        let snapshot = CollectionSnapshot(username: username, items: items, fields: fields, syncedAt: Date())
        try save(snapshot)
        return snapshot
    }

    public func save(_ snapshot: CollectionSnapshot) throws {
        try ensureDirectory()
        try encoder.encode(snapshot).write(to: collectionURL, options: .atomic)
    }

    // MARK: Releases

    private func releaseURL(_ id: Int) -> URL {
        directory.appendingPathComponent("releases", isDirectory: true).appendingPathComponent("\(id).json")
    }

    public func cachedRelease(id: Int) -> DiscogsRelease? {
        guard let data = try? Data(contentsOf: releaseURL(id)) else { return nil }
        return try? decoder.decode(DiscogsRelease.self, from: data)
    }

    /// Cached release details, fetched (lazily, one at a time) when missing or when `refresh` is set.
    public func release(id: Int, client: DiscogsClient?, refresh: Bool = false) async throws -> DiscogsRelease {
        if !refresh, let cached = cachedRelease(id: id) { return cached }
        guard let client else {
            if let cached = cachedRelease(id: id) { return cached }
            throw DiscogsError.network(String(localized: "not signed in"))
        }
        let release = try await client.release(id: id)
        try ensureDirectory(releaseURL(id).deletingLastPathComponent())
        try encoder.encode(release).write(to: releaseURL(id), options: .atomic)
        return release
    }

    // MARK: Helpers

    private func ensureDirectory(_ url: URL? = nil) throws {
        try FileManager.default.createDirectory(at: url ?? directory, withIntermediateDirectories: true)
    }

    /// Removes everything cached (collection, releases, images).
    public func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

/// The owner's "Digitized" custom field (brief §6.2): found by name, case-insensitively.
public enum DigitizedField {
    public enum Status: Equatable, Sendable {
        case found(CollectionField)
        /// A field with that name exists but is a dropdown, which can't take a date.
        case wrongType(CollectionField)
        case missing
    }

    public static func status(in fields: [CollectionField], name: String) -> Status {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard let field = fields.first(where: { $0.name.trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare(wanted) == .orderedSame }) else { return .missing }
        return field.type == "dropdown" ? .wrongType(field) : .found(field)
    }
}
