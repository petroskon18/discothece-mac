import CoreAudio
import Foundation

/// Reads audio straight from one Core Audio input device through a HAL I/O callback.
///
/// Used instead of AVAudioEngine: switching AVAudioEngine's input to a device other than the
/// system output makes it rebuild itself over and over (configuration-change loop). A HAL IOProc
/// is input-only, runs at the device's own rate, and doesn't care what the output device is.
/// The HAL always hands IOProcs 32-bit float samples, interleaved per stream buffer.
public final class DeviceInput: @unchecked Sendable {
    public typealias Handler = @Sendable (_ buffers: UnsafePointer<AudioBufferList>, _ frames: Int) -> Void

    public enum InputError: Error, LocalizedError {
        case coreAudio(String, OSStatus)
        public var errorDescription: String? {
            switch self {
            case let .coreAudio(what, status): return "\(what) (Core Audio error \(status))"
            }
        }
    }

    public let deviceID: AudioDeviceID
    private var procID: AudioDeviceIOProcID?
    private var aliveListener: AudioObjectPropertyListenerBlock?
    private let queue = DispatchQueue(label: "Discothece.DeviceInput", qos: .userInteractive)

    public init(deviceID: AudioDeviceID) {
        self.deviceID = deviceID
    }

    deinit { stop() }

    /// Starts calling `handler` on the device's real-time thread. `onDisconnect` runs on the main queue.
    public func start(handler: @escaping Handler, onDisconnect: @escaping @Sendable () -> Void) throws {
        stop()
        var id: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&id, deviceID, queue) { _, inputData, _, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard let first = list.first, first.mNumberChannels > 0 else { return }
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
            handler(inputData, frames)
        }
        guard status == noErr, let id else { throw InputError.coreAudio("Couldn't open the input", status) }
        procID = id

        let startStatus = AudioDeviceStart(deviceID, id)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, id)
            procID = nil
            throw InputError.coreAudio("Couldn't start the input", startStatus)
        }

        // Unplugged: the device stops being "alive".
        var address = Self.aliveAddress
        let device = deviceID
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            if !Self.isAlive(device) { onDisconnect() }
        }
        AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, listener)
        aliveListener = listener
    }

    public func stop() {
        if let listener = aliveListener {
            var address = Self.aliveAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, .main, listener)
            aliveListener = nil
        }
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
            self.procID = nil
        }
    }

    /// The device's current sample rate.
    public var sampleRate: Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr ? rate : 0
    }

    private static let aliveAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsAlive,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    static func isAlive(_ device: AudioDeviceID) -> Bool {
        var address = aliveAddress
        var alive = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }
}

/// Finds one channel in a HAL buffer list, whose buffers may each hold several interleaved channels.
public struct ChannelLocator: Sendable, Equatable {
    public let buffer: Int
    public let offset: Int
    public let stride: Int

    /// `channel` is zero-based across all buffers; returns nil if the device has fewer channels.
    public static func locate(channel: Int, channelsPerBuffer: [Int]) -> ChannelLocator? {
        var first = 0
        for (index, count) in channelsPerBuffer.enumerated() {
            if channel < first + count {
                return ChannelLocator(buffer: index, offset: channel - first, stride: count)
            }
            first += count
        }
        return nil
    }

    /// Same as above, reading the layout from the buffer list itself (no allocation; safe on the audio thread).
    public static func locate(channel: Int, in list: UnsafeMutableAudioBufferListPointer) -> ChannelLocator? {
        var first = 0
        for index in 0..<list.count {
            let count = Int(list[index].mNumberChannels)
            if channel < first + count {
                return ChannelLocator(buffer: index, offset: channel - first, stride: count)
            }
            first += count
        }
        return nil
    }

    /// Peak of this channel in the buffer list (32-bit float samples).
    public func peak(in list: UnsafeMutableAudioBufferListPointer, frames: Int) -> Float {
        guard buffer < list.count, frames > 0, let data = list[buffer].mData else { return 0 }
        let samples = data.assumingMemoryBound(to: Float.self) + offset
        return LevelMath.peak(samples, count: frames, stride: stride)
    }
}
