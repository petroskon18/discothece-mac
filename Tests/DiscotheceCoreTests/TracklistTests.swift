import Foundation
import Testing
@testable import DiscotheceCore

private func t(_ position: String, _ title: String, _ duration: String = "", type: String = "track",
               sub: [DiscogsTrack] = [], artists: [DiscogsArtist] = []) -> DiscogsTrack {
    DiscogsTrack(position: position, type: type, title: title, duration: duration, artists: artists, subTracks: sub)
}

private func shape(_ parsed: ParsedTracklist) -> [String] {
    parsed.sides.map { "\($0.disc)\($0.letter):\($0.tracks.count)" }
}

@Suite struct TracklistParsingTests {
    @Test func positions() {
        #expect(TracklistParser.parsePosition("A1") == .init(disc: nil, side: "A"))
        #expect(TracklistParser.parsePosition("AA") == .init(disc: nil, side: "AA"))
        #expect(TracklistParser.parsePosition("A1a") == .init(disc: nil, side: "A"))
        #expect(TracklistParser.parsePosition("1-A1") == .init(disc: 1, side: "A"))
        #expect(TracklistParser.parsePosition("2.C3") == .init(disc: 2, side: "C"))
        #expect(TracklistParser.parsePosition("Γ1") == .init(disc: nil, side: "Γ"))
        #expect(TracklistParser.parsePosition("12") == .init(disc: nil, side: nil))
        #expect(TracklistParser.parsePosition("1-1") == .init(disc: 1, side: nil))
        #expect(TracklistParser.parsePosition("") == .init(disc: nil, side: nil))
    }

    @Test func durations() {
        #expect(TracklistParser.parseDuration("4:31") == 271)
        #expect(TracklistParser.parseDuration("1:02:03") == 3723)
        #expect(TracklistParser.parseDuration("") == nil)
        #expect(TracklistParser.parseDuration("4'31") == nil)
    }

    @Test func singleLP() {
        let parsed = TracklistParser.parse([
            t("A1", "One", "3:00"), t("A2", "Two", "4:00"),
            t("B1", "Three", "5:00"), t("B2", "Four", "2:30"),
        ])
        #expect(shape(parsed) == ["1A:2", "1B:2"])
        #expect(parsed.discCount == 1)
        #expect(parsed.sides[0].knownDuration == 420)
        #expect(parsed.sides[0].tracks[0].chapterTitle == "A1 · One")
        #expect(!parsed.needsSideAssignment)
    }

    @Test func doubleLPWithHeadingsAndMissingDurations() {
        let parsed = TracklistParser.parse([
            t("", "Record One", type: "heading"),
            t("A1", "a"), t("A2", "b"),
            t("B1", "c"),
            t("", "Record Two", type: "heading"),
            t("C1", "d"), t("D1", "e"), t("D2", "f"),
        ])
        #expect(shape(parsed) == ["1A:2", "1B:1", "2C:1", "2D:2"])
        #expect(parsed.discCount == 2)
        #expect(parsed.sides[0].knownDuration == nil)
    }

    @Test func greekSideLetters() {
        // Greek pressings letter sides Α, Β, Γ, Δ.
        let parsed = TracklistParser.parse([t("A1", "Μόνο Ψέματα"), t("B1", "Ο Λωτοφάγος"), t("Γ1", "Άγρια Ορχιδέα"), t("Δ1", "x")])
        #expect(shape(parsed) == ["1A:1", "1B:1", "2Γ:1", "2Δ:1"])
    }

    @Test func sevenInchSingleAndAASide() {
        #expect(shape(TracklistParser.parse([t("A", "Hit"), t("B", "Flip")])) == ["1A:1", "1B:1"])
        #expect(shape(TracklistParser.parse([t("A", "Hit"), t("AA", "Other hit")])) == ["1A:1", "1AA:1"])
    }

    @Test func explicitDiscPrefixesWin() {
        let parsed = TracklistParser.parse([t("1-A1", "a"), t("1-B1", "b"), t("2-A1", "c"), t("2-B1", "d")])
        #expect(shape(parsed) == ["1A:1", "1B:1", "2A:1", "2B:1"])
    }

    @Test func indexTrackBecomesOneChapter() {
        let parsed = TracklistParser.parse([
            t("A1", "Intro", "1:00"),
            t("", "Suite", type: "index", sub: [t("A2a", "Part I", "2:00"), t("A2b", "Part II", "3:00")]),
            t("B1", "Outro"),
        ])
        #expect(shape(parsed) == ["1A:2", "1B:1"])
        #expect(parsed.sides[0].tracks[1] == AlbumTrack(position: "A2a", title: "Suite", duration: 300))
    }

    @Test func subPositionsStayOnTheirSide() {
        let parsed = TracklistParser.parse([t("A1a", "x"), t("A1b", "y"), t("B1", "z")])
        #expect(shape(parsed) == ["1A:2", "1B:1"])
    }

    @Test func hiddenTrackWithoutPositionStaysOnSide() {
        let parsed = TracklistParser.parse([t("A1", "x"), t("B1", "y"), t("", "Untitled hidden track")])
        #expect(shape(parsed) == ["1A:1", "1B:2"])
    }

    @Test func numericPositionsNeedSideAssignment() {
        let parsed = TracklistParser.parse([t("1", "a"), t("2", "b"), t("3", "c")])
        #expect(parsed.needsSideAssignment)
        #expect(parsed.trackCount == 3)
        #expect(parsed.sides.count == 1)
    }

    @Test func emptyTracklist() {
        let parsed = TracklistParser.parse([])
        #expect(parsed.sides.isEmpty)
        #expect(!parsed.needsSideAssignment)
    }

    @Test func trackArtistOnlyWhenDifferent() {
        let album = [DiscogsArtist(name: "Various")]
        let parsed = TracklistParser.parse([
            t("A1", "x", artists: [DiscogsArtist(name: "Someone (2)")]),
            t("A2", "y", artists: [DiscogsArtist(name: "Various")]),
        ], albumArtists: album)
        #expect(parsed.sides[0].tracks[0].artist == "Someone")
        #expect(parsed.sides[0].tracks[1].artist == nil)
    }
}

@Suite struct NamingTests {
    @Test func disambiguationIsStripped() {
        #expect(Naming.stripDisambiguation("Nirvana (2)") == "Nirvana")
        #expect(Naming.stripDisambiguation("Studio (Live)") == "Studio (Live)")
    }

    @Test func artistsJoinLikeDiscogs() {
        let artists = [
            DiscogsArtist(name: "Simon (3)", join: "&"),
            DiscogsArtist(name: "Garfunkel", anv: "Art Garfunkel", join: ","),
            DiscogsArtist(name: "Third"),
        ]
        #expect(Naming.displayArtist(artists) == "Simon & Art Garfunkel, Third")
        #expect(Naming.displayArtist([]) == "Unknown artist")
    }

    @Test func sortKeyIgnoresThe() {
        #expect(Naming.artistSortKey("The Beatles") == "beatles")
    }

    @Test func formatSummaryAndLabelLine() {
        let formats = [DiscogsFormat(name: "Vinyl", qty: "2", descriptions: ["LP", "Album"]), DiscogsFormat(name: "Vinyl", descriptions: ["7\""])]
        #expect(Naming.formatSummary(formats) == "2×Vinyl, LP, Album + Vinyl, 7\"")
        #expect(Naming.labelLine([DiscogsLabel(name: "Inner Ear", catno: "INN 227L")]) == "Inner Ear · INN 227L")
        #expect(Naming.labelLine([DiscogsLabel(name: "Self (2)", catno: "none")]) == "Self")
    }

    @Test func formatKinds() {
        #expect(FormatKind.kinds(of: [DiscogsFormat(name: "Vinyl", descriptions: ["LP", "Album"])]) == [.lp])
        #expect(FormatKind.kinds(of: [DiscogsFormat(name: "Vinyl", descriptions: ["12\"", "45 RPM", "Single"])]) == [.twelveInch])
        #expect(FormatKind.kinds(of: [DiscogsFormat(name: "Vinyl", descriptions: ["7\"", "Single"])]) == [.sevenInch])
        #expect(FormatKind.kinds(of: [DiscogsFormat(name: "Box Set"), DiscogsFormat(name: "Vinyl", qty: "5", descriptions: ["LP"])]) == [.boxSet, .lp])
        #expect(FormatKind.kinds(of: [DiscogsFormat(name: "CD", descriptions: ["Album"])]) == [.other])
    }
}
