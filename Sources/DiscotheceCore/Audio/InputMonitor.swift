import AVFoundation
import CoreAudio
import Foundation
import Observation
import os

/// Live stereo level meter on a chosen Core Audio input device and channel pair.
///
/// Audio comes straight from the device (`DeviceInput`, a HAL IOProc). The audio thread only
/// writes block peaks into a lock-protected box; a 30 Hz timer on the main actor turns them into
/// meter state for the UI. Nothing is recorded here (that's the capture engine).
@MainActor
@Observable
public final class InputMonitor {
    public enum Permission: Sendable { case granted, denied, undetermined }

    public private(set) var left = MeterChannel()
    public private(set) var right = MeterChannel()
    public private(set) var isRunning = false
    /// The device's sample rate while running.
    public private(set) var sampleRate: Double = 0
    public private(set) var errorMessage: String?

    @ObservationIgnored private var input: DeviceInput?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let peaks = PeakBox()
    @ObservationIgnored private var lastTick = Date()

    public init() {}

    public static var permission: Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public var clipped: Bool { left.clipped || right.clipped }

    public func resetClip() {
        left.resetClip()
        right.resetClip()
    }

    /// Meters channels `firstChannel` and `firstChannel + 1` (zero-based). A mono device shows its
    /// one channel on both bars.
    public func start(deviceID: AudioDeviceID, firstChannel: Int) {
        stop()
        errorMessage = nil
        let input = DeviceInput(deviceID: deviceID)
        let peaks = self.peaks
        do {
            try input.start(handler: { inputData, frames in
                let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
                guard let l = ChannelLocator.locate(channel: firstChannel, in: list) else { return }
                let r = ChannelLocator.locate(channel: firstChannel + 1, in: list) ?? l
                peaks.record(left: l.peak(in: list, frames: frames), right: r.peak(in: list, frames: frames))
            }, onDisconnect: { [weak self] in
                MainActor.assumeIsolated {
                    self?.stop()
                    self?.errorMessage = String(localized: "The input was disconnected.")
                }
            })
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        self.input = input
        sampleRate = input.sampleRate
        isRunning = true
        left = MeterChannel()
        right = MeterChannel()
        lastTick = Date()
        _ = peaks.take()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        input?.stop()
        input = nil
        isRunning = false
        left = MeterChannel()
        right = MeterChannel()
    }

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        let (l, r) = peaks.take()
        left.update(blockPeak: l, dt: dt)
        right.update(blockPeak: r, dt: dt)
    }
}

/// Max block peaks since the last read; written on the audio thread, read on the main thread.
final class PeakBox: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (left: Float(0), right: Float(0)))

    func record(left: Float, right: Float) {
        state.withLock {
            $0.left = max($0.left, left)
            $0.right = max($0.right, right)
        }
    }

    func take() -> (Float, Float) {
        state.withLock {
            let value = ($0.left, $0.right)
            $0 = (0, 0)
            return value
        }
    }
}
