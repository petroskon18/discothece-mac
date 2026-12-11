import Foundation

/// One chapter of the exported album, in album time (seconds from the first sample).
public struct AlbumChapter: Codable, Sendable, Equatable {
    public var title: String
    public var start: Double
    public var end: Double

    public init(title: String, start: Double, end: Double) {
        self.title = title
        self.start = start
        self.end = end
    }
}

/// What gets cut from one side's take.
public struct ExportSegment: Codable, Sendable, Equatable {
    public var sideId: String
    public var audioFile: URL
    public var sampleRate: Double
    /// Sample-accurate cut points in the take.
    public var startFrame: Int64
    public var endFrame: Int64

    public var duration: Double { Double(endFrame - startFrame) / sampleRate }
}

public enum ExportPlanError: LocalizedError, Equatable {
    case notReady
    case emptySide(String)

    public var errorDescription: String? {
        switch self {
        case .notReady: String(localized: "Some sides still need their track marks checked.")
        case let .emptySide(label): String(localized: "\(label) has no audio between its start and end marks.")
        }
    }
}

/// Everything needed to export one album (brief §6.7), worked out before any FFmpeg runs.
public struct ExportPlan: Codable, Sendable, Equatable {
    public var releaseId: Int
    public var segments: [ExportSegment]
    public var chapters: [AlbumChapter]
    /// The album's sample rate: the highest of the takes (all sides are brought to it).
    public var sampleRate: Double
    /// MP4 tags in a fixed order, as FFmpeg `-metadata` keys.
    public var tags: [Tag]
    /// "Artist - Album (Year)": the folder name and the files' base name.
    public var baseName: String
    public var coverURL: URL?

    public struct Tag: Codable, Sendable, Equatable {
        public var key: String
        public var value: String
    }

    public var duration: Double { chapters.last?.end ?? 0 }

    /// The iPod mis-seeks in very long audiobooks (brief §6.7).
    public var isTooLongForIPod: Bool { duration > 12 * 3600 }

    public static func make(session: RecordingSession, release: DiscogsRelease?, takeURL: (Take) -> URL,
                            requireReady: Bool = true) throws -> ExportPlan {
        if requireReady, !session.isReadyForExport { throw ExportPlanError.notReady }

        var segments: [ExportSegment] = []
        var chapters: [AlbumChapter] = []
        var offset = 0.0
        for side in session.sides {
            guard let take = session.take(for: side.id), let edit = session.edits?[side.id] else { continue }
            let rate = take.sampleRate
            let startFrame = min(max(0, Int64((edit.start * rate).rounded())), take.frames)
            let endFrame = min(max(startFrame, Int64((edit.end * rate).rounded())), take.frames)
            guard endFrame > startFrame else { throw ExportPlanError.emptySide(side.label) }
            let segment = ExportSegment(sideId: side.id, audioFile: takeURL(take), sampleRate: rate,
                                        startFrame: startFrame, endFrame: endFrame)
            // Chapter times follow the cut, so they're measured from the frame actually kept.
            let cutStart = Double(startFrame) / rate
            let sideEnd = offset + segment.duration
            let starts = [offset] + edit.boundaries.map { offset + ($0 - cutStart) }
            for (i, start) in starts.enumerated() {
                let end = i + 1 < starts.count ? starts[i + 1] : sideEnd
                let title = edit.titles.indices.contains(i) ? edit.titles[i] : String(localized: "Side \(side.letter)")
                chapters.append(AlbumChapter(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                             start: start, end: end))
            }
            segments.append(segment)
            offset = sideEnd
        }

        let artist = release.map { Naming.displayArtist($0.artists) } ?? session.artist
        let title = release?.title ?? session.title
        let year = release?.year ?? session.year
        var tags: [Tag] = [
            Tag(key: "title", value: title),
            Tag(key: "artist", value: artist),
            Tag(key: "album_artist", value: artist),
            Tag(key: "album", value: title),
        ]
        if year > 0 { tags.append(Tag(key: "date", value: String(year))) }
        if let genre = release?.genres.first { tags.append(Tag(key: "genre", value: genre)) }
        if let styles = release?.styles, !styles.isEmpty {
            tags.append(Tag(key: "grouping", value: styles.joined(separator: ", ")))
        }
        tags.append(Tag(key: "comment",
                        value: "Discogs release \(session.releaseId) — https://www.discogs.com/release/\(session.releaseId)"))

        let cover = release?.primaryImage.flatMap { URL(string: $0.uri) } ?? URL(string: session.coverURL)
        return ExportPlan(
            releaseId: session.releaseId,
            segments: segments,
            chapters: chapters,
            sampleRate: segments.map(\.sampleRate).max() ?? 44_100,
            tags: tags,
            baseName: fileName(artist: artist, title: title, year: year),
            coverURL: cover?.scheme?.hasPrefix("http") == true ? cover : nil)
    }

    /// `<Artist> - <Album> (<Year>)`, replacing only `/` and `:` (brief §7).
    public static func fileName(artist: String, title: String, year: Int) -> String {
        var name = "\(artist) - \(title)"
        if year > 0 { name += " (\(year))" }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // A leading dot would hide the folder in Finder.
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? "Untitled" : name
    }

    // MARK: FFmpeg inputs

    /// Chapters as an FFmpeg metadata file (only chapters: MP4 ignores its global tags).
    public func ffmetadata() -> String {
        var out = ";FFMETADATA1\n"
        for chapter in chapters {
            out += "[CHAPTER]\nTIMEBASE=1/1000\n"
            out += "START=\(Int64((chapter.start * 1000).rounded()))\n"
            out += "END=\(Int64((chapter.end * 1000).rounded()))\n"
            out += "title=\(Self.escape(chapter.title))\n"
        }
        return out
    }

    /// A Rockbox cue sheet for the iPod copy (brief §6.9): one track per chapter. Untested on
    /// Rockbox until the owner tries it. Times are MM:SS:FF at 75 frames a second.
    public func cueSheet(audioFileName: String) -> String {
        func tag(_ key: String) -> String { tags.first { $0.key == key }?.value ?? "" }
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ") + "\""
        }
        var out = "REM COMMENT \"Discothēcē; Discogs release \(releaseId)\"\n"
        if let date = tags.first(where: { $0.key == "date" }) { out += "REM DATE \(date.value)\n" }
        out += "PERFORMER \(quoted(tag("album_artist")))\n"
        out += "TITLE \(quoted(tag("album")))\n"
        out += "FILE \(quoted(audioFileName)) WAVE\n"
        for (i, chapter) in chapters.enumerated() {
            out += "  TRACK \(String(format: "%02d", i + 1)) AUDIO\n"
            out += "    TITLE \(quoted(chapter.title))\n"
            out += "    INDEX 01 \(Self.cueTime(chapter.start))\n"
        }
        return out
    }

    static func cueTime(_ seconds: Double) -> String {
        let frames = Int((max(0, seconds) * 75).rounded())
        return String(format: "%02d:%02d:%02d", frames / 75 / 60, frames / 75 % 60, frames % 75)
    }

    static func escape(_ value: String) -> String {
        var out = ""
        for ch in value {
            switch ch {
            case "=", ";", "#", "\\": out += "\\\(ch)"
            case "\n": out += "\\\n"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Cuts every side sample-accurately and joins them with no gap into one 24-bit PCM file.
    public func assembleArguments(output: URL) -> [String] {
        var args = ["-hide_banner", "-nostdin", "-y"]
        for segment in segments { args += ["-i", segment.audioFile.path] }
        let rate = Int(sampleRate)
        var graph = ""
        for (i, s) in segments.enumerated() {
            graph += "[\(i):a]atrim=start_sample=\(s.startFrame):end_sample=\(s.endFrame),asetpts=PTS-STARTPTS"
            if Int(s.sampleRate) != rate { graph += ",aresample=\(rate):filter_size=64:cutoff=0.98" }
            graph += "[s\(i)];"
        }
        graph += segments.indices.map { "[s\($0)]" }.joined() + "concat=n=\(segments.count):v=0:a=1[album]"
        args += ["-filter_complex", graph, "-map", "[album]", "-c:a", "pcm_s24le", "-f", "caf", output.path]
        return args
    }

    func tagArguments(audiobook: Bool) -> [String] {
        var args: [String] = []
        for tag in tags { args += ["-metadata", "\(tag.key)=\(tag.value)"] }
        args += ["-metadata", "encoder=\(AppInfo.displayName)"]
        if audiobook { args += ["-metadata", "media_type=2"] }
        return args
    }

    private func inputs(album: URL, chapters: URL, cover: URL?) -> [String] {
        var args = ["-i", album.path, "-i", chapters.path]
        if let cover { args += ["-i", cover.path] }
        args += ["-map", "0:a"]
        if cover != nil { args += ["-map", "2:v", "-c:v", "copy", "-disposition:v", "attached_pic"] }
        // Not `-map_metadata -1`: that also drops the chapter titles.
        args += ["-map_chapters", "1"]
        return args
    }

    /// ALAC master: untouched audio at the album's own rate and depth.
    public func masterArguments(album: URL, chapters: URL, cover: URL?, output: URL) -> [String] {
        ["-hide_banner", "-nostdin", "-y"] + inputs(album: album, chapters: chapters, cover: cover)
            + ["-c:a", "alac"] + tagArguments(audiobook: false) + ["-f", "ipod", output.path]
    }

    /// The resampling chain to 44.1 kHz (before gain and dither).
    public static func resampleFilter(soxr: Bool) -> String {
        soxr ? "aresample=44100:resampler=soxr:precision=28"
             : "aresample=44100:filter_size=64:phase_shift=10:cutoff=0.97"
    }

    /// EBU R128 scan of the iPod version's audio, before gain. `-vn`: a master's cover art would
    /// otherwise need a video encoder for the null output, which the bundled FFmpeg leaves out.
    public static func loudnessArguments(album: URL, soxr: Bool) -> [String] {
        ["-hide_banner", "-nostdin", "-nostats", "-i", album.path, "-vn",
         "-af", resampleFilter(soxr: soxr) + ",ebur128=peak=true:framelog=quiet", "-f", "null", "-"]
    }

    /// iPod copy: 44.1 kHz, one static gain, dithered to 16-bit, AAC 256 kbps, audiobook.
    public func ipodArguments(album: URL, chapters: URL, cover: URL?, output: URL, gainDB: Double,
                              soxr: Bool, audioToolbox: Bool) -> [String] {
        ["-hide_banner", "-nostdin", "-y"] + inputs(album: album, chapters: chapters, cover: cover)
            + Self.ipodAudioArguments(gainDB: gainDB, soxr: soxr, audioToolbox: audioToolbox)
            + tagArguments(audiobook: true) + ["-f", "ipod", output.path]
    }

    /// Filter and encoder settings shared by export and "Regenerate iPod copy from master".
    public static func ipodAudioArguments(gainDB: Double, soxr: Bool, audioToolbox: Bool) -> [String] {
        let gain = String(format: "%.2f", gainDB)
        let filter = resampleFilter(soxr: soxr)
            + ",volume=\(gain)dB:precision=double"
            + ",aresample=osf=s16:dither_method=triangular_hp"
        var args = ["-af", filter]
        if audioToolbox {
            args += ["-c:a", "aac_at", "-aac_at_mode", "cbr", "-b:a", "256k"]
        } else {
            // iPod Classic decoders can't handle Perceptual Noise Substitution (brief §6.7).
            args += ["-c:a", "aac", "-aac_pns", "0", "-b:a", "256k"]
        }
        return args
    }

    /// iPod copy from an existing ALAC master: chapters, tags and cover all come from the master.
    public static func regenerateArguments(master: URL, hasCover: Bool, output: URL, gainDB: Double,
                                           soxr: Bool, audioToolbox: Bool) -> [String] {
        var args = ["-hide_banner", "-nostdin", "-y", "-i", master.path, "-map", "0:a:0"]
        if hasCover { args += ["-map", "0:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"] }
        args += ["-map_chapters", "0", "-map_metadata", "0"]
        args += ipodAudioArguments(gainDB: gainDB, soxr: soxr, audioToolbox: audioToolbox)
        return args + ["-metadata", "media_type=2", "-f", "ipod", output.path]
    }
}

// MARK: - Loudness

public struct LoudnessMeasurement: Sendable, Equatable {
    public var integratedLUFS: Double
    public var truePeakDBFS: Double

    /// Reads the summary `ebur128` prints at the end of its run.
    public static func parse(_ stderr: String) -> LoudnessMeasurement? {
        guard let summary = stderr.range(of: "Integrated loudness:", options: .backwards) else { return nil }
        let text = stderr[summary.lowerBound...]
        func value(after label: String) -> Double? {
            guard let r = text.range(of: label) else { return nil }
            let rest = text[r.upperBound...].drop { $0 == " " }
            let number = rest.prefix { "-+.0123456789inf".contains($0) }
            if number == "-inf" { return -.infinity }
            return Double(number)
        }
        guard let i = value(after: "I:"), let peak = value(after: "Peak:") else { return nil }
        return LoudnessMeasurement(integratedLUFS: i, truePeakDBFS: peak)
    }

    /// Static gain towards `target`, never past the true-peak ceiling (brief §2: no compression or limiting).
    public func gain(target: Double, ceiling: Double) -> Double {
        guard integratedLUFS.isFinite else { return 0 }
        let wanted = target - integratedLUFS
        guard truePeakDBFS.isFinite else { return wanted }
        return min(wanted, ceiling - truePeakDBFS)
    }
}
