import Foundation
import Testing
@testable import DiscotheceCore

/// Builds synthetic side recordings (brief §8): groove noise, a needle-drop click, music made of
/// tones with gaps and crackle, a fade, the quiet lead-out groove, then run-out clicks.
struct SyntheticSide {
    static let rate = 22_050.0
    var samples: [Float] = []   // interleaved stereo
    private var rng = SeededRandom(seed: 7)

    var time: Double { Double(samples.count / 2) / Self.rate }

    mutating func noise(_ seconds: Double, dB: Float = -70) {
        let amp = LevelMath.linear(dB)
        for _ in 0..<Int(seconds * Self.rate) {
            let a = amp * rng.next(), b = amp * rng.next()
            samples += [a, b]
        }
    }

    /// A 2 ms click (a few alternating-sign samples) over the noise.
    mutating func click(amplitude: Float = 0.5) {
        let n = Int(0.002 * Self.rate)
        for i in 0..<n {
            let v = (i % 2 == 0 ? amplitude : -amplitude) * (1 - Float(i) / Float(n))
            samples += [v, v]
        }
    }

    mutating func music(_ seconds: Double, amplitude: Float = 0.25, fadeOut: Double = 0, crackle: Bool = false) {
        let n = Int(seconds * Self.rate)
        let fadeFrames = Int(fadeOut * Self.rate)
        let start = samples.count / 2
        for i in 0..<n {
            let t = Double(start + i) / Self.rate
            var gain = amplitude
            if fadeFrames > 0, i > n - fadeFrames { gain *= Float(n - i) / Float(fadeFrames) }
            var v = gain * Float(sin(2 * .pi * 440 * t) * 0.6 + sin(2 * .pi * 1250 * t) * 0.4)
            v += LevelMath.linear(-70) * rng.next()
            if crackle, rng.next() > 0.99994 { v += 0.4 }
            samples += [v, v * 0.9]
        }
    }

    /// `count` clicks `period` seconds apart over groove noise, starting now. Returns the first click's time.
    @discardableResult
    mutating func runout(period: Double, count: Int) -> Double {
        let first = time
        for k in 0..<count {
            click(amplitude: 0.3)
            let next = first + Double(k + 1) * period
            noise(next - time)
        }
        return first
    }

    var features: HopFeatures { HopFeatures.extract(interleaved: samples, sampleRate: Self.rate) }
}

struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    /// Uniform in −1…1.
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: state >> 11) % 1_000_000) / 1_000_000
    }
}

@Suite struct NeedleDropTests {
    @Test func keepsTheClickAndAtMostHalfASecondBeforeIt() {
        var side = SyntheticSide()
        side.noise(3)
        side.click()
        side.noise(1)
        side.music(10)
        let result = NeedleDropDetector.detect(side.features)
        let drop = try! #require(result.needleDrop)
        #expect(abs(drop - 3.0) < 0.02)
        #expect(result.start <= 3.0 - 0.4 && result.start >= 3.0 - 0.6)
    }

    @Test func digitalSilenceBeforeGrooveNoiseStillFindsTheDrop() {
        // Recording started before the input sent anything, then groove hiss, then the drop.
        var side = SyntheticSide()
        side.noise(1, dB: -140)
        side.noise(3, dB: -62)
        side.click()
        side.noise(1)
        side.music(8)
        let result = NeedleDropDetector.detect(side.features)
        let drop = try! #require(result.needleDrop)
        #expect(abs(drop - 4.0) < 0.02)
        #expect(result.start >= 3.4)
    }

    @Test func doesNotTrimWhenTheTakeStartsInMusic() {
        var side = SyntheticSide()
        side.music(10)
        let result = NeedleDropDetector.detect(side.features)
        #expect(result.needleDrop == nil)
        #expect(result.start == 0)
    }

    @Test func dropRightAtTheStartIsKept() {
        var side = SyntheticSide()
        side.noise(0.1)
        side.click()
        side.music(5)
        let result = NeedleDropDetector.detect(side.features)
        #expect(result.start == 0)
        #expect(result.needleDrop != nil)
    }
}

@Suite struct RunoutTests {
    func side(period: Double, clicks: Int = 6, crackle: Bool = true) -> (SyntheticSide, Double) {
        var side = SyntheticSide()
        side.noise(2)
        side.click()
        side.noise(1)
        side.music(12, crackle: crackle)
        side.noise(1.5)                     // gap between songs
        side.music(10, fadeOut: 3, crackle: crackle)
        side.noise(1.5)                     // lead-out groove
        let first = side.runout(period: period, count: clicks)
        return (side, first)
    }

    @Test(arguments: [1.8, 60.0 / 45.0])
    func runoutIsFoundAtEitherSpeed(period: Double) {
        let (side, first) = side(period: period)
        let analysis = SideAnalyzer.analyze(side.features)
        let start = try! #require(analysis.runoutStart)
        #expect(abs(start - first) < 0.03)
        #expect(!analysis.endNeedsReview)
    }

    @Test func toggleOffEndsBeforeAnyRunoutClick() {
        let (side, first) = side(period: 1.8)
        let analysis = SideAnalyzer.analyze(side.features)
        #expect(analysis.endWithoutRunout < first - 0.03)
        // …but after the last song's fade.
        #expect(analysis.endWithoutRunout > first - 1.6)
    }

    @Test func toggleOnEndsTwoSecondsAfterTheFirstClick() {
        let (side, first) = side(period: 1.8)
        let analysis = SideAnalyzer.analyze(side.features)
        let end = try! #require(analysis.endWithRunout)
        #expect(abs(end - (first + 2.0)) <= 0.1)
        #expect(analysis.end(keepRunout: true) == end)
    }

    @Test func threeClicksAreNotEnough() {
        let (side, _) = side(period: 1.8, clicks: 3)
        #expect(SideAnalyzer.analyze(side.features).runoutStart == nil)
    }

    @Test func clicksWithoutMusicFirstAreIgnored() {
        var side = SyntheticSide()
        side.noise(1)
        side.runout(period: 1.8, count: 6)
        #expect(SideAnalyzer.analyze(side.features).runoutStart == nil)
    }

    @Test func liveDetectionFiresOnTheFourthClick() {
        let (side, first) = side(period: 1.8)
        let f = side.features
        var detector = RunoutDetector(hopDuration: f.hopDuration)
        var firedAt: Double?
        for i in 0..<f.count where firedAt == nil {
            if detector.feed(peak: f.peaks[i], mid: f.mids[i]) != nil { firedAt = f.time(ofHop: i) }
        }
        let fired = try! #require(firedAt)
        #expect(abs(fired - (first + 3 * 1.8)) < 0.05)
    }

    @Test func noRunoutMeansTheTakeEndIsUsed() {
        var side = SyntheticSide()
        side.noise(1)
        side.click()
        side.music(8)
        let analysis = SideAnalyzer.analyze(side.features)
        #expect(analysis.endNeedsReview)
        #expect(abs(analysis.endWithoutRunout - analysis.duration) < 0.001)
    }
}

@Suite struct HopFeatureTests {
    @Test func sidecarRoundTrip() throws {
        let f = HopFeatures(peaks: [0.1, 0.5, 1], mids: [0.01, 0.2, 0.3], hopDuration: 0.01)
        #expect(try HopFeatures(data: f.data()) == f)
        #expect(throws: (any Error).self) { try HopFeatures(data: Data([1, 2, 3])) }
    }

    @Test func hopsAreTenMilliseconds() {
        let f = HopFeatures.extract(interleaved: [Float](repeating: 0, count: 2 * 96_000), sampleRate: 96_000)
        #expect(f.count == 100)
        #expect(f.hopDuration == 0.01)
    }

    @Test func midBandIgnoresRumble() {
        var rumble: [Float] = []
        var tone: [Float] = []
        for i in 0..<44_100 {
            let t = Double(i) / 44_100
            let r = Float(0.5 * sin(2 * .pi * 30 * t)), m = Float(0.5 * sin(2 * .pi * 1000 * t))
            rumble += [r, r]
            tone += [m, m]
        }
        let a = HopFeatures.extract(interleaved: rumble, sampleRate: 44_100).mids.suffix(50).max()!
        let b = HopFeatures.extract(interleaved: tone, sampleRate: 44_100).mids.suffix(50).max()!
        #expect(LevelMath.dBFS(b) - LevelMath.dBFS(a) > 30)
    }
}

@Suite struct SessionTests {
    func entry(formats: [DiscogsFormat]) -> LibraryEntry {
        LibraryEntry(item: CollectionItem(releaseId: 9, instanceId: 77, folderId: 1,
                                          basic: BasicInformation(id: 9, title: "T", year: 2000, formats: formats,
                                                                  artists: [DiscogsArtist(name: "A")])),
                     digitizedFieldId: nil)
    }

    @Test func plansSidesFromTheTracklist() {
        let release = DiscogsRelease(id: 9, title: "T", tracklist: [
            DiscogsTrack(position: "A1", title: "a"), DiscogsTrack(position: "B1", title: "b"),
            DiscogsTrack(position: "C1", title: "c"), DiscogsTrack(position: "D1", title: "d"),
        ])
        let session = RecordingSession.plan(entry: entry(formats: []), release: release)
        #expect(session.sides.map(\.label) == ["Disc 1 — Side A", "Disc 1 — Side B", "Disc 2 — Side C", "Disc 2 — Side D"])
        #expect(session.nextSide?.id == "1-A")
    }

    @Test func numericTracklistPlansTwoSidesPerDisc() {
        let release = DiscogsRelease(id: 9, title: "T", formats: [DiscogsFormat(name: "Vinyl", qty: "2", descriptions: ["LP"])],
                                     tracklist: [DiscogsTrack(position: "1", title: "a"), DiscogsTrack(position: "2", title: "b")])
        let session = RecordingSession.plan(entry: entry(formats: []), release: release)
        #expect(session.sides.map(\.id) == ["1-A", "1-B", "2-C", "2-D"])
        #expect(session.unassignedTracks.count == 2)
    }

    @Test func storeSavesTakesAndFindsTheNextSide() throws {
        let store = SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("discothece-sessions-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: store.root) }
        var session = RecordingSession.plan(entry: entry(formats: [DiscogsFormat(name: "Vinyl", descriptions: ["LP"])]), release: nil)
        let side = session.sides[0]
        let files = store.newTakeFiles(for: side, in: session)
        try FileManager.default.createDirectory(at: files.audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: files.audio)
        session.takes.append(Take(id: UUID(), sideId: side.id, audioFile: files.audio.lastPathComponent,
                                  featuresFile: files.features.lastPathComponent, sampleRate: 96_000, frames: 96_000 * 60,
                                  clippedBlocks: 0, interrupted: false, recordedAt: Date(), analysis: nil))
        try store.save(session)

        var loaded = try #require(store.load(instanceId: 77))
        #expect(loaded.takes.count == 1)
        #expect(loaded.nextSide?.id == "1-B")
        #expect(loaded.takes[0].duration == 60)
        #expect(store.all().map(\.instanceId) == [77])

        try store.discard(loaded.takes[0], from: &loaded)
        #expect(!FileManager.default.fileExists(atPath: files.audio.path))
        #expect(store.load(instanceId: 77)?.nextSide?.id == "1-A")
    }
}
