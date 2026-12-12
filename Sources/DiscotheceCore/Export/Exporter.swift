import Foundation

public struct ExportOptions: Sendable, Equatable {
    public var outputFolder: URL
    public var makeMaster: Bool
    public var loudnessTarget: Double
    public var truePeakCeiling: Double
    /// Also write a Rockbox `.cue` next to the `.m4b` (off by default).
    public var writeCueSheet: Bool

    public init(outputFolder: URL, makeMaster: Bool, loudnessTarget: Double = SettingsDefault.loudnessTargetLUFS,
                truePeakCeiling: Double = SettingsDefault.truePeakCeiling, writeCueSheet: Bool = false) {
        self.outputFolder = outputFolder
        self.makeMaster = makeMaster
        self.loudnessTarget = loudnessTarget
        self.truePeakCeiling = truePeakCeiling
        self.writeCueSheet = writeCueSheet
    }
}

public enum ExportStep: String, Sendable, CaseIterable {
    case assembling, master, measuring, ipod, checking, saving
}

public struct ExportProgress: Sendable, Equatable {
    public var step: ExportStep
    /// 0…1 within the step.
    public var fraction: Double

    public init(step: ExportStep, fraction: Double) {
        self.step = step
        self.fraction = fraction
    }
}

/// What an export produced, kept in the session for history and re-export.
public struct ExportRecord: Codable, Sendable, Equatable {
    public var exportedAt: Date
    public var folder: URL
    public var master: URL?
    public var ipod: URL
    /// The Rockbox cue sheet, when one was written.
    public var cue: URL? = nil
    /// Files of an earlier export that this one moved to the Trash (an old cue sheet).
    public var movedToTrash: [URL]? = nil
    public var chapters: [AlbumChapter]
    public var duration: Double
    public var gainDB: Double
    public var measuredLUFS: Double
    public var encoder: String
}

public enum ExportError: LocalizedError {
    case toolsMissing(String)
    case ffmpegFailed(step: ExportStep, detail: String)
    case loudnessUnreadable
    case checkFailed([String])

    public var errorDescription: String? {
        switch self {
        case let .toolsMissing(what):
            String(localized: "FFmpeg can't export yet: \(what). See Settings → FFmpeg.")
        case let .ffmpegFailed(step, detail):
            String(localized: "FFmpeg stopped while \(step.label.lowercased()): \(detail)")
        case .loudnessUnreadable:
            String(localized: "Couldn't measure the album's loudness.")
        case let .checkFailed(problems):
            String(localized: "The exported files didn't pass the check: \(problems.joined(separator: "; "))")
        }
    }
}

extension ExportStep {
    public var label: String {
        switch self {
        case .assembling: String(localized: "Joining the sides")
        case .master: String(localized: "Making the lossless master")
        case .measuring: String(localized: "Measuring loudness")
        case .ipod: String(localized: "Making the iPod copy")
        case .checking: String(localized: "Checking chapters and tags")
        case .saving: String(localized: "Saving")
        }
    }
}

/// Runs an export plan through FFmpeg (brief §6.7), writing into a hidden work folder first and
/// moving the finished files into the album folder only once they've passed the check.
public struct Exporter: Sendable {
    public let tools: FFmpegTools

    public init(tools: FFmpegTools) {
        self.tools = tools
    }

    public func export(_ plan: ExportPlan, session: RecordingSession, cover: Data?, options: ExportOptions,
                       progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportRecord {
        guard let ffprobe = tools.ffprobe else { throw ExportError.toolsMissing("ffprobe is missing") }
        guard tools.hasLoudnessFilters else { throw ExportError.toolsMissing("no ebur128 filter") }
        if options.makeMaster, !tools.hasALAC { throw ExportError.toolsMissing("no ALAC encoder") }

        let fm = FileManager.default
        let name = Self.albumName(baseName: plan.baseName, instanceId: session.instanceId, in: options.outputFolder)
        let folder = options.outputFolder.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let work = folder.appendingPathComponent(".discothece-export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let album = work.appendingPathComponent("album.caf")
        let chapters = work.appendingPathComponent("chapters.ffmeta")
        try plan.ffmetadata().write(to: chapters, atomically: true, encoding: .utf8)
        var coverFile: URL?
        if let cover {
            coverFile = work.appendingPathComponent("cover.jpg")
            try cover.write(to: coverFile!)
        }

        // 1. One PCM file for the whole album.
        progress(ExportProgress(step: .assembling, fraction: 0))
        try await runFFmpeg(plan.assembleArguments(output: album), step: .assembling, duration: plan.duration, progress: progress)

        // 2. Master.
        var masterTemp: URL?
        if options.makeMaster {
            let out = work.appendingPathComponent("master.m4a")
            progress(ExportProgress(step: .master, fraction: 0))
            try await runFFmpeg(plan.masterArguments(album: album, chapters: chapters, cover: coverFile, output: out),
                                step: .master, duration: plan.duration, progress: progress)
            MP4Atoms.setEncoderTag(out, to: AppInfo.displayName)
            masterTemp = out
        }

        // 3. Loudness of the 44.1 kHz version.
        progress(ExportProgress(step: .measuring, fraction: 0))
        let scan = try await runFFmpeg(ExportPlan.loudnessArguments(album: album, soxr: tools.hasSoxr), step: .measuring,
                                       duration: plan.duration, progress: progress)
        guard let loudness = LoudnessMeasurement.parse(scan) else { throw ExportError.loudnessUnreadable }
        let gain = loudness.gain(target: options.loudnessTarget, ceiling: options.truePeakCeiling)

        // 4. iPod copy.
        let ipodTemp = work.appendingPathComponent("ipod.m4b")
        progress(ExportProgress(step: .ipod, fraction: 0))
        try await runFFmpeg(plan.ipodArguments(album: album, chapters: chapters, cover: coverFile, output: ipodTemp,
                                               gainDB: gain, soxr: tools.hasSoxr, audioToolbox: tools.hasAudioToolboxAAC),
                            step: .ipod, duration: plan.duration, progress: progress)

        MP4Atoms.setEncoderTag(ipodTemp, to: AppInfo.displayName)

        // 5. Check both files before they replace anything.
        progress(ExportProgress(step: .checking, fraction: 0))
        var problems = try await ExportCheck.problems(file: ipodTemp, ffprobe: ffprobe, plan: plan,
                                                      expectCodec: "aac", audiobook: true, cover: cover != nil)
        if let masterTemp {
            problems += try await ExportCheck.problems(file: masterTemp, ffprobe: ffprobe, plan: plan,
                                                       expectCodec: "alac", audiobook: false, cover: cover != nil)
        }
        guard problems.isEmpty else { throw ExportError.checkFailed(problems) }

        // 6. Move into place.
        progress(ExportProgress(step: .saving, fraction: 0))
        let ipod = folder.appendingPathComponent(name + ".m4b")
        try Self.replace(ipod, with: ipodTemp)
        var master: URL?
        if let masterTemp {
            master = folder.appendingPathComponent(name + ".m4a")
            try Self.replace(master!, with: masterTemp)
        }
        if let coverFile { try Self.replace(folder.appendingPathComponent("cover.jpg"), with: coverFile) }
        var cue: URL?
        if options.writeCueSheet {
            let cueTemp = work.appendingPathComponent("album.cue")
            // UTF-8 with a byte-order mark, which Rockbox needs to read non-ASCII titles.
            try Data(([0xEF, 0xBB, 0xBF] as [UInt8]) + Array(plan.cueSheet(audioFileName: ipod.lastPathComponent).utf8))
                .write(to: cueTemp)
            cue = folder.appendingPathComponent(name + ".cue")
            try Self.replace(cue!, with: cueTemp)
        }

        // A cue sheet from an earlier export points at this .m4b with the old track times, so it
        // goes to the Trash (recoverable there). An older lossless master is kept on purpose.
        var trashed: [URL] = []
        let staleCue = folder.appendingPathComponent(name + ".cue")
        if !options.writeCueSheet, fm.fileExists(atPath: staleCue.path),
           (try? fm.trashItem(at: staleCue, resultingItemURL: nil)) != nil {
            trashed.append(staleCue)
        }

        var record = ExportRecord(exportedAt: Date(), folder: folder, master: master, ipod: ipod, chapters: plan.chapters,
                                  duration: plan.duration, gainDB: gain, measuredLUFS: loudness.integratedLUFS,
                                  encoder: tools.hasAudioToolboxAAC ? "aac_at" : "aac (PNS off)")
        record.cue = cue
        record.movedToTrash = trashed.isEmpty ? nil : trashed
        // Everything a re-export needs, next to the files.
        let sidecar = ExportSidecar(session: session, plan: plan, export: record, options: SidecarOptions(options))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let sessionTemp = work.appendingPathComponent("session.json")
        try encoder.encode(sidecar).write(to: sessionTemp)
        try Self.replace(folder.appendingPathComponent("session.json"), with: sessionTemp)
        progress(ExportProgress(step: .saving, fraction: 1))
        return record
    }

    /// Makes a fresh iPod copy from the ALAC master next to it (brief §6.8). Works after the raw
    /// takes are gone: chapters, tags and cover come from the master.
    public func regenerateIPodCopy(master: URL, options: ExportOptions,
                                   progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> RegeneratedCopy {
        guard let ffprobe = tools.ffprobe else { throw ExportError.toolsMissing("ffprobe is missing") }
        guard tools.hasLoudnessFilters else { throw ExportError.toolsMissing("no ebur128 filter") }
        guard let probe = try await ExportCheck.probe(master, ffprobe: ffprobe) else {
            throw ExportError.checkFailed([String(localized: "the master couldn't be read")])
        }
        let duration = Double(probe.format.duration ?? "") ?? probe.albumChapters.last?.end ?? 0
        let fm = FileManager.default
        let folder = master.deletingLastPathComponent()
        let work = folder.appendingPathComponent(".discothece-export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        progress(ExportProgress(step: .measuring, fraction: 0))
        let scan = try await runFFmpeg(ExportPlan.loudnessArguments(album: master, soxr: tools.hasSoxr), step: .measuring,
                                       duration: duration, progress: progress)
        guard let loudness = LoudnessMeasurement.parse(scan) else { throw ExportError.loudnessUnreadable }
        let gain = loudness.gain(target: options.loudnessTarget, ceiling: options.truePeakCeiling)

        let temp = work.appendingPathComponent("ipod.m4b")
        progress(ExportProgress(step: .ipod, fraction: 0))
        try await runFFmpeg(ExportPlan.regenerateArguments(master: master, hasCover: probe.hasCover, output: temp, gainDB: gain,
                                                           soxr: tools.hasSoxr, audioToolbox: tools.hasAudioToolboxAAC),
                            step: .ipod, duration: duration, progress: progress)
        MP4Atoms.setEncoderTag(temp, to: AppInfo.displayName)

        progress(ExportProgress(step: .checking, fraction: 0))
        let problems = try await ExportCheck.problems(file: temp, ffprobe: ffprobe, chapters: probe.albumChapters,
                                                      title: probe.format.tags?["title"], expectCodec: "aac",
                                                      audiobook: true, cover: probe.hasCover)
        guard problems.isEmpty else { throw ExportError.checkFailed(problems) }

        progress(ExportProgress(step: .saving, fraction: 0))
        let ipod = folder.appendingPathComponent(master.deletingPathExtension().lastPathComponent + ".m4b")
        try Self.replace(ipod, with: temp)
        progress(ExportProgress(step: .saving, fraction: 1))
        return RegeneratedCopy(ipod: ipod, gainDB: gain, measuredLUFS: loudness.integratedLUFS,
                               chapters: probe.albumChapters.count)
    }

    /// The album folder's name for this copy: the plain "Artist - Album (Year)", unless that folder
    /// already holds another copy's export (two copies, or two pressings with the same name); then
    /// the copy's Discogs instance id is added, so neither export overwrites the other.
    public static func albumName(baseName: String, instanceId: Int, in outputFolder: URL) -> String {
        let plain = outputFolder.appendingPathComponent(baseName, isDirectory: true)
        if let owner = exportedInstance(in: plain), owner != instanceId { return "\(baseName) [\(instanceId)]" }
        return baseName
    }

    /// Which collection copy the export in `folder` belongs to, from its `session.json`.
    static func exportedInstance(in folder: URL) -> Int? {
        struct Owner: Decodable { var discogsInstanceId: Int }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else { return nil }
        return (try? JSONDecoder().decode(Owner.self, from: data))?.discogsInstanceId
    }

    /// Atomic replace: the old file stays until the new one is complete.
    static func replace(_ destination: URL, with source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: destination)
        }
    }

    @discardableResult
    func runFFmpeg(_ arguments: [String], step: ExportStep, duration: Double,
                   progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> String {
        let result = try await StreamingProcess.run(tools.ffmpeg, ["-progress", "pipe:1"] + arguments) { line in
            // `out_time_us=12345678`
            guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), duration > 0 else { return }
            progress(ExportProgress(step: step, fraction: min(1, max(0, us / 1_000_000 / duration))))
        }
        try Task.checkCancellation()
        guard result.status == 0 else {
            throw ExportError.ffmpegFailed(step: step, detail: Self.lastLines(result.stderr))
        }
        return result.stderr
    }

    static func lastLines(_ text: String) -> String {
        text.split(separator: "\n").suffix(3).joined(separator: " / ")
    }
}

public struct RegeneratedCopy: Sendable, Equatable {
    public var ipod: URL
    public var gainDB: Double
    public var measuredLUFS: Double
    public var chapters: Int
}

// MARK: - Sidecar

public struct SidecarOptions: Codable, Sendable, Equatable {
    public var makeMaster: Bool
    public var loudnessTarget: Double
    public var truePeakCeiling: Double
    public var writeCueSheet: Bool?

    init(_ o: ExportOptions) {
        makeMaster = o.makeMaster
        loudnessTarget = o.loudnessTarget
        truePeakCeiling = o.truePeakCeiling
        writeCueSheet = o.writeCueSheet
    }
}

/// `session.json` next to the exported files (brief §6.7 step 9).
public struct ExportSidecar: Codable, Sendable, Equatable {
    public var formatVersion = 1
    public var discogsReleaseId: Int
    public var discogsInstanceId: Int
    public var session: RecordingSession
    public var plan: ExportPlan
    public var export: ExportRecord
    public var options: SidecarOptions

    init(session: RecordingSession, plan: ExportPlan, export: ExportRecord, options: SidecarOptions) {
        discogsReleaseId = session.releaseId
        discogsInstanceId = session.instanceId
        self.session = session
        self.plan = plan
        self.export = export
        self.options = options
    }
}

// MARK: - Check

/// Verifies an exported file with ffprobe and by reading its MP4 atoms (brief §6.7 step 8, §8).
public enum ExportCheck {
    public static func problems(file: URL, ffprobe: URL, plan: ExportPlan, expectCodec: String, audiobook: Bool,
                                cover: Bool) async throws -> [String] {
        try await problems(file: file, ffprobe: ffprobe, chapters: plan.chapters,
                           title: plan.tags.first(where: { $0.key == "title" })?.value,
                           expectCodec: expectCodec, audiobook: audiobook, cover: cover)
    }

    public static func probe(_ file: URL, ffprobe: URL) async throws -> Probe? {
        let result = try await ProcessRunner.run(ffprobe, ["-v", "error", "-show_chapters", "-show_streams", "-show_format",
                                                           "-of", "json", file.path])
        guard result.status == 0 else { return nil }
        return try? JSONDecoder().decode(Probe.self, from: Data(result.stdout.utf8))
    }

    public static func problems(file: URL, ffprobe: URL, chapters wantedChapters: [AlbumChapter], title: String?,
                                expectCodec: String, audiobook: Bool, cover: Bool) async throws -> [String] {
        let name = file.pathExtension
        guard let probe = try await probe(file, ffprobe: ffprobe) else {
            return ["\(name): ffprobe couldn't read it"]
        }
        var problems: [String] = []
        if probe.chapters.count != wantedChapters.count {
            problems.append("\(name): \(probe.chapters.count) chapters instead of \(wantedChapters.count)")
        } else {
            for (found, wanted) in zip(probe.chapters, wantedChapters) {
                if abs((Double(found.startTime) ?? -1) - wanted.start) > 0.05 {
                    problems.append("\(name): chapter “\(wanted.title)” starts at \(found.startTime) s")
                    break
                }
                if (found.tags?["title"] ?? "") != wanted.title {
                    problems.append("\(name): chapter title “\(found.tags?["title"] ?? "")” instead of “\(wanted.title)”")
                    break
                }
            }
        }
        if !probe.streams.contains(where: { $0.codecType == "audio" && $0.codecName == expectCodec }) {
            problems.append("\(name): audio isn't \(expectCodec)")
        }
        if cover, !probe.streams.contains(where: { $0.disposition?["attached_pic"] == 1 }) {
            problems.append("\(name): no cover art")
        }
        let tags = probe.format.tags ?? [:]
        if audiobook, tags["media_type"] != "2" { problems.append("\(name): not marked as an audiobook") }
        if let title, tags["title"] != title {
            problems.append("\(name): album title tag missing")
        }
        if !MP4Atoms.hasQuickTimeChapterTrack(file) {
            problems.append("\(name): no QuickTime chapter track (the iPod wouldn't show chapters)")
        }
        return problems
    }

    public struct Probe: Decodable, Sendable {
        public var chapters: [Chapter]
        public var streams: [Stream]
        public var format: Format

        public struct Chapter: Decodable, Sendable {
            public var startTime: String
            public var endTime: String?
            public var tags: [String: String]?
            enum CodingKeys: String, CodingKey { case startTime = "start_time", endTime = "end_time", tags }
        }

        public var albumChapters: [AlbumChapter] {
            chapters.map { AlbumChapter(title: $0.tags?["title"] ?? "", start: Double($0.startTime) ?? 0,
                                        end: Double($0.endTime ?? "") ?? 0) }
        }

        public var hasCover: Bool { streams.contains { $0.disposition?["attached_pic"] == 1 } }

        public struct Stream: Decodable, Sendable {
            public var codecType: String?
            public var codecName: String?
            public var disposition: [String: Int]?
            enum CodingKeys: String, CodingKey { case codecType = "codec_type", codecName = "codec_name", disposition }
        }

        public struct Format: Decodable, Sendable {
            public var tags: [String: String]?
            public var duration: String?
        }
    }
}

/// Just enough MP4 parsing to confirm the iPod-readable chapter track: an audio track whose
/// `tref/chap` points at a track with a `text` handler.
public enum MP4Atoms {
    public static func hasQuickTimeChapterTrack(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        // Find moov at the top level without reading mdat.
        var offset: UInt64 = 0
        let size = (try? handle.seekToEnd()) ?? 0
        while offset + 8 <= size {
            try? handle.seek(toOffset: offset)
            guard let header = try? handle.read(upToCount: 16), header.count >= 8 else { return false }
            var length = UInt64(be32(header, 0))
            let type = String(decoding: header[4..<8], as: UTF8.self)
            var headerSize: UInt64 = 8
            if length == 1, header.count >= 16 { length = be64(header, 8); headerSize = 16 }
            if length == 0 { length = size - offset }
            guard length >= headerSize else { return false }
            if type == "moov" {
                try? handle.seek(toOffset: offset + headerSize)
                guard let moov = try? handle.read(upToCount: Int(length - headerSize)) else { return false }
                return check(moov: Data(moov))
            }
            offset += length
        }
        return false
    }

    static func check(moov: Data) -> Bool {
        var chapterTargets: Set<UInt32> = []
        var textTracks: Set<UInt32> = []
        for trak in children(moov, 0, moov.count) where trak.type == "trak" {
            var trackId: UInt32 = 0
            var handler = ""
            for box in children(moov, trak.body, trak.end) {
                switch box.type {
                case "tkhd":
                    let version = moov[moov.startIndex + box.body]
                    trackId = be32(moov, box.body + (version == 1 ? 20 : 12))
                case "tref":
                    for ref in children(moov, box.body, box.end) where ref.type == "chap" {
                        var p = ref.body
                        while p + 4 <= ref.end { chapterTargets.insert(be32(moov, p)); p += 4 }
                    }
                case "mdia":
                    for m in children(moov, box.body, box.end) where m.type == "hdlr" {
                        handler = String(decoding: moov[(moov.startIndex + m.body + 8)..<(moov.startIndex + m.body + 12)],
                                         as: UTF8.self)
                    }
                default: break
                }
            }
            if handler == "text" { textTracks.insert(trackId) }
        }
        return !chapterTargets.isDisjoint(with: textTracks)
    }

    /// Rewrites the `©too` (encoder) tag, which FFmpeg always fills with its own name.
    /// Only done when `moov` is the last top-level box, so no sample offsets move.
    @discardableResult
    public static func setEncoderTag(_ url: URL, to value: String) -> Bool {
        guard var file = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        let top = children(file, 0, file.count)
        guard let moov = top.last, moov.type == "moov", moov.end == file.count else { return false }
        // Path moov/udta/meta/ilst/©too/data; meta has 4 bytes of version/flags before its children.
        var path: [Box] = [moov]
        guard let udta = children(file, moov.body, moov.end).first(where: { $0.type == "udta" }) else { return false }
        path.append(udta)
        guard let meta = children(file, udta.body, udta.end).first(where: { $0.type == "meta" }) else { return false }
        path.append(meta)
        guard let ilst = children(file, meta.body + 4, meta.end).first(where: { $0.type == "ilst" }) else { return false }
        path.append(ilst)
        guard let too = children(file, ilst.body, ilst.end).first(where: { $0.type == "\u{00A9}too" }) else { return false }
        path.append(too)
        guard let data = children(file, too.body, too.end).first(where: { $0.type == "data" }),
              data.end - data.body >= 8 else { return false }
        path.append(data)

        let valueStart = data.body + 8
        let newValue = Data(value.utf8)
        let delta = newValue.count - (data.end - valueStart)
        file = Data(file)  // copy out of the mapping before editing
        file.replaceSubrange((file.startIndex + valueStart)..<(file.startIndex + data.end), with: newValue)
        for box in path {
            let old = be32(file, box.start)
            guard old > 1 else { return false }   // 64-bit or open-ended sizes: leave alone
            let new = UInt32(Int(old) + delta)
            let i = file.startIndex + box.start
            file.replaceSubrange(i..<(i + 4), with: withUnsafeBytes(of: new.bigEndian) { Data($0) })
        }
        do {
            try file.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    struct Box { var type: String; var start: Int; var body: Int; var end: Int }

    static func children(_ d: Data, _ start: Int, _ end: Int) -> [Box] {
        var out: [Box] = []
        var o = start
        while o + 8 <= end {
            var n = Int(be32(d, o))
            var h = 8
            if n == 1, o + 16 <= end { n = Int(be64(d, o + 8)); h = 16 }
            if n == 0 { n = end - o }
            guard n >= h, o + n <= end else { break }
            // Latin-1: iTunes tag names start with a raw 0xA9 ("©"), which isn't valid UTF-8.
            let name = String(data: d[(d.startIndex + o + 4)..<(d.startIndex + o + 8)], encoding: .isoLatin1) ?? ""
            out.append(Box(type: name,
                           start: o, body: o + h, end: o + n))
            o += n
        }
        return out
    }

    static func be32(_ d: Data, _ o: Int) -> UInt32 {
        let i = d.startIndex + o
        return d[i..<(i + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func be64(_ d: Data, _ o: Int) -> UInt64 {
        let i = d.startIndex + o
        return d[i..<(i + 8)].reduce(0) { $0 << 8 | UInt64($1) }
    }
}

// MARK: - Process with live output

/// Runs a tool, passing each stdout line to `onLine` as it arrives; stops the tool if the task is cancelled.
public enum StreamingProcess {
    public static func run(_ executable: URL, _ arguments: [String],
                           onLine: @escaping @Sendable (String) -> Void) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let box = StreamBox()
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            for line in box.appendOut(data) { onLine(line) }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { box.appendErr(data) }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                process.terminationHandler = { p in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    // Whatever arrived after the last callback.
                    box.appendErr(err.fileHandleForReading.readDataToEndOfFile())
                    for line in box.appendOut(out.fileHandleForReading.readDataToEndOfFile()) { onLine(line) }
                    continuation.resume(returning: ProcessResult(status: p.terminationStatus, stdout: "", stderr: box.errText))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private final class StreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var err = Data()

    func appendOut(_ data: Data) -> [String] {
        lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
            return lines
        }
    }

    func appendErr(_ data: Data) {
        lock.withLock {
            err.append(data)
            // Keep the tail: ebur128's summary and any error are at the end.
            if err.count > 256_000 { err.removeSubrange(err.startIndex..<(err.endIndex - 128_000)) }
        }
    }

    var errText: String { lock.withLock { String(decoding: err, as: UTF8.self) } }
}
