import Foundation

// Discogs API shapes, matching the Android app's DTOs (checked against the live API there).
// Every field the API may leave out has a default, so one odd release never breaks a sync.

public struct Pagination: Codable, Sendable, Equatable {
    public var page: Int
    public var pages: Int
    public var items: Int

    public init(page: Int = 1, pages: Int = 1, items: Int = 0) {
        self.page = page
        self.pages = pages
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        pages = try c.decodeIfPresent(Int.self, forKey: .pages) ?? 1
        items = try c.decodeIfPresent(Int.self, forKey: .items) ?? 0
    }
}

public struct DiscogsArtist: Codable, Sendable, Equatable, Hashable {
    public var id: Int
    public var name: String
    /// Artist name variation as printed on this release; preferred when set.
    public var anv: String
    /// Word joining this artist to the next ("&", "Feat.", ",").
    public var join: String

    public init(id: Int = 0, name: String, anv: String = "", join: String = "") {
        self.id = id
        self.name = name
        self.anv = anv
        self.join = join
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        anv = try c.decodeIfPresent(String.self, forKey: .anv) ?? ""
        join = try c.decodeIfPresent(String.self, forKey: .join) ?? ""
    }
}

public struct DiscogsLabel: Codable, Sendable, Equatable, Hashable {
    public var id: Int
    public var name: String
    public var catno: String

    public init(id: Int = 0, name: String, catno: String = "") {
        self.id = id
        self.name = name
        self.catno = catno
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        catno = try c.decodeIfPresent(String.self, forKey: .catno) ?? ""
    }
}

public struct DiscogsFormat: Codable, Sendable, Equatable, Hashable {
    public var name: String
    /// Number of discs/items, as text in the API ("2").
    public var qty: String
    public var descriptions: [String]
    public var text: String?

    public init(name: String, qty: String = "1", descriptions: [String] = [], text: String? = nil) {
        self.name = name
        self.qty = qty
        self.descriptions = descriptions
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        qty = try c.decodeIfPresent(String.self, forKey: .qty) ?? "1"
        descriptions = try c.decodeIfPresent([String].self, forKey: .descriptions) ?? []
        text = try c.decodeIfPresent(String.self, forKey: .text)
    }

    public var quantity: Int { Int(qty) ?? 1 }
}

public struct BasicInformation: Codable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var year: Int
    public var thumb: String
    public var coverImage: String
    public var formats: [DiscogsFormat]
    public var labels: [DiscogsLabel]
    public var artists: [DiscogsArtist]
    public var genres: [String]
    public var styles: [String]

    enum CodingKeys: String, CodingKey {
        case id, title, year, thumb, formats, labels, artists, genres, styles
        case coverImage = "cover_image"
    }

    public init(id: Int, title: String, year: Int = 0, thumb: String = "", coverImage: String = "",
                formats: [DiscogsFormat] = [], labels: [DiscogsLabel] = [], artists: [DiscogsArtist] = [],
                genres: [String] = [], styles: [String] = []) {
        self.id = id
        self.title = title
        self.year = year
        self.thumb = thumb
        self.coverImage = coverImage
        self.formats = formats
        self.labels = labels
        self.artists = artists
        self.genres = genres
        self.styles = styles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year) ?? 0
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb) ?? ""
        coverImage = try c.decodeIfPresent(String.self, forKey: .coverImage) ?? ""
        formats = try c.decodeIfPresent([DiscogsFormat].self, forKey: .formats) ?? []
        labels = try c.decodeIfPresent([DiscogsLabel].self, forKey: .labels) ?? []
        artists = try c.decodeIfPresent([DiscogsArtist].self, forKey: .artists) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        styles = try c.decodeIfPresent([String].self, forKey: .styles) ?? []
    }
}

public struct FieldNote: Codable, Sendable, Equatable {
    public var fieldId: Int
    public var value: String

    enum CodingKeys: String, CodingKey {
        case fieldId = "field_id"
        case value
    }

    public init(fieldId: Int, value: String) {
        self.fieldId = fieldId
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fieldId = try c.decode(Int.self, forKey: .fieldId)
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
    }
}

/// One copy in the collection. A release owned twice appears twice, with different instance ids.
public struct CollectionItem: Codable, Sendable, Equatable, Identifiable {
    /// The release id.
    public var releaseId: Int
    public var instanceId: Int
    public var folderId: Int
    public var rating: Int
    public var dateAdded: String?
    public var basic: BasicInformation
    public var notes: [FieldNote]

    public var id: Int { instanceId }

    enum CodingKeys: String, CodingKey {
        case releaseId = "id"
        case instanceId = "instance_id"
        case folderId = "folder_id"
        case rating
        case dateAdded = "date_added"
        case basic = "basic_information"
        case notes
    }

    public init(releaseId: Int, instanceId: Int, folderId: Int, rating: Int = 0, dateAdded: String? = nil,
                basic: BasicInformation, notes: [FieldNote] = []) {
        self.releaseId = releaseId
        self.instanceId = instanceId
        self.folderId = folderId
        self.rating = rating
        self.dateAdded = dateAdded
        self.basic = basic
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        releaseId = try c.decode(Int.self, forKey: .releaseId)
        instanceId = try c.decode(Int.self, forKey: .instanceId)
        folderId = try c.decodeIfPresent(Int.self, forKey: .folderId) ?? 1
        rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        dateAdded = try c.decodeIfPresent(String.self, forKey: .dateAdded)
        basic = try c.decode(BasicInformation.self, forKey: .basic)
        notes = try c.decodeIfPresent([FieldNote].self, forKey: .notes) ?? []
    }

    public func note(_ fieldId: Int) -> String? {
        notes.first { $0.fieldId == fieldId }?.value
    }
}

public struct CollectionPage: Codable, Sendable {
    public var pagination: Pagination
    public var releases: [CollectionItem]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pagination = try c.decodeIfPresent(Pagination.self, forKey: .pagination) ?? Pagination()
        releases = try c.decodeIfPresent([CollectionItem].self, forKey: .releases) ?? []
    }
}

public struct CollectionField: Codable, Sendable, Equatable {
    public var id: Int
    public var name: String
    /// "textarea" or "dropdown".
    public var type: String

    public init(id: Int, name: String, type: String = "textarea") {
        self.id = id
        self.name = name
        self.type = type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "textarea"
    }
}

public struct FieldsResponse: Codable, Sendable {
    public var fields: [CollectionField]
}

public struct DiscogsTrack: Codable, Sendable, Equatable {
    public var position: String
    /// "track", "heading" or "index".
    public var type: String
    public var title: String
    public var duration: String
    public var artists: [DiscogsArtist]
    /// Present on "index" tracks: the parts of a medley or suite.
    public var subTracks: [DiscogsTrack]

    enum CodingKeys: String, CodingKey {
        case position, title, duration, artists
        case type = "type_"
        case subTracks = "sub_tracks"
    }

    public init(position: String, type: String = "track", title: String, duration: String = "",
                artists: [DiscogsArtist] = [], subTracks: [DiscogsTrack] = []) {
        self.position = position
        self.type = type
        self.title = title
        self.duration = duration
        self.artists = artists
        self.subTracks = subTracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decodeIfPresent(String.self, forKey: .position) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "track"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        duration = try c.decodeIfPresent(String.self, forKey: .duration) ?? ""
        artists = try c.decodeIfPresent([DiscogsArtist].self, forKey: .artists) ?? []
        subTracks = try c.decodeIfPresent([DiscogsTrack].self, forKey: .subTracks) ?? []
    }
}

public struct DiscogsImage: Codable, Sendable, Equatable {
    /// "primary" or "secondary".
    public var type: String
    public var uri: String
    public var uri150: String
    public var width: Int
    public var height: Int

    public init(type: String, uri: String, uri150: String = "", width: Int = 0, height: Int = 0) {
        self.type = type
        self.uri = uri
        self.uri150 = uri150
        self.width = width
        self.height = height
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        uri = try c.decodeIfPresent(String.self, forKey: .uri) ?? ""
        uri150 = try c.decodeIfPresent(String.self, forKey: .uri150) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
    }
}

/// `GET /releases/{id}`: only what the app uses.
public struct DiscogsRelease: Codable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var year: Int
    public var country: String?
    public var artists: [DiscogsArtist]
    public var labels: [DiscogsLabel]
    public var formats: [DiscogsFormat]
    public var genres: [String]
    public var styles: [String]
    public var tracklist: [DiscogsTrack]
    public var images: [DiscogsImage]

    public init(id: Int, title: String, year: Int = 0, country: String? = nil, artists: [DiscogsArtist] = [],
                labels: [DiscogsLabel] = [], formats: [DiscogsFormat] = [], genres: [String] = [],
                styles: [String] = [], tracklist: [DiscogsTrack] = [], images: [DiscogsImage] = []) {
        self.id = id
        self.title = title
        self.year = year
        self.country = country
        self.artists = artists
        self.labels = labels
        self.formats = formats
        self.genres = genres
        self.styles = styles
        self.tracklist = tracklist
        self.images = images
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year) ?? 0
        country = try c.decodeIfPresent(String.self, forKey: .country)
        artists = try c.decodeIfPresent([DiscogsArtist].self, forKey: .artists) ?? []
        labels = try c.decodeIfPresent([DiscogsLabel].self, forKey: .labels) ?? []
        formats = try c.decodeIfPresent([DiscogsFormat].self, forKey: .formats) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        styles = try c.decodeIfPresent([String].self, forKey: .styles) ?? []
        tracklist = try c.decodeIfPresent([DiscogsTrack].self, forKey: .tracklist) ?? []
        images = try c.decodeIfPresent([DiscogsImage].self, forKey: .images) ?? []
    }

    /// The primary image, else the first one.
    public var primaryImage: DiscogsImage? {
        images.first { $0.type == "primary" } ?? images.first
    }
}

/// One copy of a release, from `GET /users/{username}/collection/releases/{release_id}`.
public struct CollectionInstance: Codable, Sendable, Equatable {
    public var instanceId: Int
    public var folderId: Int

    enum CodingKeys: String, CodingKey {
        case instanceId = "instance_id"
        case folderId = "folder_id"
    }

    public init(instanceId: Int, folderId: Int) {
        self.instanceId = instanceId
        self.folderId = folderId
    }
}

struct InstancesResponse: Decodable, Sendable {
    var releases: [CollectionInstance]
}
