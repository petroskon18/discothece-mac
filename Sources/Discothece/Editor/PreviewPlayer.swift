import AVFoundation
import Foundation
import Observation

/// Plays a side's take from a point (and optionally only for a while), for checking markers.
@MainActor
@Observable
final class PreviewPlayer {
    private(set) var sideId: String?
    private(set) var position: Double = 0
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playerURL: URL?
    @ObservationIgnored private var stopAt: Double?
    @ObservationIgnored private var timer: Timer?

    /// Plays `url` from `time`; stops at `until` if given.
    func play(sideId: String, url: URL, from time: Double, until: Double? = nil) {
        do {
            if playerURL != url || player == nil {
                player?.stop()
                player = try AVAudioPlayer(contentsOf: url)
                player?.prepareToPlay()
                playerURL = url
            }
        } catch {
            stop()
            return
        }
        guard let player else { return }
        player.currentTime = max(0, min(time, player.duration))
        stopAt = until
        self.sideId = sideId
        position = player.currentTime
        player.play()
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Plays 3 s either side of a marker (brief §6.6).
    func playAround(sideId: String, url: URL, marker: Double) {
        play(sideId: sideId, url: url, from: max(0, marker - 3), until: marker + 3)
    }

    func stop() {
        player?.stop()
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }

    private func tick() {
        guard let player else { return }
        position = player.currentTime
        if !player.isPlaying || (stopAt.map { position >= $0 } ?? false) {
            stop()
        }
    }
}
