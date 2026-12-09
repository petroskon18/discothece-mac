import Accelerate
import Foundation

public enum LevelMath {
    /// The floor of meters and readouts.
    public static let silenceDB: Float = -90
    /// Any sample at or above this is treated as clipping (brief §6.4: ≥ −0.5 dBFS).
    public static let clipThresholdDB: Float = -0.5
    /// What we recommend peaks sit around.
    public static let recommendedPeakDB: Float = -6

    public static func dBFS(_ linear: Float) -> Float {
        linear > 0 ? max(silenceDB, 20 * log10(linear)) : silenceDB
    }

    public static func linear(_ dB: Float) -> Float {
        powf(10, dB / 20)
    }

    /// Largest absolute sample value (0…1 for in-range float audio).
    public static func peak(_ samples: UnsafePointer<Float>, count: Int, stride: Int = 1) -> Float {
        guard count > 0 else { return 0 }
        var result: Float = 0
        vDSP_maxmgv(samples, vDSP_Stride(stride), &result, vDSP_Length(count))
        return result
    }

    public static func peak(_ samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { peak($0.baseAddress!, count: $0.count) }
    }

    public static func isClipping(peak: Float) -> Bool {
        peak >= linear(clipThresholdDB)
    }
}

/// One meter channel: the current level, a peak-hold marker that waits then falls, and a
/// clip latch that stays on until reset (so a single clip can't be missed).
public struct MeterChannel: Sendable, Equatable {
    public var levelDB: Float = LevelMath.silenceDB
    public var holdDB: Float = LevelMath.silenceDB
    public var clipped = false

    private var holdAge: TimeInterval = 0

    /// Seconds the peak-hold marker stays put before it starts falling.
    public static let holdTime: TimeInterval = 1.5
    /// How fast the level and the marker fall, in dB per second.
    public static let fallRate: Float = 24

    public init() {}

    /// Feed the block peak (linear) measured since the last update, `dt` seconds ago.
    public mutating func update(blockPeak: Float, dt: TimeInterval) {
        let db = LevelMath.dBFS(blockPeak)
        let fallen = levelDB - MeterChannel.fallRate * Float(dt)
        levelDB = max(db, fallen, LevelMath.silenceDB)

        if db >= holdDB {
            holdDB = db
            holdAge = 0
        } else {
            holdAge += dt
            if holdAge > MeterChannel.holdTime {
                holdDB = max(levelDB, holdDB - MeterChannel.fallRate * Float(dt))
            }
        }
        if LevelMath.isClipping(peak: blockPeak) { clipped = true }
    }

    public mutating func resetClip() {
        clipped = false
    }
}
