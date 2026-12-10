import Foundation

/// A suggested track boundary (the start of the next track), with how sure the suggester is.
public struct BoundarySuggestion: Codable, Sendable, Equatable {
    public var time: Double
    /// 0…1. Below `BoundarySuggester.lowConfidence` the editor highlights the marker.
    public var confidence: Double

    public init(time: Double, confidence: Double) {
        self.time = time
        self.confidence = confidence
    }
}

/// Finds the gaps between songs on one side (brief §6.5, "Track boundary suggestion").
///
/// - With Discogs durations for every track: expected boundaries from the cumulative durations,
///   scaled to the side's measured length, each snapped to the quietest gap within ±15 s.
/// - Otherwise: silence detection (gaps ≥ 1 s below noise floor + 6 dB, tracks ≥ 30 s); the
///   deepest/longest gaps win if there are too many, the longest stretches are split evenly if
///   there are too few.
public enum BoundarySuggester {
    public static let lowConfidence = 0.5
    static let searchRadius = 15.0
    static let minimumGap = 1.0
    static let minimumTrack = 30.0
    static let floorMarginDB: Float = 6
    /// A gap has to be at least this far under the side's music level.
    static let minimumDepthDB: Float = 10
    static let gapBelowMusicDB: Float = 35
    /// Longer than this, a quiet stretch is a quiet passage, not a gap.
    static let maximumGap = 20.0

    /// Boundaries for `trackCount` tracks between `start` and `end` (so `trackCount − 1` of them).
    public static func suggest(_ f: HopFeatures, start: Double, end: Double, trackCount: Int,
                               durations: [Double?] = []) -> [BoundarySuggestion] {
        let wanted = trackCount - 1
        guard wanted > 0, end - start > 1, f.count > 0 else { return [] }
        let env = envelope(f)
        let lo = f.hop(at: start), hi = max(lo + 1, min(env.count, f.hop(at: end)))
        let side = Array(env[lo..<hi])
        let music = percentile(side, 0.5)

        let known = durations.compactMap { $0 }
        if durations.count == trackCount, known.count == trackCount, known.reduce(0, +) > 0 {
            return durationGuided(env, f, start: start, end: end, durations: known, music: music)
        }
        return silenceBased(env, f, start: start, end: end, wanted: wanted, side: side, music: music)
    }

    // MARK: Envelope

    /// Mid-band level in dB per 10 ms hop: a 50 ms moving RMS, then an 11-hop median so lone
    /// crackles don't open or close a gap.
    public static func envelope(_ f: HopFeatures) -> [Float] {
        let n = f.count
        guard n > 0 else { return [] }
        let squares = f.mids.prefix(n).map { $0 * $0 }
        var rms = [Float](repeating: 0, count: n)
        var sum: Float = 0
        let w = 5
        for i in 0..<n {
            sum += squares[i]
            if i >= w { sum -= squares[i - w] }
            rms[i] = LevelMath.dBFS((max(0, sum) / Float(min(i + 1, w))).squareRoot())
        }
        let half = 5
        var out = [Float](repeating: 0, count: n)
        var window = [Float]()
        window.reserveCapacity(2 * half + 1)
        for i in 0..<n {
            window.removeAll(keepingCapacity: true)
            for j in max(0, i - half)...min(n - 1, i + half) { window.append(rms[j]) }
            window.sort()
            out[i] = window[window.count / 2]
        }
        return out
    }

    // MARK: Duration-guided

    static func durationGuided(_ env: [Float], _ f: HopFeatures, start: Double, end: Double,
                               durations: [Double], music: Float) -> [BoundarySuggestion] {
        let scale = (end - start) / durations.reduce(0, +)
        var result: [BoundarySuggestion] = []
        var cumulative = 0.0
        var previous = start
        for k in 0..<(durations.count - 1) {
            cumulative += durations[k]
            let expected = start + cumulative * scale
            let remaining = Double(durations.count - 1 - k)
            let lower = max(expected - searchRadius, previous + 5)
            let upper = min(expected + searchRadius, end - 5 * remaining)
            guard upper > lower else {
                result.append(BoundarySuggestion(time: min(max(expected, previous + 1), end - 1), confidence: 0))
                previous = result.last!.time
                continue
            }
            let gap = quietestGap(env, f, from: lower, to: upper)
            let depth = Double(music - gap.level)
            let distance = abs(gap.centre - expected) / searchRadius
            let confidence = clamp(depth / 24) * (1 - 0.5 * distance)
            result.append(BoundarySuggestion(time: gap.centre, confidence: confidence))
            previous = gap.centre
        }
        return result
    }

    /// The lowest point in the range, widened to the stretch within 3 dB of it; returns its centre.
    static func quietestGap(_ env: [Float], _ f: HopFeatures, from: Double, to: Double) -> (centre: Double, level: Float) {
        let a = f.hop(at: from), b = max(a + 1, min(env.count, f.hop(at: to)))
        var best = a
        for i in a..<b where env[i] < env[best] { best = i }
        let ceiling = env[best] + 3
        var l = best, r = best
        while l > a, env[l - 1] <= ceiling { l -= 1 }
        while r < b - 1, env[r + 1] <= ceiling { r += 1 }
        return ((f.time(ofHop: l) + f.time(ofHop: r + 1)) / 2, env[best])
    }

    // MARK: Silence-based

    struct Gap {
        var start: Double
        var end: Double
        var level: Float
        var centre: Double { (start + end) / 2 }
        var length: Double { end - start }
    }

    static func silenceBased(_ env: [Float], _ f: HopFeatures, start: Double, end: Double, wanted: Int,
                             side: [Float], music: Float) -> [BoundarySuggestion] {
        // Noise floor: the quietest half second of the side (gaps are only a few % of a side,
        // so a percentile would land on the music).
        let floor = quietestWindow(side, hops: max(1, Int(0.5 / f.hopDuration)))
        // The quietest moment may be preamp hiss before the needle drop, quieter than the groove
        // noise in the gaps; anything 35 dB under the music counts as a gap too.
        let threshold = max(floor + floorMarginDB, music - gapBelowMusicDB)
        // Gaps: runs below the threshold, at least 1 s long, not in the lead-in or the last fade.
        var gaps: [Gap] = []
        var runStart: Int?
        let lo = f.hop(at: start), hi = min(env.count, f.hop(at: end))
        for i in lo...hi {
            let quiet = i < hi && env[i] < threshold
            if quiet {
                if runStart == nil { runStart = i }
            } else if let s = runStart {
                let level = percentile(Array(env[s..<i]), 0.5)
                let gap = Gap(start: f.time(ofHop: s), end: f.time(ofHop: i), level: level)
                if gap.length >= minimumGap, gap.length <= maximumGap, music - gap.level >= minimumDepthDB,
                   gap.centre - start >= minimumTrack, end - gap.centre >= minimumTrack {
                    gaps.append(gap)
                }
                runStart = nil
            }
        }

        // Best gaps first (deep and long), keeping every track at least 30 s long.
        let ranked = gaps.sorted { score($0, music) > score($1, music) }
        var chosen: [Gap] = []
        for gap in ranked where chosen.count < wanted {
            if chosen.allSatisfy({ abs($0.centre - gap.centre) >= minimumTrack }) { chosen.append(gap) }
        }
        var result = chosen.map { gap in
            BoundarySuggestion(time: gap.centre,
                               confidence: clamp(Double(music - gap.level) / 24) * min(1, gap.length / 2))
        }

        // No gaps at all (seamless, no durations): evenly spaced, flagged.
        if result.isEmpty {
            let step = (end - start) / Double(wanted + 1)
            return (1...wanted).map { BoundarySuggestion(time: start + Double($0) * step, confidence: 0) }
        }
        // Some gaps missing: split the longest stretches, flagged.
        while result.count < wanted {
            let points = [start] + result.map(\.time).sorted() + [end]
            var longest = 0
            for i in 0..<(points.count - 1) where points[i + 1] - points[i] > points[longest + 1] - points[longest] {
                longest = i
            }
            result.append(BoundarySuggestion(time: (points[longest] + points[longest + 1]) / 2, confidence: 0))
        }
        return result.sorted { $0.time < $1.time }
    }

    static func score(_ gap: Gap, _ music: Float) -> Double {
        Double(music - gap.level) * min(3, gap.length)
    }

    // MARK: Helpers

    static func percentile(_ values: [Float], _ p: Double) -> Float {
        guard !values.isEmpty else { return LevelMath.silenceDB }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }

    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    static func quietestWindow(_ values: [Float], hops: Int) -> Float {
        guard values.count >= hops else { return values.min() ?? LevelMath.silenceDB }
        var sum = values.prefix(hops).reduce(0, +)
        var best = sum
        for i in hops..<values.count {
            sum += values[i] - values[i - hops]
            best = min(best, sum)
        }
        return best / Float(hops)
    }
}
