import Foundation

/// What the analysis found in one side take (brief §6.5). Times are seconds from the take's start.
public struct SideAnalysis: Codable, Sendable, Equatable {
    /// The needle-drop transient, if a clear one was found.
    public var needleDrop: Double?
    /// Where the side starts: 0.5 s before the needle drop, or 0 if none was found.
    public var start: Double
    /// No clear needle drop: the owner sets the start in the editor.
    public var startNeedsReview: Bool
    /// The first click of the run-out groove loop, if found.
    public var runoutStart: Double?
    /// Where the last song's fade reached the run-out groove's level.
    public var fadeEnd: Double?
    /// Side end with "Keep run-out groove" off: the fade plus up to ~2 s, before the first click.
    public var endWithoutRunout: Double
    /// Side end with "Keep run-out groove" on: first click + 2 s, at a quiet point.
    public var endWithRunout: Double?
    /// No run-out found (the take was stopped by hand during music, say): end is the take's end.
    public var endNeedsReview: Bool
    public var duration: Double
    public var noiseFloorDB: Float
    public var musicLevelDB: Float?
    public var peakDB: Float

    public func end(keepRunout: Bool) -> Double {
        keepRunout ? (endWithRunout ?? endWithoutRunout) : endWithoutRunout
    }
}

public enum NeedleDropDetector {
    public struct Result: Equatable, Sendable {
        public var needleDrop: Double?
        public var start: Double
        public var noiseFloorDB: Float
    }

    /// Pre-roll kept before the needle drop.
    public static let preRoll = 0.5

    /// Finds the first large transient after a stretch of near-silence, within the first minute.
    /// Never trims after the transient; without a clear one, doesn't trim at all.
    public static func detect(_ f: HopFeatures) -> Result {
        let n = f.count
        guard n > 0 else { return Result(needleDrop: nil, start: 0, noiseFloorDB: LevelMath.silenceDB) }
        let db = f.peaks.prefix(n).map(LevelMath.dBFS)

        // Noise floor: the quieter of the first 0.5 s and the quietest 200 ms window in the first 20 s.
        let window = max(1, Int(0.2 / f.hopDuration))
        let searchEnd = min(n, Int(20 / f.hopDuration))
        var floor = mean(db, 0, min(n, Int(0.5 / f.hopDuration)))
        var i = 0
        while i + window <= searchEnd {
            floor = min(floor, mean(db, i, i + window))
            i += window / 2
        }

        // A needle drop is loud (typically −25 to −5 dBFS); "near silence" is anything clearly below
        // it, groove hiss included. Not relative to the floor alone: the floor may be digital
        // silence from before the input sent anything.
        let threshold = max(floor + 20, -35)
        let quietLimit = threshold - 6
        let needQuiet = Int(0.3 / f.hopDuration)
        let scanEnd = min(n, Int(60 / f.hopDuration))
        var quietRun = 0
        for i in 0..<scanEnd {
            if db[i] >= threshold {
                if i == 0 { break }   // already loud from the first moment: no clear drop
                if quietRun >= min(needQuiet, i) {
                    let t = f.time(ofHop: i)
                    return Result(needleDrop: t, start: max(0, t - preRoll), noiseFloorDB: floor)
                }
                quietRun = 0
            } else if db[i] < quietLimit {
                quietRun += 1
            } else {
                quietRun = 0
            }
        }
        return Result(needleDrop: nil, start: 0, noiseFloorDB: floor)
    }

    private static func mean(_ values: [Float], _ from: Int, _ to: Int) -> Float {
        guard to > from else { return LevelMath.silenceDB }
        return values[from..<to].reduce(0, +) / Float(to - from)
    }
}

/// Finds the run-out groove: ≥ 4 clicks at the rotation period (1.8 s at 33⅓, 1.33 s at 45 rpm)
/// with no music energy between them. Fed hop by hop, so the same code drives live auto-stop and
/// the analysis after a take.
public struct RunoutDetector: Sendable {
    public struct Detection: Equatable, Sendable {
        public var firstClick: Double
        public var period: Double
        public var clicks: Int
    }

    public static let periods = [1.8, 60.0 / 45.0]
    public static let periodTolerance = 0.05
    public static let minimumClicks = 4
    /// A click: a hop this far above the median of the second before it.
    static let clickRiseDB: Float = 15
    /// "Quiet" between clicks: this far below the side's music level.
    static let quietBelowMusicDB: Float = 25
    /// Music counts as heard once this many hops had mid-band energy above −45 dBFS.
    static let musicHopsNeeded = 300

    public let hopDuration: Double
    public private(set) var detection: Detection?
    public private(set) var midDB: [Float] = []
    private var peakDB: [Float] = []
    private var clicks: [Int] = []
    private var histogram = [Int](repeating: 0, count: 200)   // mid dB, 0.5 dB bins from −100
    private var loudHops = 0

    public init(hopDuration: Double = FeatureExtractor.hopDuration) {
        self.hopDuration = hopDuration
    }

    public var musicHeard: Bool { loudHops >= Self.musicHopsNeeded }

    /// 90th percentile of the mid-band level so far: the side's "music level".
    public var musicLevelDB: Float? {
        guard musicHeard else { return nil }
        let total = histogram.reduce(0, +)
        var seen = 0
        for (bin, n) in histogram.enumerated() {
            seen += n
            if Double(seen) >= 0.9 * Double(total) { return -100 + Float(bin) * 0.5 }
        }
        return nil
    }

    public var quietThresholdDB: Float? { musicLevelDB.map { $0 - Self.quietBelowMusicDB } }

    /// Feeds one hop (linear values). Returns the detection when it first happens.
    @discardableResult
    public mutating func feed(peak: Float, mid: Float) -> Detection? {
        let p = LevelMath.dBFS(peak), m = LevelMath.dBFS(mid)
        let index = peakDB.count
        peakDB.append(p)
        midDB.append(m)
        histogram[max(0, min(histogram.count - 1, Int((m + 100) * 2)))] += 1
        if m > -45 { loudHops += 1 }
        guard detection == nil else { return nil }

        // Click: well above the median peak of the previous second, and not tiny.
        let lookback = Int(1 / hopDuration)
        if index >= lookback, p > -60 {
            let median = Self.median(peakDB[(index - lookback)..<index])
            let merge = Int(0.05 / hopDuration)
            if p >= median + Self.clickRiseDB, clicks.last.map({ index - $0 > merge }) ?? true {
                clicks.append(index)
                if musicHeard, let found = chain(endingAt: index) {
                    detection = found
                    return found
                }
            }
        }
        return nil
    }

    /// Walks back from the newest click looking for clicks one period apart.
    private func chain(endingAt last: Int) -> Detection? {
        guard let quiet = quietThresholdDB else { return nil }
        for period in Self.periods {
            let step = period / hopDuration
            let tolerance = step * Self.periodTolerance
            var chain = [last]
            var current = last
            while true {
                let target = Double(current) - step
                guard let previous = clicks.last(where: { Double($0) >= target - tolerance && Double($0) <= target + tolerance }),
                      isQuiet(from: previous, to: current, below: quiet) else { break }
                chain.append(previous)
                current = previous
            }
            if chain.count >= Self.minimumClicks {
                return Detection(firstClick: Double(chain.last!) * hopDuration, period: period, clicks: chain.count)
            }
        }
        return nil
    }

    /// No music between two clicks (ignoring the clicks' own hops).
    private func isQuiet(from a: Int, to b: Int, below threshold: Float) -> Bool {
        let skip = Int(0.03 / hopDuration) + 1
        let lo = a + skip, hi = b - 1
        guard hi > lo else { return true }
        // Allow a few stray crackles: the 90th percentile must be quiet, not every hop.
        let values = midDB[lo..<hi].sorted()
        return values[Int(Double(values.count - 1) * 0.9)] < threshold
    }

    static func median(_ values: ArraySlice<Float>) -> Float {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

public enum SideAnalyzer {
    /// Kept after the last song's fade when the run-out groove is cut off.
    public static let tailAfterFade = 2.0
    /// Kept after the first run-out click with "Keep run-out groove" on.
    public static let runoutKept = 2.0

    public static func analyze(_ f: HopFeatures) -> SideAnalysis {
        let start = NeedleDropDetector.detect(f)
        var detector = RunoutDetector(hopDuration: f.hopDuration)
        for i in 0..<f.count {
            detector.feed(peak: f.peaks[i], mid: f.mids[i])
        }
        let peak = f.peaks.prefix(f.count).max().map(LevelMath.dBFS) ?? LevelMath.silenceDB
        var analysis = SideAnalysis(
            needleDrop: start.needleDrop, start: start.start, startNeedsReview: start.needleDrop == nil,
            runoutStart: nil, fadeEnd: nil, endWithoutRunout: f.duration, endWithRunout: nil,
            endNeedsReview: true, duration: f.duration, noiseFloorDB: start.noiseFloorDB,
            musicLevelDB: detector.musicLevelDB, peakDB: peak)

        guard let found = detector.detection, let quiet = detector.quietThresholdDB else { return analysis }
        let firstClick = found.firstClick
        let clickHop = f.hop(at: firstClick)

        // The fade ends at the last hop before the first click that was still above the quiet level.
        var fadeHop = clickHop
        while fadeHop > 0, detector.midDB[fadeHop - 1] < quiet { fadeHop -= 1 }
        let fadeEnd = f.time(ofHop: fadeHop)

        // Toggle off: the fade plus up to 2 s, always before the first click.
        let beforeClick = max(fadeEnd, firstClick - 0.05)
        let endOff = min(fadeEnd + tailAfterFade, beforeClick)

        // Toggle on: first click + 2 s, nudged to the quietest hop within ±100 ms.
        let target = f.hop(at: firstClick + runoutKept)
        let reach = Int(0.1 / f.hopDuration)
        var best = min(target, f.count - 1)
        if target < f.count {
            for i in max(0, target - reach)...min(f.count - 1, target + reach) where f.peaks[i] < f.peaks[best] {
                best = i
            }
        }
        let endOn = min(f.duration, f.time(ofHop: best))

        analysis.runoutStart = firstClick
        analysis.fadeEnd = fadeEnd
        analysis.endWithoutRunout = max(analysis.start, endOff)
        analysis.endWithRunout = max(analysis.start, endOn)
        analysis.endNeedsReview = false
        return analysis
    }
}
