import AVFoundation
import AudioToolbox
import Foundation
import Observation
import os

/// Live stereo level meter on a chosen Core Audio input device and channel pair.
///
/// The audio thread only writes block peaks into a lock-protected box; a 30 Hz timer on the main
/// actor turns them into meter state for the UI. Nothing is recorded here (that's the capture engine).
@MainActor
@Observable
public final class InputMonitor {
    public enum Permission: Sendable { case granted, denied, undetermined }

    public private(set) var left = MeterChannel()
    public private(set) var right = MeterChannel()
    public private(set) var isRunning = false
    /// The device's actual input format while running.
    public private(set) var sampleRate: Double = 0
    public private(set) var channelCount = 0
    public private(set) var errorMessage: String?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private let peaks = PeakBox()
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var currentDevice: AudioDeviceID?
    @ObservationIgnored private var currentFirstChannel = 0
    @ObservationIgnored private var recentRestarts: [Date] = []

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

    public func start(deviceID: AudioDeviceID, firstChannel: Int) {
        stop()
        errorMessage = nil
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else {
            errorMessage = String(localized: "This input can't be opened.")
            return
        }
        var device = deviceID
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            errorMessage = String(localized: "Couldn't switch to this input (Core Audio error \(status)).")
            return
        }
        let format = input.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            errorMessage = String(localized: "This input reports no channels.")
            return
        }
        let channels = Int(format.channelCount)
        let l = min(firstChannel, channels - 1)
        let r = min(firstChannel + 1, channels - 1)
        let peaks = self.peaks
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            peaks.record(left: LevelMath.peak(data[l], count: n), right: LevelMath.peak(data[r], count: n))
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            errorMessage = String(localized: "Couldn't start the input: \(error.localizedDescription)")
            return
        }
        self.engine = engine
        sampleRate = format.sampleRate
        channelCount = channels
        isRunning = true
        left = MeterChannel()
        right = MeterChannel()
        lastTick = Date()

        currentDevice = deviceID
        currentFirstChannel = firstChannel

        // AVAudioEngine stops itself when the device's configuration changes. That happens right
        // after switching devices and whenever another app changes the sample rate; restart then.
        // If the device is gone, stop and say so.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        currentDevice = nil
        isRunning = false
        left = MeterChannel()
        right = MeterChannel()
    }

    private func configurationChanged() {
        guard let device = currentDevice else { return }
        let firstChannel = currentFirstChannel
        let stillThere = AudioDeviceCatalog.inputDevices().contains { $0.id == device }
        let now = Date()
        recentRestarts = recentRestarts.filter { now.timeIntervalSince($0) < 5 } + [now]
        guard stillThere else {
            stop()
            errorMessage = String(localized: "The input was disconnected.")
            return
        }
        guard recentRestarts.count <= 4 else {
            stop()
            errorMessage = String(localized: "The input keeps changing its settings. Check it in Audio MIDI Setup.")
            return
        }
        // Let Core Audio settle before reopening the device.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentDevice == device else { return }
                self.start(deviceID: device, firstChannel: firstChannel)
            }
        }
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
