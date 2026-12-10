import Foundation
import Testing
@testable import DiscotheceCore

@Suite struct BoundarySuggesterTests {
    /// Three songs (40 s, 50 s, 35 s) with 2 s and 1.5 s gaps. Returns the side and the true gap centres.
    func threeSongs(crackleInGaps: Bool = false) -> (SyntheticSide, start: Double, end: Double, gaps: [Double]) {
        var side = SyntheticSide()
        side.noise(1)
        side.click()
        side.noise(1)
        let start = 0.5
        side.music(40)
        var gaps: [Double] = []
        let g1 = side.time
        side.noise(1)
        if crackleInGaps { side.click(amplitude: 0.2) }
        side.noise(1)
        gaps.append(g1 + 1)
        side.music(50)
        let g2 = side.time
        side.noise(1.5)
        gaps.append(g2 + 0.75)
        side.music(35, fadeOut: 3)
        side.noise(2)
        return (side, start, side.time, gaps)
    }

    @Test func durationsSnapToTheRealGaps() {
        let (side, start, end, gaps) = threeSongs()
        // Discogs durations are a little off, as they often are.
        let found = BoundarySuggester.suggest(side.features, start: start, end: end, trackCount: 3,
                                              durations: [43, 49, 37])
        #expect(found.count == 2)
        for (s, truth) in zip(found, gaps) {
            #expect(abs(s.time - truth) <= 0.5)
            #expect(s.confidence >= BoundarySuggester.lowConfidence)
        }
    }

    @Test func silenceDetectionWithoutDurations() {
        let (side, start, end, gaps) = threeSongs(crackleInGaps: true)
        let found = BoundarySuggester.suggest(side.features, start: start, end: end, trackCount: 3)
        #expect(found.count == 2)
        for (s, truth) in zip(found, gaps) {
            #expect(abs(s.time - truth) <= 0.5)
        }
    }

    @Test func tooManyGapsKeepsTheDeepestAndLongest() {
        let (side, start, end, gaps) = threeSongs()
        // Only two tracks according to Discogs: the 2 s gap wins over the 1.5 s one.
        let found = BoundarySuggester.suggest(side.features, start: start, end: end, trackCount: 2)
        #expect(found.count == 1)
        #expect(abs(found[0].time - gaps[0]) <= 0.5)
    }

    @Test func seamlessTracksArePlacedEvenlyAndFlagged() {
        var side = SyntheticSide()
        side.noise(0.5)
        side.music(120)
        let found = BoundarySuggester.suggest(side.features, start: 0.5, end: 120.5, trackCount: 3)
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.confidence < BoundarySuggester.lowConfidence })
        #expect(abs(found[0].time - 40.5) < 1 && abs(found[1].time - 80.5) < 1)
    }

    @Test func oneTrackNeedsNoBoundaries() {
        let (side, start, end, _) = threeSongs()
        #expect(BoundarySuggester.suggest(side.features, start: start, end: end, trackCount: 1).isEmpty)
    }
}

@Suite struct SideEditTests {
    func edit() -> SideEdit {
        SideEdit(start: 1, end: 100, boundaries: [30, 60], confidences: [0.9, 0.2],
                 titles: ["A1 · One", "A2 · Two", "A3 · Three"])
    }

    @Test func markersStayInOrder() {
        var e = edit()
        e.move(marker: 1, to: 70, takeDuration: 110)    // can't pass the next boundary
        #expect(e.boundaries[0] == 59)
        #expect(e.confidences[0] == 1)
        e.move(marker: 0, to: -5, takeDuration: 110)
        #expect(e.start == 0)
        e.move(marker: 3, to: 500, takeDuration: 110)
        #expect(e.end == 110 && e.endMoved)
        #expect(e.chapters.map(\.start) == [0, 59, 60])
    }

    @Test func addAndRemoveTrackMarks() {
        var e = edit()
        let added = e.addBoundary(at: 45)
        #expect(added)
        #expect(e.boundaries == [30, 45, 60])
        #expect(e.titles == ["A1 · One", "A2 · Two", "Untitled", "A3 · Three"])
        let tooClose = e.addBoundary(at: 45.5)          // too close to another mark
        #expect(!tooClose)
        e.removeBoundary(1)
        #expect(e == edit())
    }

    @Test func numericTracklistsSplitBySideLength() {
        var session = RecordingSession.plan(
            entry: LibraryEntry(item: CollectionItem(releaseId: 1, instanceId: 2, folderId: 1,
                                                     basic: BasicInformation(id: 1, title: "T")), digitizedFieldId: nil),
            release: DiscogsRelease(id: 1, title: "T", formats: [DiscogsFormat(name: "Vinyl", descriptions: ["LP"])],
                                    tracklist: (1...5).map { DiscogsTrack(position: "\($0)", title: "t\($0)") }))
        #expect(session.sides.count == 2)
        #expect(session.tracks(for: session.sides[0]).count == 3)   // even split, A takes the remainder
        #expect(session.proportionalTrackCounts(sideLengths: [600, 900]) == [2, 3])
        session.trackCounts = [1, 4]
        #expect(session.tracks(for: session.sides[1]).map(\.title) == ["t2", "t3", "t4", "t5"])
    }

    @Test func durationsDecideWhichSideATrackIsOn() {
        let tracks = [AlbumTrack(position: "1", title: "a", duration: 300), AlbumTrack(position: "2", title: "b", duration: 300),
                      AlbumTrack(position: "3", title: "c", duration: 600)]
        var session = RecordingSession.plan(
            entry: LibraryEntry(item: CollectionItem(releaseId: 1, instanceId: 2, folderId: 1,
                                                     basic: BasicInformation(id: 1, title: "T")), digitizedFieldId: nil),
            release: nil)
        session.unassignedTracks = tracks
        #expect(session.proportionalTrackCounts(sideLengths: [610, 605]) == [2, 1])
    }

    @Test func countMismatchBlocksExportUntilOverridden() {
        var session = RecordingSession.plan(
            entry: LibraryEntry(item: CollectionItem(releaseId: 1, instanceId: 2, folderId: 1,
                                                     basic: BasicInformation(id: 1, title: "T")), digitizedFieldId: nil),
            release: DiscogsRelease(id: 1, title: "T", tracklist: [
                DiscogsTrack(position: "A1", title: "a"), DiscogsTrack(position: "A2", title: "b")]))
        let side = session.sides[0]
        session.takes = [Take(id: UUID(), sideId: side.id, audioFile: "a.caf", featuresFile: "a.hops", sampleRate: 1,
                              frames: 100, clippedBlocks: 0, interrupted: false, recordedAt: Date(), analysis: nil)]
        #expect(session.issues(for: side) == [.notRecorded])   // no markers yet
        session.edits = [side.id: SideEdit(start: 0, end: 100, boundaries: [], confidences: [], titles: ["A1 · a"])]
        #expect(session.issues(for: side) == [.countMismatch(chapters: 1, tracks: 2)])
        session.edits?[side.id]?.countOverride = true
        #expect(session.isReadyForExport)
    }
}
