import DiscotheceCore
import Foundation
import Observation

/// One recording session on screen: which side is next, the live take, its analysis.
@MainActor
@Observable
final class RecordingModel {
    enum Phase: Equatable {
        /// Waiting for the owner to put the side on and press Record.
        case ready
        case recording
        case analyzing
        /// The side's take, analysed, waiting for "next side" or "record again".
        case review(Take)
        case finished
    }

    private(set) var session: RecordingSession
    private(set) var phase: Phase = .ready
    /// The side being recorded or reviewed; when ready, the side about to be recorded.
    private(set) var side: PlannedSide?
    private(set) var elapsed: Double = 0
    private(set) var left = MeterChannel()
    private(set) var right = MeterChannel()
    private(set) var clippedThisTake = false
    /// Hop peaks of the take so far (10 ms each), for the live waveform.
    private(set) var livePeaks: [Float] = []
    /// Seconds left before auto-stop, while the run-out countdown runs.
    private(set) var countdown: Int?
    private(set) var message: String?
    private(set) var sampleRate: Double = 0

    let store = SessionStore()
    @ObservationIgnored private var recorder: TakeRecorder?
    @ObservationIgnored private var files: (audio: URL, features: URL)?
    @ObservationIgnored private var detector = RunoutDetector()
    @ObservationIgnored private var hopsRead = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var stopDeadline: Date?
    @ObservationIgnored private var autoStopCancelled = false
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var startedAt = Date()

    static let countdownSeconds = 5

    init(session: RecordingSession) {
        self.session = session
        side = session.nextSide
        phase = session.isComplete ? .finished : .ready
    }

    var isBusy: Bool { phase == .recording || phase == .analyzing }

    var keepRunout: Bool { UserDefaults.standard.bool(forKey: SettingsKey.keepRunoutGroove) }

    // MARK: Recording

    func record(device: AudioInputDevice, firstChannel: Int) async {
        guard phase == .ready, let side else { return }
        message = nil
        let rate = await TakeRecorder.prepareDevice(device)
        let files = store.newTakeFiles(for: side, in: session)
        do {
            try FileManager.default.createDirectory(at: files.audio.deletingLastPathComponent(), withIntermediateDirectories: true)
            try store.save(session)
            let recorder = TakeRecorder(url: files.audio, deviceID: device.id, firstChannel: firstChannel)
            try recorder.start(onDisconnect: { [weak self] in
                MainActor.assumeIsolated { self?.inputDisappeared() }
            })
            self.recorder = recorder
            self.files = files
            sampleRate = recorder.sampleRate > 0 ? recorder.sampleRate : rate
        } catch {
            message = error.localizedDescription
            return
        }
        detector = RunoutDetector()
        hopsRead = 0
        livePeaks = []
        livePeaks.reserveCapacity(TakeRecorder.maxHops)
        elapsed = 0
        clippedThisTake = false
        countdown = nil
        stopDeadline = nil
        autoStopCancelled = false
        left = MeterChannel()
        right = MeterChannel()
        startedAt = Date()
        lastTick = Date()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Recording a record side")
        phase = .recording
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let recorder else { return }
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        let snap = recorder.snapshot()
        left.update(blockPeak: snap.peakLeft, dt: dt)
        right.update(blockPeak: snap.peakRight, dt: dt)
        if snap.clippedBlocks > 0 { clippedThisTake = true }
        if recorder.sampleRate > 0 { elapsed = Double(snap.frames) / recorder.sampleRate }

        if snap.hopCount > hopsRead {
            let new = recorder.hops(from: hopsRead, to: snap.hopCount)
            hopsRead = snap.hopCount
            livePeaks.append(contentsOf: new.peaks)
            for i in new.peaks.indices where detector.detection == nil {
                if detector.feed(peak: new.peaks[i], mid: new.mids[i]) != nil, !autoStopCancelled {
                    stopDeadline = now.addingTimeInterval(TimeInterval(Self.countdownSeconds))
                }
            }
        }
        if let deadline = stopDeadline {
            let left = Int(deadline.timeIntervalSince(now).rounded(.up))
            if left <= 0 {
                stopDeadline = nil
                countdown = nil
                Task { await stop() }
            } else {
                countdown = left
            }
        }
    }

    /// "Keep recording": the run-out was a false alarm (or the owner wants more).
    func cancelAutoStop() {
        autoStopCancelled = true
        stopDeadline = nil
        countdown = nil
    }

    func stop(interrupted: Bool = false) async {
        guard phase == .recording, let recorder, let files, let side else { return }
        timer?.invalidate()
        timer = nil
        countdown = nil
        stopDeadline = nil
        if interrupted { recorder.markInterrupted() }
        let result = recorder.stop()
        self.recorder = nil
        endActivity()
        phase = .analyzing

        let features = result.features
        try? features.data().write(to: files.features, options: .atomic)
        let analysis = await Task.detached(priority: .userInitiated) { SideAnalyzer.analyze(features) }.value
        let take = Take(id: UUID(), sideId: side.id, audioFile: files.audio.lastPathComponent,
                        featuresFile: files.features.lastPathComponent, sampleRate: result.sampleRate,
                        frames: result.frames, clippedBlocks: result.clippedBlocks, interrupted: result.interrupted,
                        recordedAt: Date(), analysis: analysis)
        session.takes.append(take)
        do {
            try store.save(session)
        } catch {
            message = String(localized: "Couldn't save the session: \(error.localizedDescription)")
        }
        self.files = nil
        phase = .review(take)
    }

    /// Throws the take away (while recording or after) and goes back to the same side.
    func discard() async {
        switch phase {
        case .recording:
            timer?.invalidate()
            timer = nil
            _ = recorder?.stop()
            recorder = nil
            endActivity()
            if let files {
                try? FileManager.default.removeItem(at: files.audio)
                try? FileManager.default.removeItem(at: files.features)
            }
            files = nil
            countdown = nil
            phase = .ready
        case let .review(take):
            try? store.discard(take, from: &session)
            phase = .ready
        default:
            break
        }
    }

    private func inputDisappeared() {
        message = String(localized: "The audio input disappeared. What was recorded is kept; record the side again when it's back.")
        Task { await stop(interrupted: true) }
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    // MARK: Moving between sides

    /// After reviewing a take: on to the next side, or done.
    func next() {
        message = nil
        // A side recorded again: the new take replaces the older ones.
        if case let .review(take) = phase {
            for old in session.takes where old.sideId == take.sideId && old.id != take.id {
                try? store.discard(old, from: &session)
            }
        }
        side = session.nextSide
        phase = side == nil ? .finished : .ready
    }

    /// Record one side again (from review, or from the finished list).
    func recordAgain(_ side: PlannedSide) {
        guard !isBusy else { return }
        message = nil
        self.side = side
        phase = .ready
    }

    /// What the next step is called: "Flip to Side B", "Change to Disc 2 — Side C".
    func nextStepTitle() -> String {
        guard let current = side, let next = session.nextSide else { return String(localized: "All sides recorded") }
        if next.disc == current.disc { return String(localized: "Flip to Side \(next.letter)") }
        return String(localized: "Change to \(next.label)")
    }

    func features(of take: Take) -> HopFeatures? {
        store.features(of: take, in: session)
    }

    func deleteSession() throws {
        try store.delete(session)
    }
}
