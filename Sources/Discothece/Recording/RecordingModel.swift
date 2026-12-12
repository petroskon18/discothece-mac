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
            // An earlier complete take of this side counts again: carry on from where the session is.
            if session.take(for: take.sideId).map({ !$0.interrupted }) == true {
                side = session.nextSide
                phase = side == nil ? .finished : .ready
            } else {
                phase = .ready
            }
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
        // A side recorded again: a complete new take replaces the older ones. An interrupted one
        // doesn't: the earlier takes and their marks stay, and discarding the fragment brings them back.
        if case let .review(take) = phase, !take.interrupted {
            for old in session.takes where old.sideId == take.sideId && old.id != take.id {
                try? store.discard(old, from: &session)
            }
            // New take, new markers: the old ones were for different audio.
            if session.edits?[take.sideId] != nil {
                session.edits?[take.sideId] = nil
                try? store.save(session)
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

    // MARK: Editor

    /// Hop features per side id, loaded when the editor opens.
    private(set) var features: [String: HopFeatures] = [:]
    private(set) var isPreparingEditor = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    func take(for side: PlannedSide) -> Take? { session.take(for: side.id) }

    func edit(for side: PlannedSide) -> SideEdit? { session.edits?[side.id] }

    /// Loads features and makes suggestions for sides that have none yet.
    func prepareEditor() async {
        guard !isPreparingEditor else { return }
        isPreparingEditor = true
        defer { isPreparingEditor = false }
        let session = self.session
        let store = self.store
        let keep = keepRunout
        let loaded: [String: HopFeatures] = await Task.detached(priority: .userInitiated) {
            var out: [String: HopFeatures] = [:]
            for side in session.sides {
                if let take = session.take(for: side.id), let f = store.features(of: take, in: session) { out[side.id] = f }
            }
            return out
        }.value
        features = loaded

        var edits = self.session.edits ?? [:]
        // Numeric tracklists: split the tracks over the sides by their recorded lengths.
        if !self.session.unassignedTracks.isEmpty, self.session.trackCounts == nil {
            let lengths = self.session.sides.map { side -> Double in
                guard let a = self.session.take(for: side.id)?.analysis else { return 0 }
                return a.end(keepRunout: keep) - a.start
            }
            self.session.trackCounts = self.session.proportionalTrackCounts(sideLengths: lengths)
        }
        let current = self.session
        let missing = current.sides.filter { edits[$0.id] == nil && loaded[$0.id] != nil && current.take(for: $0.id) != nil }
        let suggested: [String: SideEdit] = await Task.detached(priority: .userInitiated) {
            var out: [String: SideEdit] = [:]
            for side in missing {
                out[side.id] = current.suggestEdit(for: side, take: current.take(for: side.id)!, features: loaded[side.id]!,
                                                   keepRunout: keep)
            }
            return out
        }.value
        edits.merge(suggested) { old, _ in old }
        self.session.edits = edits
        saveNow()
    }

    /// Changes one side's markers or titles, and saves shortly after.
    func edit(_ side: PlannedSide, _ change: (inout SideEdit) -> Void) {
        guard var edit = session.edits?[side.id] else { return }
        change(&edit)
        session.edits?[side.id] = edit
        scheduleSave()
    }

    /// Throws away the owner's markers for a side and suggests again.
    func resuggest(_ side: PlannedSide) {
        guard let take = session.take(for: side.id), let f = features[side.id] else { return }
        session.edits?[side.id] = session.suggestEdit(for: side, take: take, features: f, keepRunout: keepRunout)
        saveNow()
    }

    /// For numeric tracklists: one more or one fewer track on this side, taken from or given to
    /// the next side (the last side trades with the one before).
    func changeTrackCount(_ side: PlannedSide, by delta: Int) {
        guard var counts = session.trackCounts, let i = session.sides.firstIndex(of: side), counts.count == session.sides.count,
              counts.count > 1 else { return }
        let j = i + 1 < counts.count ? i + 1 : i - 1
        guard counts[i] + delta >= 1, counts[j] - delta >= 1 else { return }
        counts[i] += delta
        counts[j] -= delta
        session.trackCounts = counts
        resuggest(side)
        resuggest(session.sides[j])
    }

    /// "Keep run-out groove" changed: sides whose end the owner hasn't moved follow it.
    func keepRunoutChanged() {
        let keep = keepRunout
        for side in session.sides {
            guard let a = session.take(for: side.id)?.analysis, var edit = session.edits?[side.id], !edit.endMoved else { continue }
            let end = a.end(keepRunout: keep)
            if end > (edit.boundaries.last ?? edit.start) + SideEdit.minimumSpacing {
                edit.end = end
                session.edits?[side.id] = edit
            }
        }
        scheduleSave()
    }

    func audioURL(for side: PlannedSide) -> URL? {
        session.take(for: side.id).map { store.url($0.audioFile, in: session) }
    }

    // MARK: Export

    enum ExportState: Equatable {
        case idle
        case running(ExportProgress)
        case done(ExportRecord)
        case failed(String)
    }

    private(set) var exportState: ExportState = .idle
    /// Told about every finished export (write-back to Discogs, Apple Music).
    @ObservationIgnored var onExported: ((RecordingSession, ExportRecord) -> Void)?
    @ObservationIgnored private var exportTask: Task<Void, Never>?

    var isExporting: Bool {
        if case .running = exportState { return true }
        return false
    }

    static func exportOptions() -> ExportOptions {
        let d = UserDefaults.standard
        let folder = d.string(forKey: SettingsKey.outputFolderPath) ?? SettingsDefault.outputFolder.path
        return ExportOptions(outputFolder: URL(fileURLWithPath: folder, isDirectory: true),
                             makeMaster: d.bool(forKey: SettingsKey.makeLosslessMaster),
                             loudnessTarget: d.double(forKey: SettingsKey.loudnessTargetLUFS),
                             truePeakCeiling: SettingsDefault.truePeakCeiling,
                             writeCueSheet: d.bool(forKey: SettingsKey.writeCueSheet))
    }

    func exportPlan(release: DiscogsRelease?) throws -> ExportPlan {
        try ExportPlan.make(session: session, release: release, takeURL: { self.store.url($0.audioFile, in: self.session) })
    }

    func startExport(tools: FFmpegTools, release: DiscogsRelease?, images: ImageCache) {
        guard !isExporting else { return }
        saveTask?.cancel()
        saveNow()
        let plan: ExportPlan
        do {
            plan = try exportPlan(release: release)
        } catch {
            exportState = .failed(error.localizedDescription)
            return
        }
        let session = self.session
        let options = Self.exportOptions()
        exportState = .running(ExportProgress(step: .assembling, fraction: 0))
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Exporting an album")
        exportTask = Task { [weak self] in
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var cover: Data?
            if let url = plan.coverURL { cover = try? await images.data(for: url) }
            do {
                let record = try await Exporter(tools: tools).export(plan, session: session, cover: cover, options: options) { p in
                    Task { @MainActor in
                        guard let self, self.isExporting else { return }
                        self.exportState = .running(p)
                    }
                }
                guard let self else { return }
                self.session.exports = (self.session.exports ?? []) + [record]
                self.saveNow()
                self.exportState = .done(record)
                self.onExported?(self.session, record)
            } catch is CancellationError {
                self?.exportState = .idle
            } catch {
                self?.exportState = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
        exportState = .idle
    }

    func resetExport() {
        if !isExporting { exportState = .idle }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        do {
            try store.save(session)
        } catch {
            message = String(localized: "Couldn't save the session: \(error.localizedDescription)")
        }
    }
}
