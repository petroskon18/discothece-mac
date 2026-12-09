import Foundation
import Testing
@testable import DiscotheceCore

@Suite struct FFmpegParsingTests {
    let encoders = """
    Encoders:
     V..... = Video
     A..... = Audio
     ------
     V....D libx264              libx264 H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10 (codec h264)
     A....D aac                  AAC (Advanced Audio Coding)
     A..... aac_at               aac (AudioToolbox) (codec aac)
     A....D alac                 ALAC (Apple Lossless Audio Codec)
    """

    let filters = """
    Filters:
      T.. = Timeline support
      ------
     .. ebur128           A->N       EBU R128 scanner.
     TSC volume            A->A       Change input volume.
     .. loudnorm          A->A       EBU R128 loudness normalization
    """

    @Test func findsEncoders() {
        let names = FFmpegLocator.parseEncoderNames(encoders)
        #expect(names.isSuperset(of: ["aac", "aac_at", "alac", "libx264"]))
        #expect(!names.contains("="))
        #expect(!names.contains("Video"))
    }

    @Test func findsFilters() {
        let names = FFmpegLocator.parseFilterNames(filters)
        #expect(names == ["ebur128", "volume", "loudnorm"])
    }

    @Test func parsesVersion() {
        #expect(FFmpegLocator.parseVersion("ffmpeg version 9.1 Copyright (c) 2000-2026") == "9.1")
        #expect(FFmpegLocator.parseVersion("nonsense") == nil)
    }

    @Test func missingToolIsNil() async {
        let tools = await FFmpegLocator.inspect(ffmpeg: URL(fileURLWithPath: "/nonexistent/ffmpeg"), ffprobe: nil, source: .other)
        #expect(tools == nil)
    }
}

@Suite struct LevelMathTests {
    @Test func decibels() {
        #expect(LevelMath.dBFS(1) == 0)
        #expect(abs(LevelMath.dBFS(0.5) - (-6.0206)) < 0.001)
        #expect(LevelMath.dBFS(0) == LevelMath.silenceDB)
    }

    @Test func peakIsLargestMagnitude() {
        #expect(LevelMath.peak([0.1, -0.8, 0.3]) == 0.8)
    }

    @Test func clippingThresholdIsMinusHalfDB() {
        #expect(LevelMath.isClipping(peak: 0.95))          // −0.45 dBFS
        #expect(!LevelMath.isClipping(peak: 0.9))          // −0.92 dBFS
        #expect(LevelMath.isClipping(peak: 1.0))
    }

    @Test func meterHoldsThenFalls() {
        var m = MeterChannel()
        m.update(blockPeak: 0.5, dt: 0.03)                  // −6 dB
        #expect(abs(m.holdDB - (-6.02)) < 0.01)
        for _ in 0..<40 { m.update(blockPeak: 0, dt: 0.03) } // 1.2 s: hold stays
        #expect(abs(m.holdDB - (-6.02)) < 0.01)
        #expect(m.levelDB < -30)                            // level fell
        for _ in 0..<40 { m.update(blockPeak: 0, dt: 0.03) } // past 1.5 s: hold falls
        #expect(m.holdDB < -10)
    }

    @Test func clipLatchesUntilReset() {
        var m = MeterChannel()
        m.update(blockPeak: 0.99, dt: 0.03)
        m.update(blockPeak: 0.1, dt: 0.03)
        #expect(m.clipped)
        m.resetClip()
        #expect(!m.clipped)
    }
}

@Suite struct AudioDeviceTests {
    @Test func channelPairs() {
        func dev(_ ch: Int) -> AudioInputDevice {
            AudioInputDevice(id: 1, uid: "u", name: "n", inputChannels: ch, nominalSampleRate: 48_000, availableSampleRates: [48_000])
        }
        #expect(dev(1).channelPairs == [0])
        #expect(dev(2).channelPairs == [0])
        #expect(dev(4).channelPairs == [0, 2])
        #expect(dev(5).channelPairs == [0, 2])
    }

    @Test func locatesChannelsAcrossBuffers() {
        // One stereo buffer: channels 0, 1.
        #expect(ChannelLocator.locate(channel: 1, channelsPerBuffer: [2]) == ChannelLocator(buffer: 0, offset: 1, stride: 2))
        // Interface exposing a stereo stream then a 4-channel stream: channel 3 is the 2nd of buffer 1.
        #expect(ChannelLocator.locate(channel: 3, channelsPerBuffer: [2, 4]) == ChannelLocator(buffer: 1, offset: 1, stride: 4))
        // Mono non-interleaved buffers.
        #expect(ChannelLocator.locate(channel: 1, channelsPerBuffer: [1, 1]) == ChannelLocator(buffer: 1, offset: 0, stride: 1))
        #expect(ChannelLocator.locate(channel: 2, channelsPerBuffer: [2]) == nil)
    }

    @Test func peakOfInterleavedChannelUsesStride() {
        let interleaved: [Float] = [0.1, -0.9, 0.2, 0.3, -0.4, 0.5]   // L R L R L R
        interleaved.withUnsafeBufferPointer { p in
            #expect(LevelMath.peak(p.baseAddress!, count: 3, stride: 2) == 0.4)
            #expect(LevelMath.peak(p.baseAddress! + 1, count: 3, stride: 2) == 0.9)
        }
    }

    @Test func listingDevicesDoesNotCrash() {
        // Real hardware: whatever is plugged in. Every listed device must have input channels.
        for device in AudioDeviceCatalog.inputDevices() {
            #expect(device.inputChannels > 0)
            #expect(!device.uid.isEmpty)
        }
    }
}

@Suite struct SettingsTests {
    @Test func defaultOutputFolderUsesMacronName() {
        #expect(SettingsDefault.outputFolder.path.hasSuffix("/Music/Discothēcē"))
    }

    @Test func registeredDefaults() {
        let defaults = UserDefaults(suiteName: "discothece-tests-\(UUID().uuidString)")!
        SettingsDefault.register(in: defaults)
        #expect(defaults.string(forKey: SettingsKey.digitizedFieldName) == "Digitized")
        #expect(defaults.bool(forKey: SettingsKey.keepRunoutGroove) == false)
        #expect(defaults.double(forKey: SettingsKey.loudnessTargetLUFS) == -16)
        #expect(defaults.integer(forKey: SettingsKey.keepRawTakesDays) == 30)
    }
}

@Suite struct TokenStoreTests {
    @Test func roundTripAndDelete() throws {
        // A throwaway service name, so the real token is never touched.
        let store = TokenStore(service: "app.discothece.mac.tests.\(UUID().uuidString)")
        defer { store.delete(for: "Someone") }
        #expect(try store.token(for: "someone") == nil)
        #expect(!store.hasToken(for: "someone"))
        try store.save("first", for: "Someone")
        try store.save("second", for: "someone")          // usernames are case-insensitive; update in place
        #expect(store.hasToken(for: "SOMEONE"))
        #expect(try store.token(for: "someone") == "second")
        store.delete(for: "someone")
        #expect(try store.token(for: "someone") == nil)
    }
}
