import Foundation

public struct FFmpegTools: Sendable, Equatable {
    public enum Source: String, Sendable {
        case bundled, homebrew, other
    }

    public let ffmpeg: URL
    public let ffprobe: URL?
    public let source: Source
    /// e.g. "9.1"
    public let version: String
    /// Apple's AAC encoder. Required for the iPod copy unless the native encoder runs with `-aac_pns 0`.
    public let hasAudioToolboxAAC: Bool
    public let hasALAC: Bool
    public let hasLoudnessFilters: Bool
    /// SoX resampler; without it the iPod copy uses FFmpeg's own high-quality resampler.
    public let hasSoxr: Bool
    /// GPL builds are fine to use from Homebrew, never to bundle.
    public let isGPLBuild: Bool

    /// Everything the export needs is present.
    public var isUsable: Bool { ffprobe != nil && hasALAC && hasLoudnessFilters }
}

public enum FFmpegLocator {
    /// Where to look, in order: inside the app bundle, then Homebrew (Apple Silicon, Intel).
    public static func candidateDirectories(bundle: Bundle = .main) -> [(URL, FFmpegTools.Source)] {
        var dirs: [(URL, FFmpegTools.Source)] = []
        if let helpers = bundle.executableURL?.deletingLastPathComponent() {
            dirs.append((helpers, .bundled))
        }
        dirs.append((URL(fileURLWithPath: "/opt/homebrew/bin"), .homebrew))
        dirs.append((URL(fileURLWithPath: "/usr/local/bin"), .homebrew))
        return dirs
    }

    public static func locate(bundle: Bundle = .main) async -> FFmpegTools? {
        let fm = FileManager.default
        for (dir, source) in candidateDirectories(bundle: bundle) {
            let ffmpeg = dir.appendingPathComponent("ffmpeg")
            guard fm.isExecutableFile(atPath: ffmpeg.path) else { continue }
            let ffprobe = dir.appendingPathComponent("ffprobe")
            if let tools = await inspect(ffmpeg: ffmpeg,
                                         ffprobe: fm.isExecutableFile(atPath: ffprobe.path) ? ffprobe : nil,
                                         source: source) {
                return tools
            }
        }
        return nil
    }

    public static func inspect(ffmpeg: URL, ffprobe: URL?, source: FFmpegTools.Source) async -> FFmpegTools? {
        guard let encoders = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-encoders"]),
              encoders.status == 0,
              let filters = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-filters"]),
              let version = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-version"])
        else { return nil }
        let encoderNames = parseEncoderNames(encoders.stdout)
        let filterNames = parseFilterNames(filters.stdout)
        let config = version.stdout
        return FFmpegTools(
            ffmpeg: ffmpeg,
            ffprobe: ffprobe,
            source: source,
            version: parseVersion(version.stdout) ?? "?",
            hasAudioToolboxAAC: encoderNames.contains("aac_at"),
            hasALAC: encoderNames.contains("alac") || encoderNames.contains("alac_at"),
            hasLoudnessFilters: filterNames.contains("ebur128") && filterNames.contains("volume"),
            hasSoxr: config.contains("--enable-libsoxr"),
            isGPLBuild: config.contains("--enable-gpl")
        )
    }

    /// `ffmpeg -encoders` lines look like ` A..... aac_at   aac (AudioToolbox) (codec aac)`.
    public static func parseEncoderNames(_ output: String) -> Set<String> {
        parseTable(output, flagsPattern: { $0.count == 6 && $0.allSatisfy { "VASFXBD.".contains($0) } })
    }

    /// `ffmpeg -filters` lines look like ` .. ebur128   A->N  EBU R128 scanner.`.
    public static func parseFilterNames(_ output: String) -> Set<String> {
        parseTable(output, flagsPattern: { $0.count <= 3 && $0.allSatisfy { "TSC.".contains($0) } })
    }

    /// `ffmpeg version 9.1 Copyright …` → "9.1"
    public static func parseVersion(_ output: String) -> String? {
        let words = output.split(whereSeparator: \.isWhitespace)
        guard let i = words.firstIndex(of: "version"), i + 1 < words.count else { return nil }
        return String(words[i + 1])
    }

    private static func parseTable(_ output: String, flagsPattern: (Substring) -> Bool) -> Set<String> {
        var names = Set<String>()
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, flagsPattern(parts[0]), parts[1] != "=" else { continue }
            names.insert(String(parts[1]))
        }
        return names
    }
}
