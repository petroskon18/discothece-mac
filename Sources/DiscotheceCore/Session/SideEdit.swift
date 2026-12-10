import Foundation

/// The owner's markers for one side (brief §6.6): where it starts and ends, where each track
/// starts, and the chapter titles. Times are seconds in the side's take.
public struct SideEdit: Codable, Sendable, Equatable {
    public var start: Double
    /// Where the side ends. Follows "Keep run-out groove" until the owner moves it.
    public var end: Double
    public var endMoved: Bool
    /// Start of tracks 2…N, ascending.
    public var boundaries: [Double]
    /// Confidence of each boundary as suggested (1 once the owner moved it).
    public var confidences: [Double]
    /// One per track: "A1 · Song Title".
    public var titles: [String]
    /// The owner accepts a chapter count different from the tracklist.
    public var countOverride: Bool

    public init(start: Double, end: Double, endMoved: Bool = false, boundaries: [Double], confidences: [Double],
                titles: [String], countOverride: Bool = false) {
        self.start = start
        self.end = end
        self.endMoved = endMoved
        self.boundaries = boundaries
        self.confidences = confidences
        self.titles = titles
        self.countOverride = countOverride
    }

    public var chapterCount: Int { boundaries.count + 1 }

    /// Chapter start/end times, in take time.
    public var chapters: [(start: Double, end: Double)] {
        let points = [start] + boundaries + [end]
        return (0..<(points.count - 1)).map { (points[$0], points[$0 + 1]) }
    }

    public var length: Double { end - start }

    /// Smallest distance kept between neighbouring markers.
    public static let minimumSpacing = 1.0

    /// Moves marker `index` (0 = start, 1…n = boundaries, n+1 = end) as close to `time` as the
    /// neighbouring markers and the take's length allow.
    public mutating func move(marker index: Int, to time: Double, takeDuration: Double) {
        let points = [start] + boundaries + [end]
        guard points.indices.contains(index) else { return }
        let lower = index == 0 ? 0 : points[index - 1] + Self.minimumSpacing
        let upper = index == points.count - 1 ? takeDuration : points[index + 1] - Self.minimumSpacing
        guard upper >= lower else { return }
        let t = min(max(time, lower), upper)
        if index == 0 {
            start = t
        } else if index == points.count - 1 {
            end = t
            endMoved = true
        } else {
            boundaries[index - 1] = t
            confidences[index - 1] = 1
        }
    }

    /// Adds a track start at `time` (inside the side, not on top of another marker).
    @discardableResult
    public mutating func addBoundary(at time: Double) -> Bool {
        let points = [start] + boundaries + [end]
        guard time > start, time < end, points.allSatisfy({ abs($0 - time) >= Self.minimumSpacing }) else { return false }
        let index = boundaries.firstIndex { $0 > time } ?? boundaries.count
        boundaries.insert(time, at: index)
        confidences.insert(1, at: index)
        // The chapter that was split keeps its title; the new one gets a placeholder.
        titles.insert(String(localized: "Untitled"), at: min(index + 1, titles.count))
        return true
    }

    public mutating func removeBoundary(_ index: Int) {
        guard boundaries.indices.contains(index) else { return }
        boundaries.remove(at: index)
        confidences.remove(at: index)
        if titles.count > index + 1 { titles.remove(at: index + 1) }
    }
}

public enum EditIssue: Equatable, Sendable {
    case notRecorded
    /// Markers ≠ tracklist, and the owner hasn't accepted the difference.
    case countMismatch(chapters: Int, tracks: Int)
}

extension RecordingSession {
    /// Tracks per side once assigned: Discogs' own sides, or the owner's split of numeric tracklists.
    public func tracks(for side: PlannedSide) -> [AlbumTrack] {
        guard !unassignedTracks.isEmpty else { return side.tracks }
        let counts = trackCounts ?? Self.evenSplit(unassignedTracks.count, sides: sides.count)
        guard let index = sides.firstIndex(of: side), index < counts.count else { return [] }
        let first = counts.prefix(index).reduce(0, +)
        let n = counts[index]
        guard first < unassignedTracks.count else { return [] }
        return Array(unassignedTracks[first..<min(unassignedTracks.count, first + n)])
    }

    /// Splits `count` tracks over `sides` sides in order, earlier sides taking the remainder.
    public static func evenSplit(_ count: Int, sides: Int) -> [Int] {
        guard sides > 0 else { return [] }
        return (0..<sides).map { count / sides + ($0 < count % sides ? 1 : 0) }
    }

    /// Splits numeric tracklists by recorded side lengths, using Discogs durations when known.
    public func proportionalTrackCounts(sideLengths: [Double]) -> [Int] {
        let n = unassignedTracks.count
        guard n > 0, sideLengths.count == sides.count, sideLengths.allSatisfy({ $0 > 0 }) else {
            return Self.evenSplit(n, sides: sides.count)
        }
        let total = sideLengths.reduce(0, +)
        let durations = unassignedTracks.map { $0.duration }
        var counts = [Int](repeating: 0, count: sides.count)
        if durations.allSatisfy({ $0 != nil }) {
            // Each track goes to the side its midpoint falls on, in cumulative time.
            let trackTotal = durations.compactMap { $0 }.reduce(0, +)
            var t = 0.0
            for d in durations.compactMap({ $0 }) {
                let mid = (t + d / 2) / trackTotal * total
                var acc = 0.0, side = sides.count - 1
                for (i, length) in sideLengths.enumerated() {
                    acc += length
                    if mid < acc { side = i; break }
                }
                counts[side] += 1
                t += d
            }
        } else {
            var assigned = 0
            for i in sides.indices {
                let share = i == sides.count - 1 ? n - assigned
                    : Int((Double(n) * sideLengths[i] / total).rounded())
                counts[i] = max(0, min(n - assigned, share))
                assigned += counts[i]
            }
        }
        return counts
    }

    /// Suggested markers for one side from its take's analysis and features.
    public func suggestEdit(for side: PlannedSide, take: Take, features: HopFeatures, keepRunout: Bool) -> SideEdit {
        let analysis = take.analysis ?? SideAnalyzer.analyze(features)
        let start = analysis.start
        let end = analysis.end(keepRunout: keepRunout)
        let tracks = tracks(for: side)
        let count = max(1, tracks.count)
        let suggestions = BoundarySuggester.suggest(features, start: start, end: end, trackCount: count,
                                                    durations: tracks.map(\.duration))
        let titles = tracks.isEmpty ? [String(localized: "Side \(side.letter)")] : tracks.map(\.chapterTitle)
        return SideEdit(start: start, end: end, boundaries: suggestions.map(\.time),
                        confidences: suggestions.map(\.confidence), titles: titles)
    }

    /// What still stands between this session and export.
    public func issues(for side: PlannedSide) -> [EditIssue] {
        guard let edit = edits?[side.id], isRecorded(side) else { return [.notRecorded] }
        let tracks = max(1, tracks(for: side).count)
        if edit.chapterCount != tracks, !edit.countOverride {
            return [.countMismatch(chapters: edit.chapterCount, tracks: tracks)]
        }
        return []
    }

    public var isReadyForExport: Bool {
        isComplete && sides.allSatisfy { issues(for: $0).isEmpty }
    }
}
