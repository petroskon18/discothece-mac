import Foundation

/// One side to record, in play order.
public struct PlannedSide: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var disc: Int
    public var letter: String
    public var tracks: [AlbumTrack]

    public init(disc: Int, letter: String, tracks: [AlbumTrack]) {
        id = "\(disc)-\(letter)"
        self.disc = disc
        self.letter = letter
        self.tracks = tracks
    }

    /// "Disc 1 — Side A".
    public var label: String { String(localized: "Disc \(disc) — Side \(letter)") }
}

/// One recording of one side. A side may be recorded more than once; the latest take counts.
public struct Take: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var sideId: String
    /// File names inside the session folder.
    public var audioFile: String
    public var featuresFile: String
    public var sampleRate: Double
    public var frames: Int64
    /// Audio blocks with a sample at or above −0.5 dBFS.
    public var clippedBlocks: Int
    /// The input went away mid-side; what was written is kept.
    public var interrupted: Bool
    public var recordedAt: Date
    public var analysis: SideAnalysis?

    public init(id: UUID, sideId: String, audioFile: String, featuresFile: String, sampleRate: Double, frames: Int64,
                clippedBlocks: Int, interrupted: Bool, recordedAt: Date, analysis: SideAnalysis?) {
        self.id = id
        self.sideId = sideId
        self.audioFile = audioFile
        self.featuresFile = featuresFile
        self.sampleRate = sampleRate
        self.frames = frames
        self.clippedBlocks = clippedBlocks
        self.interrupted = interrupted
        self.recordedAt = recordedAt
        self.analysis = analysis
    }

    public var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
    public var clipped: Bool { clippedBlocks > 0 }
}

/// `Release → [Side] → Take` (brief §6.4). Saved after every side so it survives quitting.
public struct RecordingSession: Codable, Sendable, Equatable, Identifiable {
    public var releaseId: Int
    /// The collection copy being digitized.
    public var instanceId: Int
    public var title: String
    public var artist: String
    public var year: Int
    public var coverURL: String
    public var sides: [PlannedSide]
    /// Tracks Discogs didn't place on a side (numeric positions); assigned in the editor.
    public var unassignedTracks: [AlbumTrack]
    public var takes: [Take]
    /// The editor's markers per side id (nil until the editor first opens).
    public var edits: [String: SideEdit]?
    /// The owner's split of `unassignedTracks` over the sides (nil: split evenly).
    public var trackCounts: [Int]?
    /// Every export so far, newest last.
    public var exports: [ExportRecord]?
    /// When the raw takes were moved to the Trash after export (nil: still kept).
    public var rawTakesRemovedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public var id: Int { instanceId }

    public func take(for sideId: String) -> Take? {
        takes.last { $0.sideId == sideId }
    }

    public func isRecorded(_ side: PlannedSide) -> Bool {
        take(for: side.id).map { !$0.interrupted } ?? false
    }

    /// The first side without a finished take; nil when every side is recorded.
    public var nextSide: PlannedSide? {
        sides.first { !isRecorded($0) }
    }

    public var isComplete: Bool { !sides.isEmpty && nextSide == nil }

    /// Plans the sides from the parsed tracklist. Without side letters, plans two sides per disc
    /// from the format quantity (at least one disc) and leaves the tracks for the editor.
    public static func plan(entry: LibraryEntry, release: DiscogsRelease?) -> RecordingSession {
        let parsed = release.map { TracklistParser.parse($0.tracklist, albumArtists: $0.artists) }
        var sides: [PlannedSide] = []
        var unassigned: [AlbumTrack] = []
        if let parsed, !parsed.needsSideAssignment, !parsed.sides.isEmpty {
            sides = parsed.sides.map { PlannedSide(disc: $0.disc, letter: $0.letter, tracks: $0.tracks) }
        } else {
            unassigned = parsed?.sides.flatMap(\.tracks) ?? []
            let formats = release?.formats ?? entry.item.basic.formats
            let vinyl = formats.filter { $0.name == "Vinyl" }
            let discs = max(1, vinyl.isEmpty ? 1 : vinyl.reduce(0) { $0 + $1.quantity })
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
            for i in 0..<min(discs * 2, letters.count) {
                sides.append(PlannedSide(disc: i / 2 + 1, letter: letters[i], tracks: []))
            }
        }
        let cover = release?.primaryImage?.uri ?? entry.item.basic.coverImage
        return RecordingSession(
            releaseId: entry.releaseId, instanceId: entry.id, title: entry.title, artist: entry.artist,
            year: entry.year, coverURL: cover, sides: sides, unassignedTracks: unassigned, takes: [],
            edits: nil, trackCounts: nil, exports: nil, rawTakesRemovedAt: nil, createdAt: Date(), updatedAt: Date())
    }
}

/// Sessions and their takes, in `~/Library/Application Support/Discothece/Sessions/<instance id>/`.
public struct SessionStore: Sendable {
    public let root: URL

    public init(root: URL = SessionStore.defaultRoot) {
        self.root = root
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Discothece", isDirectory: true)
            .appendingPathComponent("Sessions", isDirectory: true)
    }

    public func folder(for instanceId: Int) -> URL {
        root.appendingPathComponent(String(instanceId), isDirectory: true)
    }

    private func sessionURL(_ instanceId: Int) -> URL {
        folder(for: instanceId).appendingPathComponent("session.json")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func load(instanceId: Int) -> RecordingSession? {
        guard let data = try? Data(contentsOf: sessionURL(instanceId)) else { return nil }
        return try? Self.decoder.decode(RecordingSession.self, from: data)
    }

    public func save(_ session: RecordingSession) throws {
        var session = session
        session.updatedAt = Date()
        try FileManager.default.createDirectory(at: folder(for: session.instanceId), withIntermediateDirectories: true)
        try Self.encoder.encode(session).write(to: sessionURL(session.instanceId), options: .atomic)
    }

    /// Every saved session, most recently touched first.
    public func all() -> [RecordingSession] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { Int($0.lastPathComponent).flatMap(load) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// A fresh file name pair for a new take of `side`.
    public func newTakeFiles(for side: PlannedSide, in session: RecordingSession) -> (audio: URL, features: URL) {
        let n = session.takes.filter { $0.sideId == side.id }.count + 1
        let base = "side-\(side.disc)\(side.letter)-take\(n)-\(UUID().uuidString.prefix(6))"
        let folder = folder(for: session.instanceId)
        return (folder.appendingPathComponent(base + ".caf"), folder.appendingPathComponent(base + ".hops"))
    }

    public func url(_ file: String, in session: RecordingSession) -> URL {
        folder(for: session.instanceId).appendingPathComponent(file)
    }

    public func features(of take: Take, in session: RecordingSession) -> HopFeatures? {
        (try? Data(contentsOf: url(take.featuresFile, in: session))).flatMap { try? HopFeatures(data: $0) }
    }

    /// Deletes a take's files and removes it from the session.
    public func discard(_ take: Take, from session: inout RecordingSession) throws {
        try? FileManager.default.removeItem(at: url(take.audioFile, in: session))
        try? FileManager.default.removeItem(at: url(take.featuresFile, in: session))
        session.takes.removeAll { $0.id == take.id }
        try save(session)
    }

    /// Deletes the whole session folder.
    public func delete(_ session: RecordingSession) throws {
        try FileManager.default.removeItem(at: folder(for: session.instanceId))
    }
}
