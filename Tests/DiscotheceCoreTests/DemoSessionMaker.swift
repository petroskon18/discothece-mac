import AVFoundation
import Foundation
import Testing
@testable import DiscotheceCore

/// Makes a demo recording session for README screenshots: one synthetic take per side of a record
/// from the cached collection, shaped like the real thing (needle drop, tracks of the Discogs
/// lengths with quiet gaps, run-out clicks), written exactly as the recorder writes takes.
///
/// Runs only when asked:
///   DISCOTHECE_DEMO_INSTANCE=<collection instance id> scripts/test.sh --filter makeDemoSession
/// The app must have synced the collection and opened the release once (so both are cached).
@Suite struct DemoSessionMaker {
    @Test func makeDemoSession() async throws {
        guard let instance = ProcessInfo.processInfo.environment["DISCOTHECE_DEMO_INSTANCE"].flatMap(Int.init) else { return }
        let library = LibraryStore()
        let raw = try Data(contentsOf: LibraryStore.defaultDirectory.appendingPathComponent("collection.json"))
        let username = try #require((try JSONSerialization.jsonObject(with: raw) as? [String: Any])?["username"] as? String)
        let cachedSnapshot = await library.cachedCollection(for: username)
        let snapshot = try #require(cachedSnapshot)
        let item = try #require(snapshot.items.first { $0.instanceId == instance })
        let cachedRelease = await library.cachedRelease(id: item.releaseId)
        let release = try #require(cachedRelease)

        let store = SessionStore()
        var session = RecordingSession.plan(entry: LibraryEntry(item: item, digitizedFieldId: nil), release: release)
        try FileManager.default.createDirectory(at: store.folder(for: instance), withIntermediateDirectories: true)
        var rng = SplitMix(seed: UInt64(instance))
        for side in session.sides {
            let lengths = side.tracks.map { $0.duration ?? 200 }
            let files = store.newTakeFiles(for: side, in: session)
            let (frames, features) = try Self.writeSide(lengths: lengths, to: files.audio, rng: &rng)
            try features.data().write(to: files.features, options: .atomic)
            session.takes.append(Take(id: UUID(), sideId: side.id, audioFile: files.audio.lastPathComponent,
                                      featuresFile: files.features.lastPathComponent, sampleRate: Self.rate,
                                      frames: frames, clippedBlocks: 0, interrupted: false,
                                      recordedAt: Date(), analysis: SideAnalyzer.analyze(features)))
            try store.save(session)
        }
        print("Demo session saved in \(store.folder(for: instance).path)")
    }

    static let rate = 48_000.0

    /// Lead-in groove, needle drop, the tracks with ~2 s gaps, then 25 s of run-out at 33⅓ rpm.
    static func writeSide(lengths: [Double], to url: URL, rng: inout SplitMix) throws -> (Int64, HopFeatures) {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var extractor = FeatureExtractor(sampleRate: rate)
        var peaks: [Float] = [], mids: [Float] = []

        // The timeline: (start, end, kind) in seconds.
        enum Kind { case groove, music(Int), runout }
        var segments: [(Double, Double, Kind)] = [(0, 3.5, .groove)]
        var t = 3.5
        for (i, length) in lengths.enumerated() {
            let gap = i == lengths.count - 1 ? 0 : 2.2
            segments.append((t, t + length - gap, .music(i)))
            if gap > 0 { segments.append((t + length - gap, t + length, .groove)) }
            t += length
        }
        segments.append((t, t + 25, .runout))
        let total = Int(((t + 25) * rate).rounded())

        var pink = PinkNoise()
        let chunk = 48_000
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk))!
        var interleaved = [Float](repeating: 0, count: chunk * 2)
        // Per-track character: level, pulse rate, and a slow section pattern.
        let character = lengths.indices.map { _ in (level: Float(0.13 + 0.08 * rng.unit()), bpm: 78 + 60 * rng.unit(),
                                                    phase: rng.unit() * 6) }
        var seg = 0
        var n = 0
        while n < total {
            let count = min(chunk, total - n)
            let left = buffer.floatChannelData![0], right = buffer.floatChannelData![1]
            for i in 0..<count {
                let s = Double(n + i) / rate
                while seg < segments.count - 1 && s >= segments[seg].1 { seg += 1 }
                let (start, end, kind) = segments[seg]
                let hiss = pink.next(&rng) * 0.0012
                var l = hiss, r = hiss
                switch kind {
                case .groove:
                    if abs(s - 3.0) < 0.002 { l += 0.55; r += 0.5 }   // needle drop
                case .runout:
                    let p = (s - start).truncatingRemainder(dividingBy: 1.8)
                    if p < 0.0015 { l += 0.22; r += 0.2 }
                case .music(let index):
                    let c = character[index]
                    let x = s - start
                    let fade = min(1, x / 1.5, (end - s) / 3.0)
                    // Quiet intro, then verses and louder choruses that come and go.
                    let intro = min(1, 0.35 + x / 20)
                    let swell = 0.5 + 0.5 * sin(x / 9 + c.phase)
                    let section = 0.35 + 0.65 * pow(swell, 2) * (0.75 + 0.25 * sin(x / 3.1 + 2 * c.phase))
                    let pulse = pow(max(0, cos(.pi * x * c.bpm / 60)), 16)
                    let env = Float(max(0, fade) * intro * section) * c.level
                    let kick = Float(pulse) * Float(sin(2 * .pi * 55 * x)) * 0.7 * Float(intro)
                    let tone = Float(sin(2 * .pi * 110 * s) * 0.3 + sin(2 * .pi * 164.8 * s) * 0.2 + sin(2 * .pi * 220 * s) * 0.15)
                    let body = pink.next(&rng) * 1.6
                    l += env * (body + tone) + kick * c.level
                    r += env * (body * 0.9 + tone) + kick * c.level
                }
                left[i] = l
                right[i] = r
                interleaved[2 * i] = l
                interleaved[2 * i + 1] = r
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            interleaved.withUnsafeBufferPointer { p in
                extractor.process(p.baseAddress!, frames: count) { peaks.append($0); mids.append($1) }
            }
            n += count
        }
        return (Int64(total), HopFeatures(peaks: peaks, mids: mids))
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Paul Kellet's economy pink-noise filter.
struct PinkNoise {
    var b0: Float = 0, b1: Float = 0, b2: Float = 0
    mutating func next(_ rng: inout SplitMix) -> Float {
        let white = Float(rng.unit() * 2 - 1)
        b0 = 0.99765 * b0 + white * 0.0990460
        b1 = 0.96300 * b1 + white * 0.2965164
        b2 = 0.57000 * b2 + white * 1.0526913
        return (b0 + b1 + b2 + white * 0.1848) * 0.25
    }
}
