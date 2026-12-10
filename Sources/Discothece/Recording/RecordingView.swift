import DiscotheceCore
import SwiftUI

/// The turntable screen: one side at a time, level check, record, review the trim, next side.
struct RecordingView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let recording = app.recording {
                SessionView(recording: recording)
            } else {
                SavedSessionsView()
            }
        }
        .navigationTitle("Recording")
    }
}

// MARK: - No session open

private struct SavedSessionsView: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [RecordingSession] = []

    var body: some View {
        VStack(spacing: 18) {
            EmptyStateView(title: "Nothing on the turntable",
                           message: "Choose a record in your library and press Start recording.",
                           systemImage: "record.circle")
            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Unfinished sessions")
                        .font(Theme.serif(17, weight: 600))
                        .foregroundStyle(Theme.ink)
                    ForEach(sessions) { session in
                        HStack(spacing: 12) {
                            CoverImage(url: session.coverURL, cornerRadius: 2, shadow: false)
                                .frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.title).font(.system(size: 13, weight: .semibold))
                                Text("\(session.artist) · \(session.sides.filter(session.isRecorded).count) of \(session.sides.count) sides recorded")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.inkSoft)
                            }
                            Spacer()
                            Button("Resume") { app.openSession(session) }
                        }
                    }
                }
                .frame(maxWidth: 460)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { sessions = SessionStore().all() }
    }
}

// MARK: - Session

private struct SessionView: View {
    @Environment(AppModel.self) private var app
    let recording: RecordingModel
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                SideStrip(recording: recording)
                if let message = recording.message {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.accentText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                switch recording.phase {
                case .ready: ReadyPanel(recording: recording)
                case .recording: RecordingPanel(recording: recording)
                case .analyzing:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Finding the needle drop and the run-out groove…").foregroundStyle(Theme.inkSoft)
                    }
                case let .review(take): ReviewPanel(recording: recording, take: take)
                case .finished: FinishedPanel(recording: recording)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Close session") { app.closeSession() }
                    Button("Delete session and its takes…", role: .destructive) { confirmDelete = true }
                } label: {
                    Label("Session", systemImage: "ellipsis.circle")
                }
                .disabled(recording.isBusy)
            }
        }
        .confirmationDialog("Delete this session?", isPresented: $confirmDelete) {
            Button("Delete session and takes", role: .destructive) { app.deleteSession() }
        } message: {
            Text("The recorded sides of “\(recording.session.title)” are deleted from this Mac. This can't be undone. Your Discogs collection isn't touched.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            CoverImage(url: recording.session.coverURL)
                .frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(recording.session.title)
                    .font(Theme.serif(28))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(recording.session.artist)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                if let device = app.selectedDevice {
                    Text(formatLine(device))
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.inkSoft)
                }
            }
        }
    }

    private func formatLine(_ device: AudioInputDevice) -> String {
        // Before the first take the device may sit at another rate; recording switches it to 96 kHz.
        let rate = recording.sampleRate > 0 ? recording.sampleRate : (device.supports96k ? 96_000 : device.nominalSampleRate)
        let note = rate == 96_000 ? "" : String(localized: " (this input can't do 96 kHz)")
        return "\(device.name) · \(rateText(rate)) · 24-bit\(note)"
    }
}

func rateText(_ rate: Double) -> String {
    rate.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(rate / 1000)) kHz" : String(format: "%.1f kHz", rate / 1000)
}

/// The sides in play order, ticked off as they're recorded.
private struct SideStrip: View {
    let recording: RecordingModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(recording.session.sides) { side in
                let done = recording.session.isRecorded(side)
                let current = recording.side?.id == side.id && recording.phase != .finished
                HStack(spacing: 5) {
                    Image(systemName: done ? "checkmark.seal.fill" : current ? "record.circle" : "circle")
                        .foregroundStyle(done ? Theme.brass : current ? Theme.accent : Theme.inkSoft)
                    Text(side.disc > 1 || recording.session.sides.contains { $0.disc > 1 } ? "\(side.disc)\(side.letter)" : side.letter)
                        .font(Theme.mono(12, medium: true))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(current ? Theme.paperRaised : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.rule))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(side.label), \(done ? String(localized: "recorded") : current ? String(localized: "current") : String(localized: "to do"))")
            }
        }
    }
}

// MARK: - Ready

private struct ReadyPanel: View {
    @Environment(AppModel.self) private var app
    let recording: RecordingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let side = recording.side {
                Text("Put on \(side.label)")
                    .font(Theme.serif(34))
                    .foregroundStyle(Theme.ink)
                if !side.tracks.isEmpty {
                    Text(side.tracks.map(\.title).joined(separator: " · "))
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(2)
                }
            }
            Text("Check the level with the loudest part of the record if you can: peaks around −6 dBFS. Then press Record side and lower the needle. The silence before the needle drop is trimmed later; the drop itself is kept.")
                .foregroundStyle(Theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            LevelMeterView(left: app.monitor.left, right: app.monitor.right) { app.monitor.resetClip() }
                .frame(maxWidth: 560)
            HStack(spacing: 12) {
                Button {
                    Task { await app.recordSide() }
                } label: {
                    Label("Record side", systemImage: "record.circle.fill")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(app.selectedDevice == nil)
                if app.selectedDevice == nil {
                    Text("Choose an audio input in Settings first.").foregroundStyle(Theme.accentText)
                }
            }
        }
        .task {
            await app.startListening()
        }
    }
}

// MARK: - Recording

private struct RecordingPanel: View {
    let recording: RecordingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text("Recording \(recording.side?.label ?? "")")
                        .font(Theme.serif(26))
                        .foregroundStyle(Theme.ink)
                }
                Spacer()
                Text(clock(recording.elapsed))
                    .font(Theme.mono(26, medium: true))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .accessibilityLabel("Elapsed \(clock(recording.elapsed))")
            }
            if let seconds = recording.countdown {
                HStack(spacing: 12) {
                    Image(systemName: "stop.circle")
                    Text("Run-out groove reached. Stopping in \(seconds) s.")
                    Spacer()
                    Button("Keep recording") { recording.cancelAutoStop() }
                }
                .padding(12)
                .background(Theme.brass.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityElement(children: .contain)
            }
            LiveWaveform(peaks: recording.livePeaks)
                .frame(height: 120)
            LevelMeterView(left: recording.left, right: recording.right)
                .frame(maxWidth: 560)
            if recording.clippedThisTake {
                Label("This take clipped. When the side is done, consider recording it again with the gain lower.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            HStack(spacing: 12) {
                Button {
                    Task { await recording.stop() }
                } label: {
                    Label("Stop side", systemImage: "stop.fill").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                Button("Discard take", role: .destructive) { Task { await recording.discard() } }
                    .controlSize(.large)
            }
            Text("Stops by itself a few seconds into the run-out groove. Your Mac won't sleep while recording.")
                .font(.callout)
                .foregroundStyle(Theme.inkSoft)
        }
    }
}

/// The last 30 seconds of the take, scrolling from the right.
private struct LiveWaveform: View {
    let peaks: [Float]
    static let window = 3000

    var body: some View {
        Canvas { context, size in
            let shown = peaks.suffix(Self.window)
            let columns = Int(size.width)
            guard columns > 0 else { return }
            let perColumn = Double(Self.window) / Double(columns)
            let offset = Self.window - shown.count
            let mid = size.height / 2
            var path = Path()
            let base = shown.startIndex
            for x in 0..<columns {
                let lo = Int(Double(x) * perColumn) - offset
                let hi = Int(Double(x + 1) * perColumn) - offset
                guard hi > 0, lo < shown.count else { continue }
                var m: Float = 0
                for i in max(0, lo)..<min(shown.count, max(lo + 1, hi)) { m = max(m, shown[base + i]) }
                let h = CGFloat(waveScale(m)) * mid
                path.addRect(CGRect(x: CGFloat(x), y: mid - h, width: 1, height: max(1, 2 * h)))
            }
            context.fill(path, with: .color(Theme.ink.opacity(0.75)))
            context.fill(Path(CGRect(x: 0, y: mid, width: size.width, height: 0.5)), with: .color(Theme.rule))
        }
        .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}

/// Peak to bar height: a dB scale from −60 dBFS, so quiet passages and the groove stay visible.
func waveScale(_ peak: Float) -> Float {
    max(0, (LevelMath.dBFS(peak) + 60) / 60)
}

func clock(_ seconds: Double) -> String {
    let s = max(0, seconds)
    return String(format: "%d:%02d.%d", Int(s) / 60, Int(s) % 60, Int((s * 10).truncatingRemainder(dividingBy: 10)))
}

// MARK: - Review

private struct ReviewPanel: View {
    @Environment(AppModel.self) private var app
    let recording: RecordingModel
    let take: Take
    @State private var features: HopFeatures?

    var body: some View {
        let analysis = take.analysis
        let keep = recording.keepRunout
        VStack(alignment: .leading, spacing: 18) {
            Text("\(recording.side?.label ?? "") recorded")
                .font(Theme.serif(30))
                .foregroundStyle(Theme.ink)
            if let features {
                TakeOverview(features: features, analysis: analysis, keepRunout: keep)
                    .frame(height: 110)
            }
            if let a = analysis {
                VStack(alignment: .leading, spacing: 8) {
                    if let drop = a.needleDrop {
                        line("checkmark.circle", "Needle drop at \(clock(drop)), kept from \(clock(a.start)).")
                    } else {
                        line("exclamationmark.circle", "No clear needle drop found, so nothing was trimmed at the start. You can set the start in the editor.", warn: true)
                    }
                    if let runout = a.runoutStart {
                        let end = a.end(keepRunout: keep)
                        line("checkmark.circle", keep
                             ? "Run-out groove at \(clock(runout)). The side ends at \(clock(end)), keeping 2 s of it."
                             : "Run-out groove at \(clock(runout)). The side ends at \(clock(end)), before the first click.")
                    } else {
                        line("exclamationmark.circle", "No run-out groove found, so the side ends where the take stopped. You can set the end in the editor.", warn: true)
                    }
                    line("clock", "Side length \(clock(a.end(keepRunout: keep) - a.start)) · take \(clock(take.duration)) · \(rateText(take.sampleRate)), 24-bit")
                    line("waveform", String(format: String(localized: "Loudest peak %.1f dBFS"), a.peakDB))
                }
            }
            if take.clipped {
                Label("This take clipped. Recording the side again with the gain lower is recommended.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if take.interrupted {
                Label("The input went away during this take. It's kept, but you'll probably want to record the side again.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.accentText)
            }
            HStack(spacing: 12) {
                Button {
                    recording.next()
                } label: {
                    Text(recording.nextStepTitle()).padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                Button("Record this side again") {
                    if let side = recording.side { recording.recordAgain(side) }
                }
                .controlSize(.large)
                Button("Discard take", role: .destructive) { Task { await recording.discard() } }
                    .controlSize(.large)
            }
        }
        .task(id: take.id) { features = recording.features(of: take) }
    }

    private func line(_ symbol: String, _ text: String, warn: Bool = false) -> some View {
        Label(text, systemImage: symbol)
            .foregroundStyle(warn ? Theme.accentText : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The whole take, with what's kept in full colour and the trimmed parts faded.
struct TakeOverview: View {
    let features: HopFeatures
    let analysis: SideAnalysis?
    let keepRunout: Bool

    var body: some View {
        Canvas { context, size in
            let n = features.count
            guard n > 0 else { return }
            let columns = Int(size.width)
            let mid = size.height / 2
            let duration = features.duration
            let start = analysis?.start ?? 0
            let end = analysis?.end(keepRunout: keepRunout) ?? duration
            var kept = Path(), trimmed = Path()
            for x in 0..<columns {
                let lo = n * x / columns, hi = max(lo + 1, n * (x + 1) / columns)
                var m: Float = 0
                for i in lo..<min(n, hi) { m = max(m, features.peaks[i]) }
                let h = CGFloat(waveScale(m)) * mid
                let t = duration * Double(x) / Double(columns)
                let rect = CGRect(x: CGFloat(x), y: mid - h, width: 1, height: max(1, 2 * h))
                if t >= start && t <= end { kept.addRect(rect) } else { trimmed.addRect(rect) }
            }
            context.fill(trimmed, with: .color(Theme.inkSoft.opacity(0.35)))
            context.fill(kept, with: .color(Theme.ink.opacity(0.8)))
            func marker(_ t: Double, _ color: Color) {
                let x = CGFloat(t / duration) * size.width
                context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(color))
            }
            marker(start, Theme.accent)
            marker(end, Theme.accent)
            if let runout = analysis?.runoutStart { marker(runout, Theme.brass) }
        }
        .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}

// MARK: - Finished

private struct FinishedPanel: View {
    @Environment(AppModel.self) private var app
    let recording: RecordingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Every side is recorded")
                .font(Theme.serif(30))
                .foregroundStyle(Theme.ink)
            Text("Next comes the editor, where you check the track boundaries before export. It arrives in the next build; your takes are saved and wait here until then.")
                .foregroundStyle(Theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(recording.session.sides) { side in
                    HStack {
                        Text(side.label).foregroundStyle(Theme.ink)
                        Spacer()
                        if let take = recording.session.take(for: side.id), let a = take.analysis {
                            if take.clipped {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                    .accessibilityLabel("Clipped")
                            }
                            Text(clock(a.end(keepRunout: recording.keepRunout) - a.start))
                                .font(Theme.mono(12))
                                .foregroundStyle(Theme.inkSoft)
                        }
                        Button("Record again") { recording.recordAgain(side) }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 8)
                    Divider().overlay(Theme.rule)
                }
            }
            .frame(maxWidth: 520)
        }
    }
}
