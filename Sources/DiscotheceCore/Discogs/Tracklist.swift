import Foundation

/// One song as it becomes a chapter.
public struct AlbumTrack: Codable, Sendable, Equatable, Hashable {
    /// Discogs position as printed, e.g. "A1", "1-B2", "Γ1"; may be empty.
    public var position: String
    public var title: String
    /// From Discogs; often missing.
    public var duration: TimeInterval?
    /// Set only when the track's artists differ from the album's (compilations, features).
    public var artist: String?

    public init(position: String, title: String, duration: TimeInterval? = nil, artist: String? = nil) {
        self.position = position
        self.title = title
        self.duration = duration
        self.artist = artist
    }

    /// "A1 · Song Title" (brief §3), or just the title when there's no position.
    public var chapterTitle: String {
        position.isEmpty ? title : "\(position) · \(title)"
    }
}

/// One side of one disc: what gets recorded as a single take.
public struct RecordSide: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// "A", "B", "AA", "Γ"…; empty when Discogs gives no side letters.
    public var letter: String
    /// 1-based.
    public var disc: Int
    public var tracks: [AlbumTrack]

    public var id: String { "\(disc)-\(letter)" }

    public init(letter: String, disc: Int, tracks: [AlbumTrack]) {
        self.letter = letter
        self.disc = disc
        self.tracks = tracks
    }

    /// Total of the Discogs durations, if every track has one.
    public var knownDuration: TimeInterval? {
        let durations = tracks.compactMap(\.duration)
        return durations.count == tracks.count && !durations.isEmpty ? durations.reduce(0, +) : nil
    }
}

public struct ParsedTracklist: Codable, Sendable, Equatable {
    public var sides: [RecordSide]
    /// True when Discogs positions carry no side letters (e.g. "1", "2", …): the owner has to say
    /// where each side ends, in the editor.
    public var needsSideAssignment: Bool

    public var discCount: Int { sides.map(\.disc).max() ?? 0 }
    public var trackCount: Int { sides.reduce(0) { $0 + $1.tracks.count } }
}

/// Turns a Discogs tracklist into discs and sides (brief §6.2).
public enum TracklistParser {
    public struct Position: Equatable, Sendable {
        /// Explicit disc from a "1-A1" prefix.
        public var disc: Int?
        /// Leading letters: "A", "AA", "Γ"; nil for numeric positions.
        public var side: String?
    }

    /// Splits a position like "1-A1", "A", "AA", "A1a", "12" or "" into disc prefix and side letters.
    public static func parsePosition(_ raw: String) -> Position {
        let s = raw.trimmingCharacters(in: .whitespaces)
        var rest = Substring(s)
        var disc: Int?
        // Disc prefix: digits then "-" or "." then a letter ("1-A1", "2.C3"). "1-1" (CD style) has no side.
        if let sep = rest.firstIndex(where: { $0 == "-" || $0 == "." }),
           let n = Int(rest[..<sep]), sep < rest.index(before: rest.endIndex) {
            disc = n
            rest = rest[rest.index(after: sep)...]
        }
        let letters = rest.prefix { $0.isLetter }
        return Position(disc: disc, side: letters.isEmpty ? nil : String(letters))
    }

    /// "4:31" → 271, "1:02:03" → 3723, "" → nil.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        let seconds = parts.reduce(0) { $0 * 60 + $1! }
        return seconds > 0 ? TimeInterval(seconds) : nil
    }

    public static func parse(_ tracklist: [DiscogsTrack], albumArtists: [DiscogsArtist] = []) -> ParsedTracklist {
        let albumArtist = Naming.displayArtist(albumArtists)

        // 1. Flatten: skip headings; an index becomes one track titled after the index,
        //    placed at its first sub-track's position.
        var flat: [(track: AlbumTrack, pos: Position)] = []
        for t in tracklist {
            switch t.type {
            case "heading":
                continue
            case "index":
                let position = t.position.isEmpty ? (t.subTracks.first?.position ?? "") : t.position
                let durations = t.subTracks.compactMap { parseDuration($0.duration) }
                let duration = parseDuration(t.duration)
                    ?? (durations.count == t.subTracks.count && !durations.isEmpty ? durations.reduce(0, +) : nil)
                flat.append((AlbumTrack(position: position, title: t.title, duration: duration,
                                        artist: trackArtist(t.artists, album: albumArtist)),
                             parsePosition(position)))
            default:
                guard !t.title.isEmpty || !t.position.isEmpty else { continue }
                flat.append((AlbumTrack(position: t.position, title: t.title, duration: parseDuration(t.duration),
                                        artist: trackArtist(t.artists, album: albumArtist)),
                             parsePosition(t.position)))
            }
        }

        let hasLetters = flat.contains { $0.pos.side != nil }
        guard hasLetters else {
            // Numeric or empty positions: one unassigned run; the editor asks where sides break.
            let tracks = flat.map(\.track)
            return ParsedTracklist(sides: tracks.isEmpty ? [] : [RecordSide(letter: "", disc: 1, tracks: tracks)],
                                   needsSideAssignment: !tracks.isEmpty)
        }

        // 2. Group consecutive tracks by (explicit disc, side letter). Tracks without a letter
        //    (hidden tracks, empty positions) stay on the side before them.
        var sides: [RecordSide] = []
        var explicitDiscs: [Int?] = []
        for (track, pos) in flat {
            if let letter = pos.side,
               sides.last.map({ $0.letter != letter || explicitDiscs.last! != pos.disc }) ?? true {
                sides.append(RecordSide(letter: letter, disc: 0, tracks: []))
                explicitDiscs.append(pos.disc)
            } else if sides.isEmpty {
                sides.append(RecordSide(letter: "", disc: 0, tracks: []))
                explicitDiscs.append(pos.disc)
            }
            sides[sides.count - 1].tracks.append(track)
        }

        // 3. Discs: an explicit prefix wins; otherwise two sides per disc in order (A/B = 1, C/D = 2).
        var implicitDisc = 1
        var sidesOnImplicitDisc = 0
        for i in sides.indices {
            if let disc = explicitDiscs[i] {
                sides[i].disc = disc
            } else {
                if sidesOnImplicitDisc == 2 {
                    implicitDisc += 1
                    sidesOnImplicitDisc = 0
                }
                sides[i].disc = implicitDisc
                sidesOnImplicitDisc += 1
            }
        }
        return ParsedTracklist(sides: sides, needsSideAssignment: false)
    }

    private static func trackArtist(_ artists: [DiscogsArtist], album: String) -> String? {
        guard !artists.isEmpty else { return nil }
        let name = Naming.displayArtist(artists)
        return name == album ? nil : name
    }
}
