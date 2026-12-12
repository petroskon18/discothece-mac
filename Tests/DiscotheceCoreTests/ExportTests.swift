import Foundation
import Testing
@testable import DiscotheceCore

/// A two-sided session with markers, for export tests. Side A: 2 tracks, side B: 1 track.
func exportSession(rateA: Double = 96_000, rateB: Double = 96_000, framesA: Int64? = nil, framesB: Int64? = nil) -> RecordingSession {
    var session = RecordingSession.plan(
        entry: LibraryEntry(item: CollectionItem(releaseId: 42, instanceId: 7, folderId: 1,
                                                 basic: BasicInformation(id: 42, title: "Ride: Lonesome")),
                            digitizedFieldId: nil),
        release: DiscogsRelease(id: 42, title: "Ride: Lonesome", year: 1999,
                                artists: [DiscogsArtist(name: "Ελένη (2)")],
                                tracklist: [DiscogsTrack(position: "A1", title: "One"),
                                            DiscogsTrack(position: "A2", title: "Two"),
                                            DiscogsTrack(position: "B1", title: "Three")]))
    let a = session.sides[0], b = session.sides[1]
    session.takes = [
        Take(id: UUID(), sideId: a.id, audioFile: "a.caf", featuresFile: "a.hops", sampleRate: rateA,
             frames: framesA ?? Int64(12 * rateA), clippedBlocks: 0, interrupted: false, recordedAt: Date(), analysis: nil),
        Take(id: UUID(), sideId: b.id, audioFile: "b.caf", featuresFile: "b.hops", sampleRate: rateB,
             frames: framesB ?? Int64(9 * rateB), clippedBlocks: 0, interrupted: false, recordedAt: Date(), analysis: nil),
    ]
    session.edits = [
        a.id: SideEdit(start: 1, end: 11, boundaries: [6], confidences: [1], titles: ["A1 · One", "A2 · Two"]),
        b.id: SideEdit(start: 0.5, end: 8.5, boundaries: [], confidences: [], titles: ["B1 · Three"]),
    ]
    return session
}

@Suite struct ExportPlanTests {
    let dir = URL(fileURLWithPath: "/takes")

    @Test func chaptersRunAcrossSidesWithNoGap() throws {
        let plan = try ExportPlan.make(session: exportSession(), release: nil, takeURL: { dir.appendingPathComponent($0.audioFile) })
        #expect(plan.chapters.map(\.title) == ["A1 · One", "A2 · Two", "B1 · Three"])
        #expect(plan.chapters.map(\.start) == [0, 5, 10])
        #expect(plan.chapters.map(\.end) == [5, 10, 18])
        #expect(plan.segments.map(\.startFrame) == [96_000, 48_000])
        #expect(plan.segments.map(\.endFrame) == [1_056_000, 816_000])
        #expect(plan.duration == 18)
    }

    @Test func sideOffsetsFollowEachTakesOwnRate() throws {
        let plan = try ExportPlan.make(session: exportSession(rateA: 44_100), release: nil,
                                       takeURL: { dir.appendingPathComponent($0.audioFile) })
        #expect(plan.sampleRate == 96_000)
        #expect(plan.segments[0].startFrame == 44_100)
        #expect(abs(plan.chapters[2].start - 10) < 1e-9)
    }

    @Test func marksPastTheEndOfATakeAreClamped() throws {
        let plan = try ExportPlan.make(session: exportSession(framesA: 960_000), release: nil,
                                       takeURL: { dir.appendingPathComponent($0.audioFile) })
        #expect(plan.segments[0].endFrame == 960_000)
        #expect(plan.chapters[1].end == 9)
    }

    @Test func notReadyIsRefused() {
        var session = exportSession()
        session.edits?["1-A"]?.boundaries = []
        session.edits?["1-A"]?.confidences = []
        #expect(throws: ExportPlanError.notReady) {
            try ExportPlan.make(session: session, release: nil, takeURL: { dir.appendingPathComponent($0.audioFile) })
        }
    }

    @Test func tagsFromDiscogs() throws {
        let release = DiscogsRelease(id: 42, title: "Ride: Lonesome", year: 1999,
                                     artists: [DiscogsArtist(name: "Ελένη (2)", join: "&"), DiscogsArtist(name: "Bob")],
                                     genres: ["Rock", "Pop"], styles: ["Indie", "Lo-Fi"],
                                     images: [DiscogsImage(type: "primary", uri: "https://i.discogs.com/x.jpg")])
        let plan = try ExportPlan.make(session: exportSession(), release: release,
                                       takeURL: { dir.appendingPathComponent($0.audioFile) })
        let tags = Dictionary(uniqueKeysWithValues: plan.tags.map { ($0.key, $0.value) })
        #expect(tags["artist"] == "Ελένη & Bob")
        #expect(tags["album_artist"] == "Ελένη & Bob")
        #expect(tags["album"] == "Ride: Lonesome")
        #expect(tags["date"] == "1999")
        #expect(tags["genre"] == "Rock")
        #expect(tags["grouping"] == "Indie, Lo-Fi")
        #expect(tags["comment"] == "Discogs release 42 — https://www.discogs.com/release/42")
        #expect(plan.baseName == "Ελένη & Bob - Ride- Lonesome (1999)")
        #expect(plan.coverURL?.absoluteString == "https://i.discogs.com/x.jpg")
    }

    @Test func fileNamesKeepUnicodeAndReplaceOnlySlashAndColon() {
        #expect(ExportPlan.fileName(artist: "AC/DC", title: "Back: In Black?", year: 1980) == "AC-DC - Back- In Black? (1980)")
        #expect(ExportPlan.fileName(artist: "Dēmos", title: "Ψ", year: 0) == "Dēmos - Ψ")
        #expect(ExportPlan.fileName(artist: ".", title: "x", year: 0) == " - x")
    }

    @Test func ffmetadataEscapesSpecialCharacters() throws {
        var session = exportSession()
        session.edits?["1-A"]?.titles = ["A1 · a=b; #c\\d", "A2"]
        let plan = try ExportPlan.make(session: session, release: nil, takeURL: { dir.appendingPathComponent($0.audioFile) })
        let meta = plan.ffmetadata()
        #expect(meta.hasPrefix(";FFMETADATA1\n"))
        #expect(meta.contains("title=A1 · a\\=b\\; \\#c\\\\d\n"))
        #expect(meta.contains("START=5000\nEND=10000\n"))
    }

    @Test func ipodArgumentsAvoidPNSWithoutAudioToolbox() throws {
        let plan = try ExportPlan.make(session: exportSession(), release: nil, takeURL: { dir.appendingPathComponent($0.audioFile) })
        let u = URL(fileURLWithPath: "/x")
        let native = plan.ipodArguments(album: u, chapters: u, cover: nil, output: u, gainDB: -2, soxr: false, audioToolbox: false)
        #expect(native.contains("-aac_pns"))
        let apple = plan.ipodArguments(album: u, chapters: u, cover: nil, output: u, gainDB: -2, soxr: true, audioToolbox: true)
        #expect(apple.contains("aac_at") && !apple.contains("-aac_pns"))
        #expect(apple.contains("256k") && apple.contains("media_type=2"))
        #expect(apple.joined(separator: " ").contains("volume=-2.00dB"))
    }
}

@Suite struct LoudnessTests {
    let summary = """
    [Parsed_ebur128_1 @ 0x1] Summary:

      Integrated loudness:
        I:         -21.8 LUFS
        Threshold: -31.8 LUFS

      Loudness range:
        LRA:         0.0 LU

      True peak:
        Peak:       -3.4 dBFS
    """

    @Test func parsesTheSummary() {
        let m = LoudnessMeasurement.parse(summary)
        #expect(m == LoudnessMeasurement(integratedLUFS: -21.8, truePeakDBFS: -3.4))
    }

    @Test func gainStopsAtTheTruePeakCeiling() {
        let m = LoudnessMeasurement(integratedLUFS: -21.8, truePeakDBFS: -3.4)
        #expect(abs(m.gain(target: -16, ceiling: -1) - 2.4) < 1e-9)       // limited by the peak
        let quiet = LoudnessMeasurement(integratedLUFS: -24, truePeakDBFS: -15)
        #expect(abs(quiet.gain(target: -16, ceiling: -1) - 8) < 1e-9)
        let loud = LoudnessMeasurement(integratedLUFS: -9, truePeakDBFS: 0.5)
        #expect(abs(loud.gain(target: -16, ceiling: -1) - -7) < 1e-9)
        #expect(LoudnessMeasurement(integratedLUFS: -.infinity, truePeakDBFS: -.infinity).gain(target: -16, ceiling: -1) == 0)
    }
}

/// Runs the real FFmpeg on a short synthetic album (brief §8, "Export tests").
@Suite(.serialized) struct FFmpegExportTests {
    /// FFmpeg as the app finds it, or the build in $DISCOTHECE_TEST_FFMPEG_DIR (to test the one
    /// scripts/build-ffmpeg.sh makes before it is bundled).
    static func tools() async -> FFmpegTools? {
        if let dir = ProcessInfo.processInfo.environment["DISCOTHECE_TEST_FFMPEG_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            return await FFmpegLocator.inspect(ffmpeg: url.appendingPathComponent("ffmpeg"),
                                               ffprobe: url.appendingPathComponent("ffprobe"), source: .other)
        }
        return await FFmpegLocator.locate()
    }

    @Test func exportsBothFilesWithChaptersTagsAndCover() async throws {
        guard let tools = await Self.tools(), tools.isUsable, let ffprobe = tools.ffprobe else {
            print("FFmpeg not found; skipping the export test")
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("discothece-export-\(UUID().uuidString)")
        let takes = root.appendingPathComponent("takes", isDirectory: true)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Test tones and the cover come from lavfi, which the slim bundled build leaves out.
        let maker = await FFmpegLocator.locate()?.ffmpeg ?? tools.ffmpeg

        // Side A at 96 kHz (12 s), side B at 48 kHz (9 s): tones, quiet enough that the gain is positive.
        for (name, rate, seconds, freq) in [("a.caf", 96_000, 12, 440), ("b.caf", 48_000, 9, 660)] {
            let r = try await ProcessRunner.run(maker, [
                "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                "-i", "sine=frequency=\(freq):sample_rate=\(rate):duration=\(seconds)",
                "-af", "volume=-12dB", "-ac", "2", "-c:a", "pcm_s24le", takes.appendingPathComponent(name).path])
            #expect(r.status == 0)
        }
        let coverURL = root.appendingPathComponent("c.jpg")
        _ = try await ProcessRunner.run(maker, ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                                "-i", "color=c=red:s=300x300:d=1", "-frames:v", "1", coverURL.path])
        let cover = try Data(contentsOf: coverURL)

        let session = exportSession(rateA: 96_000, rateB: 48_000)
        let plan = try ExportPlan.make(session: session, release: nil, takeURL: { takes.appendingPathComponent($0.audioFile) })
        let out = root.appendingPathComponent("out", isDirectory: true)
        let steps = StepLog()
        let record = try await Exporter(tools: tools).export(
            plan, session: session, cover: cover,
            options: ExportOptions(outputFolder: out, makeMaster: true)) { steps.add($0.step) }

        let folder = out.appendingPathComponent(plan.baseName)
        #expect(record.folder.standardizedFileURL == folder.standardizedFileURL)
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(files == [plan.baseName + ".m4a", plan.baseName + ".m4b", "cover.jpg", "session.json"])
        #expect(steps.seen == Set(ExportStep.allCases))
        #expect(record.gainDB > 0)

        // The exporter already ran the check; spot-check the audio formats too.
        var lines: [String] = []
        for file in [record.ipod, record.master!] {
            let probe = try await ProcessRunner.run(ffprobe, ["-v", "error", "-select_streams", "a:0", "-show_entries",
                                                              "stream=codec_name,sample_rate,duration", "-of", "csv=p=0",
                                                              file.path])
            lines.append(probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try #require(lines.count == 2)
        #expect(lines[0].hasPrefix("aac,44100,"))
        #expect(lines[1].hasPrefix("alac,96000,"))
        let masterDuration = Double(lines[1].split(separator: ",")[2]) ?? 0
        #expect(abs(masterDuration - 18) < 0.01)
        #expect(MP4Atoms.hasQuickTimeChapterTrack(record.ipod))
        for file in [record.ipod, record.master!] {
            let tags = try await ProcessRunner.run(ffprobe, ["-v", "error", "-show_entries", "format_tags=encoder,title",
                                                             "-show_chapters", "-of", "json", file.path])
            #expect(tags.stdout.contains("\"encoder\": \"Discothēcē\""))
            #expect(tags.stdout.contains("A2 · Two"))
        }

        // Regenerating from the master gives the same chapters, tags and cover.
        try FileManager.default.removeItem(at: record.ipod)
        let regenerated = try await Exporter(tools: tools).regenerateIPodCopy(
            master: record.master!, options: ExportOptions(outputFolder: out, makeMaster: true)) { _ in }
        #expect(regenerated.ipod == record.ipod)
        #expect(regenerated.chapters == 3)
        #expect(abs(regenerated.gainDB - record.gainDB) < 0.3)
        #expect(MP4Atoms.hasQuickTimeChapterTrack(regenerated.ipod))
        let regenTags = try await ProcessRunner.run(ffprobe, ["-v", "error", "-show_entries",
                                                              "format_tags=encoder,media_type,album", "-of", "json",
                                                              regenerated.ipod.path])
        #expect(regenTags.stdout.contains("\"media_type\": \"2\""))
        #expect(regenTags.stdout.contains("\"encoder\": \"Discothēcē\""))

        // Without the master, only the iPod copy is made (and the old master isn't touched).
        let again = try await Exporter(tools: tools).export(
            plan, session: session, cover: nil,
            options: ExportOptions(outputFolder: out, makeMaster: false, writeCueSheet: true)) { _ in }
        #expect(again.master == nil)
        #expect(FileManager.default.fileExists(atPath: record.master!.path))
        #expect(record.cue == nil)
        let cue = try Data(contentsOf: try #require(again.cue))
        #expect(cue.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: cue.dropFirst(3), as: UTF8.self).contains("FILE \"\(again.ipod.lastPathComponent)\" WAVE"))
    }

    @Test func anotherCopysExportGetsItsOwnFolder() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("discothece-names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let name = "Artist - Album (1999)"
        // Nothing there yet, or a folder without an export: the plain name.
        #expect(Exporter.albumName(baseName: name, instanceId: 7, in: out) == name)
        let folder = out.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(Exporter.albumName(baseName: name, instanceId: 7, in: out) == name)
        // Copy 7 exported there: it keeps the folder, copy 8 gets its own.
        try Data(#"{"formatVersion": 1, "discogsInstanceId": 7}"#.utf8).write(to: folder.appendingPathComponent("session.json"))
        #expect(Exporter.albumName(baseName: name, instanceId: 7, in: out) == name)
        #expect(Exporter.albumName(baseName: name, instanceId: 8, in: out) == "\(name) [8]")
    }

    @Test func cueSheetHasATrackPerChapter() throws {
        let plan = try ExportPlan.make(session: exportSession(), release: DiscogsRelease(
            id: 42, title: "Ride: \"Lonesome\"", year: 1999, artists: [DiscogsArtist(name: "Ελένη (2)")],
            tracklist: [DiscogsTrack(position: "A1", title: "One"), DiscogsTrack(position: "A2", title: "Two"),
                        DiscogsTrack(position: "B1", title: "Three")]),
            takeURL: { URL(fileURLWithPath: "/takes").appendingPathComponent($0.audioFile) })
        let cue = plan.cueSheet(audioFileName: "x.m4b")
        #expect(cue.contains("PERFORMER \"Ελένη\"\n"))
        #expect(cue.contains("TITLE \"Ride: 'Lonesome'\"\n"))
        #expect(cue.contains("REM DATE 1999\n"))
        #expect(cue.contains("FILE \"x.m4b\" WAVE\n"))
        #expect(cue.components(separatedBy: "TRACK ").count - 1 == 3)
        #expect(cue.contains("  TRACK 02 AUDIO\n    TITLE \"A2 · Two\"\n    INDEX 01 00:05:00\n"))
        #expect(ExportPlan.cueTime(0) == "00:00:00")
        #expect(ExportPlan.cueTime(61.5) == "01:01:38")
        #expect(ExportPlan.cueTime(3_725.04) == "62:05:03")
    }

    @Test func atomsWithoutAChapterTrackAreRejected() async throws {
        guard let tools = await FFmpegLocator.locate() else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nochap-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await ProcessRunner.run(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                                       "-i", "sine=duration=1", "-c:a", "alac", "-f", "ipod", file.path])
        #expect(!MP4Atoms.hasQuickTimeChapterTrack(file))
    }
}

final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var steps = Set<ExportStep>()
    func add(_ step: ExportStep) { lock.withLock { _ = steps.insert(step) } }
    var seen: Set<ExportStep> { lock.withLock { steps } }
}
