import DiscotheceCore
import SwiftUI

/// Stereo level meter: −60…0 dBFS bars with a peak-hold mark, a −6 dBFS guide and a clip latch.
struct LevelMeterView: View {
    let left: MeterChannel
    let right: MeterChannel
    var onResetClip: () -> Void = {}

    private static let floorDB: Float = -60

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            bar("L", left)
            bar("R", right)
            scale
            if left.clipped || right.clipped {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text("Clipping: a peak reached −0.5 dBFS. Turn the input gain down so peaks sit around −6 dBFS.")
                        .font(.callout)
                    Spacer()
                    Button("Reset", action: onResetClip)
                        .controlSize(.small)
                        .accessibilityLabel("Reset clipping warning")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func bar(_ label: String, _ channel: MeterChannel) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Theme.mono(11, medium: true))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.rule.opacity(0.6))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(fill(for: channel.levelDB))
                        .frame(width: w * fraction(channel.levelDB))
                    Rectangle()     // −6 dBFS guide
                        .fill(Theme.inkSoft.opacity(0.5))
                        .frame(width: 1)
                        .offset(x: w * fraction(LevelMath.recommendedPeakDB))
                    Rectangle()     // peak hold
                        .fill(channel.clipped ? Color.red : Theme.ink)
                        .frame(width: 2)
                        .offset(x: max(0, w * fraction(channel.holdDB) - 2))
                        .opacity(channel.holdDB > Self.floorDB ? 1 : 0)
                }
            }
            .frame(height: 10)
            Text(readout(channel.holdDB))
                .font(Theme.mono(11))
                .foregroundStyle(channel.clipped ? Color.red : .secondary)
                .frame(width: 58, alignment: .trailing)
                .monospacedDigit()
        }
        .accessibilityElement()
        .accessibilityLabel(label == "L" ? Text("Left channel") : Text("Right channel"))
        .accessibilityValue(Text("Peak \(readout(channel.holdDB))\(channel.clipped ? ", clipping" : "")"))
    }

    private var scale: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 12, height: 1)
            GeometryReader { geo in
                ForEach([-60, -40, -20, -12, -6, 0], id: \.self) { db in
                    Text(db == 0 ? "0" : "\(db)")
                        .font(Theme.mono(9))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                        .position(x: geo.size.width * fraction(Float(db)), y: 6)
                }
            }
            .frame(height: 12)
            Color.clear.frame(width: 58, height: 1)
        }
        .accessibilityHidden(true)
    }

    private func fraction(_ db: Float) -> CGFloat {
        CGFloat(min(1, max(0, (db - Self.floorDB) / -Self.floorDB)))
    }

    private func fill(for db: Float) -> Color {
        if db >= LevelMath.clipThresholdDB { return .red }
        if db >= -3 { return Theme.brass }
        return Theme.accent
    }

    private func readout(_ db: Float) -> String {
        db <= Self.floorDB ? "−∞ dB" : String(format: "%.1f dB", db).replacingOccurrences(of: "-", with: "−")
    }
}
