import Foundation

/// A second-order IIR filter (RBJ cookbook), direct form I, one channel.
public struct Biquad: Sendable {
    private var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    public static func highPass(_ frequency: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let c = cos(w)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    public static func lowPass(_ frequency: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let c = cos(w)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 - c) / 2 / a0), b1: Float((1 - c) / a0), b2: Float((1 - c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    private init(b0: Float, b1: Float, b2: Float, a1: Float, a2: Float) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}

/// Turns stereo audio into 10 ms "hops": the broadband peak (for waveforms and click detection)
/// and the RMS of a 200 Hz–4 kHz band (music energy, ignoring rumble and click spikes' extremes).
///
/// Allocation-free after `init`, so the recorder can run it on the audio thread.
public struct FeatureExtractor: Sendable {
    public static let hopDuration = 0.01

    public let sampleRate: Double
    public let hopFrames: Int
    private var hp1: Biquad, hp2: Biquad, lp1: Biquad, lp2: Biquad
    private var count = 0
    private var peak: Float = 0
    private var sumSquares: Float = 0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hopFrames = max(1, Int((sampleRate * Self.hopDuration).rounded()))
        // Two cascaded sections each side: a 4th-order band, so 50 Hz hum and rumble stay out.
        hp1 = .highPass(200, sampleRate: sampleRate)
        hp2 = .highPass(200, sampleRate: sampleRate)
        lp1 = .lowPass(4000, sampleRate: sampleRate)
        lp2 = .lowPass(4000, sampleRate: sampleRate)
    }

    /// Feeds interleaved stereo frames; calls `emit(peak, midRMS)` (both linear) for each finished hop.
    public mutating func process(_ interleaved: UnsafePointer<Float>, frames: Int, emit: (Float, Float) -> Void) {
        for i in 0..<frames {
            let l = interleaved[2 * i], r = interleaved[2 * i + 1]
            peak = max(peak, abs(l), abs(r))
            let mid = lp2.process(lp1.process(hp2.process(hp1.process((l + r) * 0.5))))
            sumSquares += mid * mid
            count += 1
            if count == hopFrames {
                emit(peak, (sumSquares / Float(hopFrames)).squareRoot())
                count = 0
                peak = 0
                sumSquares = 0
            }
        }
    }
}

/// The hop features of one take. Saved next to the take so analysis and waveforms never need to
/// re-read a 25-minute 96 kHz file.
public struct HopFeatures: Sendable, Equatable {
    public var peaks: [Float]
    public var mids: [Float]
    public var hopDuration: Double

    public init(peaks: [Float] = [], mids: [Float] = [], hopDuration: Double = FeatureExtractor.hopDuration) {
        self.peaks = peaks
        self.mids = mids
        self.hopDuration = hopDuration
    }

    public var count: Int { min(peaks.count, mids.count) }
    public var duration: Double { Double(count) * hopDuration }

    public func time(ofHop index: Int) -> Double { Double(index) * hopDuration }
    public func hop(at time: Double) -> Int { max(0, min(count, Int((time / hopDuration).rounded(.down)))) }

    // File: "DSCF", version, hop duration, count, then peaks, then mids (Float32 little-endian).
    private static let magic: UInt32 = 0x4643_5344

    public func data() -> Data {
        var data = Data()
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(Self.magic.littleEndian)
        append(UInt32(1).littleEndian)
        append(hopDuration.bitPattern.littleEndian)
        append(UInt64(count).littleEndian)
        peaks.prefix(count).withUnsafeBytes { data.append(contentsOf: $0) }
        mids.prefix(count).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    public init(data: Data) throws {
        struct Corrupt: Error {}
        guard data.count >= 24 else { throw Corrupt() }
        func read<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        guard read(UInt32.self, at: 0) == Self.magic, read(UInt32.self, at: 4) == 1 else { throw Corrupt() }
        hopDuration = Double(bitPattern: read(UInt64.self, at: 8))
        let n = Int(read(UInt64.self, at: 16))
        guard data.count >= 24 + 8 * n else { throw Corrupt() }
        peaks = data.withUnsafeBytes { raw in
            (0..<n).map { raw.loadUnaligned(fromByteOffset: 24 + 4 * $0, as: Float.self) }
        }
        mids = data.withUnsafeBytes { raw in
            (0..<n).map { raw.loadUnaligned(fromByteOffset: 24 + 4 * n + 4 * $0, as: Float.self) }
        }
    }

    /// Features of interleaved stereo samples (tests, and rebuilding a lost sidecar).
    public static func extract(interleaved: [Float], sampleRate: Double) -> HopFeatures {
        var extractor = FeatureExtractor(sampleRate: sampleRate)
        var features = HopFeatures(hopDuration: Double(extractor.hopFrames) / sampleRate)
        interleaved.withUnsafeBufferPointer { buffer in
            extractor.process(buffer.baseAddress!, frames: buffer.count / 2) { peak, mid in
                features.peaks.append(peak)
                features.mids.append(mid)
            }
        }
        return features
    }
}
