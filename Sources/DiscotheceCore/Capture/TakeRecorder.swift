import AudioToolbox
import CoreAudio
import Foundation
import os

/// Records one side take: a stereo channel pair from a Core Audio input, written as 24-bit PCM
/// (CAF) at the device's rate while it plays. Nothing is held in memory beyond small buffers:
/// samples go straight to `ExtAudioFileWriteAsync`, which is safe on the audio thread.
///
/// Alongside, the audio thread computes 10 ms hop features (peak, mid-band RMS) into a
/// preallocated log, which drives the live waveform and run-out auto-stop, and is saved next to
/// the take for the analysis and the editor.
public final class TakeRecorder: @unchecked Sendable {
    public enum RecorderError: Error, LocalizedError {
        case notEnoughSpace(needed: Int64, available: Int64)
        case file(OSStatus)
        case input(String)

        public var errorDescription: String? {
            switch self {
            case let .notEnoughSpace(needed, available):
                let f = ByteCountFormatter()
                return String(localized: "Not enough free disk space to record a side: \(f.string(fromByteCount: available)) free, about \(f.string(fromByteCount: needed)) needed.")
            case let .file(status):
                return String(localized: "Couldn't create the recording file (error \(status)).")
            case let .input(message):
                return message
            }
        }
    }

    public struct Result: Sendable {
        public var frames: Int64
        public var sampleRate: Double
        public var clippedBlocks: Int
        public var interrupted: Bool
        public var features: HopFeatures
    }

    /// Live numbers for the UI, read on the main thread.
    public struct Snapshot: Sendable {
        public var frames: Int64
        public var peakLeft: Float
        public var peakRight: Float
        public var clippedBlocks: Int
        public var hopCount: Int
    }

    /// Room for 25 minutes at 24/96 stereo (~0.9 GB), with margin.
    public static let bytesNeededPerSide: Int64 = 1_200_000_000
    public static let maxHops = 90 * 60 * 100   // 90 minutes of 10 ms hops

    public let url: URL
    public let deviceID: AudioDeviceID
    public let firstChannel: Int
    public private(set) var sampleRate: Double = 0

    private var input: DeviceInput?
    private var file: ExtAudioFileRef?
    private let state = OSAllocatedUnfairLock(initialState: LiveState())
    private let hopPeaks: UnsafeMutablePointer<Float>
    private let hopMids: UnsafeMutablePointer<Float>
    private var audio: AudioThreadState?
    private var interrupted = false

    struct LiveState {
        var frames: Int64 = 0
        var peakLeft: Float = 0
        var peakRight: Float = 0
        var clippedBlocks = 0
        var hopCount = 0
    }

    /// Everything the audio thread touches, created before the input starts.
    final class AudioThreadState: @unchecked Sendable {
        var extractor: FeatureExtractor
        let scratch: UnsafeMutablePointer<Float>
        let capacity = 16_384
        let file: ExtAudioFileRef
        let hopPeaks: UnsafeMutablePointer<Float>
        let hopMids: UnsafeMutablePointer<Float>
        let state: OSAllocatedUnfairLock<LiveState>
        let firstChannel: Int
        let clip = LevelMath.linear(LevelMath.clipThresholdDB)

        init(sampleRate: Double, file: ExtAudioFileRef, hopPeaks: UnsafeMutablePointer<Float>,
             hopMids: UnsafeMutablePointer<Float>, state: OSAllocatedUnfairLock<LiveState>, firstChannel: Int) {
            extractor = FeatureExtractor(sampleRate: sampleRate)
            scratch = .allocate(capacity: capacity * 2)
            self.file = file
            self.hopPeaks = hopPeaks
            self.hopMids = hopMids
            self.state = state
            self.firstChannel = firstChannel
        }

        deinit { scratch.deallocate() }

        /// Runs on the device's real-time thread: no locks held for long, no allocation.
        func handle(_ inputData: UnsafePointer<AudioBufferList>, frames: Int) {
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard let l = ChannelLocator.locate(channel: firstChannel, in: list) else { return }
            let r = ChannelLocator.locate(channel: firstChannel + 1, in: list) ?? l
            guard let lData = list[l.buffer].mData?.assumingMemoryBound(to: Float.self),
                  let rData = list[r.buffer].mData?.assumingMemoryBound(to: Float.self) else { return }
            var done = 0
            while done < frames {
                let n = min(frames - done, capacity)
                var peakL: Float = 0, peakR: Float = 0
                for i in 0..<n {
                    let a = lData[(done + i) * l.stride + l.offset]
                    let b = rData[(done + i) * r.stride + r.offset]
                    scratch[2 * i] = a
                    scratch[2 * i + 1] = b
                    peakL = max(peakL, abs(a))
                    peakR = max(peakR, abs(b))
                }
                var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(n * 8), mData: scratch))
                ExtAudioFileWriteAsync(file, UInt32(n), &abl)
                var hops = state.withLock { $0.hopCount }
                let peaks = hopPeaks, mids = hopMids
                extractor.process(scratch, frames: n) { peak, mid in
                    if hops < TakeRecorder.maxHops {
                        peaks[hops] = peak
                        mids[hops] = mid
                        hops += 1
                    }
                }
                let blockL = peakL, blockR = peakR, hopCount = hops, clipped = peakL >= clip || peakR >= clip
                state.withLock {
                    $0.frames += Int64(n)
                    $0.peakLeft = max($0.peakLeft, blockL)
                    $0.peakRight = max($0.peakRight, blockR)
                    if clipped { $0.clippedBlocks += 1 }
                    $0.hopCount = hopCount
                }
                done += n
            }
        }
    }

    public init(url: URL, deviceID: AudioDeviceID, firstChannel: Int) {
        self.url = url
        self.deviceID = deviceID
        self.firstChannel = firstChannel
        hopPeaks = .allocate(capacity: Self.maxHops)
        hopMids = .allocate(capacity: Self.maxHops)
    }

    deinit {
        input?.stop()
        if let file { ExtAudioFileDispose(file) }
        hopPeaks.deallocate()
        hopMids.deallocate()
    }

    public static func checkDiskSpace(at directory: URL) throws {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available < bytesNeededPerSide {
            throw RecorderError.notEnoughSpace(needed: bytesNeededPerSide, available: available)
        }
    }

    /// Starts writing at the device's current rate (`prepareDevice` first asks it for 96 kHz).
    public func start(onDisconnect: @escaping @Sendable () -> Void) throws {
        try Self.checkDiskSpace(at: url.deletingLastPathComponent())
        let input = DeviceInput(deviceID: deviceID)
        sampleRate = input.sampleRate
        guard sampleRate > 0 else { throw RecorderError.input(String(localized: "The input has no sample rate.")) }

        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 6, mFramesPerPacket: 1, mBytesPerFrame: 6, mChannelsPerFrame: 2,
            mBitsPerChannel: 24, mReserved: 0)
        var ref: ExtAudioFileRef?
        var status = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &fileFormat, nil,
                                               AudioFileFlags.eraseFile.rawValue, &ref)
        guard status == noErr, let ref else { throw RecorderError.file(status) }
        var client = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
            mBitsPerChannel: 32, mReserved: 0)
        status = ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat,
                                         UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client)
        guard status == noErr else {
            ExtAudioFileDispose(ref)
            throw RecorderError.file(status)
        }
        ExtAudioFileWriteAsync(ref, 0, nil)   // primes the async writer off the audio thread
        file = ref

        let audio = AudioThreadState(sampleRate: sampleRate, file: ref, hopPeaks: hopPeaks, hopMids: hopMids,
                                     state: state, firstChannel: firstChannel)
        self.audio = audio

        do {
            try input.start(handler: { inputData, frames in
                audio.handle(inputData, frames: frames)
            }, onDisconnect: onDisconnect)
        } catch {
            ExtAudioFileDispose(ref)
            file = nil
            throw RecorderError.input(error.localizedDescription)
        }
        self.input = input
    }

    /// Peaks since the last call, frame count, clip count and hops so far.
    public func snapshot() -> Snapshot {
        state.withLock {
            let s = Snapshot(frames: $0.frames, peakLeft: $0.peakLeft, peakRight: $0.peakRight,
                             clippedBlocks: $0.clippedBlocks, hopCount: $0.hopCount)
            $0.peakLeft = 0
            $0.peakRight = 0
            return s
        }
    }

    /// Hops `from..<to` (already written; safe to read while recording).
    public func hops(from: Int, to: Int) -> (peaks: [Float], mids: [Float]) {
        guard to > from else { return ([], []) }
        return (Array(UnsafeBufferPointer(start: hopPeaks + from, count: to - from)),
                Array(UnsafeBufferPointer(start: hopMids + from, count: to - from)))
    }

    public func markInterrupted() { interrupted = true }

    /// Stops the input and closes the file (flushing everything written).
    public func stop() -> Result {
        input?.stop()
        input = nil
        if let file {
            ExtAudioFileDispose(file)
            self.file = nil
        }
        let s = state.withLock { $0 }
        let hops = self.hops(from: 0, to: s.hopCount)
        let hopDuration = audio.map { Double($0.extractor.hopFrames) / sampleRate } ?? FeatureExtractor.hopDuration
        return Result(frames: s.frames, sampleRate: sampleRate, clippedBlocks: s.clippedBlocks, interrupted: interrupted,
                      features: HopFeatures(peaks: hops.peaks, mids: hops.mids, hopDuration: hopDuration))
    }

    /// Asks the device for 96 kHz if it offers it (brief §3); otherwise records at its own rate.
    /// Returns the rate the device runs at afterwards.
    public static func prepareDevice(_ device: AudioInputDevice) async -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        func current() -> Double {
            var rate = Float64(0)
            var size = UInt32(MemoryLayout<Float64>.size)
            return AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &rate) == noErr ? rate : 0
        }
        guard device.supports96k, current() != 96_000 else { return current() }
        var rate = Float64(96_000)
        AudioObjectSetPropertyData(device.id, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &rate)
        for _ in 0..<40 where current() != 96_000 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return current()
    }
}
