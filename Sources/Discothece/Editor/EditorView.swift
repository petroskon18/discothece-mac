import DiscotheceCore
import SwiftUI

/// The waveform editor (brief §6.6): one lane per side in play order, with draggable markers for
/// the side's start, each track's start and the side's end, and the chapter list alongside.
struct EditorView: View {
    @Environment(AppModel.self) private var app
    let recording: RecordingModel
    @State private var player = PreviewPlayer()
    @State private var zoom: Double = 1
    @State private var showExport = false
    @AppStorage(SettingsKey.keepRunoutGroove) private var keepRunout = SettingsDefault.keepRunoutGroove

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            if recording.isPreparingEditor && recording.session.edits == nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking for the gaps between tracks…").foregroundStyle(Theme.inkSoft)
                }
            }
            ForEach(recording.session.sides) { side in
                if recording.edit(for: side) != nil, let features = recording.features[side.id] {
                    SideLane(recording: recording, side: side, features: features, player: player, zoom: $zoom)
                }
            }
        }
        .task { await recording.prepareEditor() }
        .onChange(of: keepRunout) { _, _ in recording.keepRunoutChanged() }
        .onDisappear { player.stop() }
        .sheet(isPresented: $showExport) {
            ExportSheet(recording: recording)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Check the track marks")
                    .font(Theme.serif(30))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                readiness
            }
            Text("Each line is where a chapter starts. Drag a mark to move it; click the waveform to listen from there. Select a mark and use ← → to nudge it (⇧ for a whole second), Space to hear 3 s either side, Delete to remove it, M to add one at the playhead.")
                .foregroundStyle(Theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Toggle("Keep run-out groove (2 s)", isOn: $keepRunout)
                    .toggleStyle(.checkbox)
                    .help("End each side about one click into the run-out groove instead of before it.")
                Spacer()
                HStack(spacing: 4) {
                    Button { zoom = max(1, zoom / 2) } label: { Image(systemName: "minus.magnifyingglass") }
                        .keyboardShortcut("-", modifiers: .command)
                        .help("Zoom out (⌘−)")
                        .disabled(zoom <= 1)
                    Button { zoom = 1 } label: { Text("Fit") }
                        .keyboardShortcut("0", modifiers: .command)
                        .help("Show whole sides (⌘0)")
                    Button { zoom = min(256, zoom * 2) } label: { Image(systemName: "plus.magnifyingglass") }
                        .keyboardShortcut("=", modifiers: .command)
                        .help("Zoom in (⌘+)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Zoom")
            }
        }
    }

    @ViewBuilder
    private var readiness: some View {
        let open = recording.session.sides.filter { !recording.session.issues(for: $0).isEmpty }
        if recording.session.isReadyForExport {
            HStack(spacing: 8) {
                DigitizedSeal(size: 15)
                Text("Ready for export").font(.system(size: 13, weight: .semibold))
                Button("Export…") { showExport = true }
                    .keyboardShortcut("e", modifiers: .command)
            }
        } else if !open.isEmpty, recording.session.edits != nil {
            Label(open.count == 1 ? String(localized: "1 side needs attention") : String(localized: "\(open.count) sides need attention"),
                  systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.accentText)
        }
    }
}

// MARK: - One side

private struct SideLane: View {
    let recording: RecordingModel
    let side: PlannedSide
    let features: HopFeatures
    let player: PreviewPlayer
    @Binding var zoom: Double
    @State private var viewStart: Double = 0
    @State private var selected: Int?
    @FocusState private var focused: Bool

    private var edit: SideEdit { recording.edit(for: side)! }
    private var analysis: SideAnalysis? { recording.take(for: side)?.analysis }
    private var duration: Double { features.duration }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            titleRow
            notes
            GeometryReader { geo in
                lane(width: geo.size.width)
            }
            .frame(height: 120)
            if zoom > 1 {
                GeometryReader { geo in overview(width: geo.size.width) }
                    .frame(height: 22)
            }
            ChapterList(recording: recording, side: side, player: player)
        }
        .padding(.bottom, 12)
    }

    // MARK: Header

    private var titleRow: some View {
        let tracks = max(1, recording.session.tracks(for: side).count)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(side.label)
                .font(Theme.serif(20, weight: 600))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(clock(edit.length)).font(Theme.mono(12)).foregroundStyle(Theme.inkSoft)
            Text(edit.chapterCount == tracks
                 ? String(localized: "\(edit.chapterCount) chapters")
                 : String(localized: "\(edit.chapterCount) chapters, \(tracks) on Discogs"))
                .font(.system(size: 12))
                .foregroundStyle(edit.chapterCount == tracks || edit.countOverride ? Theme.inkSoft : Theme.accentText)
            Spacer()
            if !recording.session.unassignedTracks.isEmpty, recording.session.sides.count > 1 {
                Stepper("Tracks on this side: \(recording.session.tracks(for: side).count)") {
                    recording.changeTrackCount(side, by: 1)
                } onDecrement: {
                    recording.changeTrackCount(side, by: -1)
                }
                .font(.system(size: 12))
            }
            Menu {
                Button("Add a track mark at the playhead") { addAtPlayhead() }
                if edit.chapterCount != tracks {
                    Toggle("Keep \(edit.chapterCount) chapters on this side", isOn: Binding(
                        get: { edit.countOverride },
                        set: { value in recording.edit(side) { $0.countOverride = value } }))
                }
                Divider()
                Button("Suggest marks again") { recording.resuggest(side) }
                Button("Record this side again") { recording.recordAgain(side) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("\(side.label) options")
        }
    }

    @ViewBuilder
    private var notes: some View {
        let low = edit.confidences.filter { $0 < BoundarySuggester.lowConfidence }.count
        let items: [String] = [
            analysis?.startNeedsReview == true ? String(localized: "No clear needle drop: check the start mark.") : nil,
            analysis?.endNeedsReview == true && !edit.endMoved ? String(localized: "No run-out groove found: check the end mark.") : nil,
            low > 0 ? (low == 1 ? String(localized: "1 track mark is a guess (shown dashed): give it a listen.")
                                : String(localized: "\(low) track marks are guesses (shown dashed): give them a listen.")) : nil,
            recording.take(for: side)?.clipped == true ? String(localized: "This take clipped.") : nil,
        ].compactMap { $0 }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items, id: \.self) { Label($0, systemImage: "exclamationmark.circle").foregroundStyle(Theme.accentText) }
            }
            .font(.callout)
        }
    }

    // MARK: Geometry

    private func visibleSpan(_ width: CGFloat) -> Double { duration / zoom }
    private func clampedStart(_ width: CGFloat) -> Double {
        min(max(0, viewStart), max(0, duration - visibleSpan(width)))
    }
    private func x(_ t: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((t - clampedStart(width)) / visibleSpan(width)) * width
    }
    private func time(_ x: CGFloat, _ width: CGFloat) -> Double {
        clampedStart(width) + Double(x / max(1, width)) * visibleSpan(width)
    }
    private var markers: [Double] { [edit.start] + edit.boundaries + [edit.end] }

    // MARK: Lane

    private func lane(width: CGFloat) -> some View {
        let playhead = player.sideId == side.id ? player.position : nil
        return Canvas { context, size in
            drawWave(context, size)
            drawMarkers(context, size)
            if let playhead {
                let px = x(playhead, size.width)
                context.fill(Path(CGRect(x: px - 0.5, y: 0, width: 1, height: size.height)), with: .color(.red))
            }
        }
        .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(focused ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .gesture(dragGesture(width: width))
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            zoom = min(256, max(1, zoom * value.magnification))
        })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            nudge(press.key == .leftArrow ? -1 : 1, shift: press.modifiers.contains(.shift))
        }
        .onKeyPress(.space) { playSelected() }
        .onKeyPress(.delete) { deleteSelected() }
        .onKeyPress(.deleteForward) { deleteSelected() }
        .onKeyPress(characters: CharacterSet(charactersIn: "mM")) { _ in addAtPlayhead(); return .handled }
        .accessibilityElement()
        .accessibilityLabel("\(side.label) waveform")
        .accessibilityValue(selected.map { markerName($0) + ", " + clock(markers[$0]) } ?? String(localized: "no mark selected"))
        .accessibilityAdjustableAction { direction in
            _ = nudge(direction == .increment ? 1 : -1, shift: false)
        }
    }

    private func drawWave(_ context: GraphicsContext, _ size: CGSize) {
        let n = features.count
        guard n > 0 else { return }
        let columns = Int(size.width)
        let mid = size.height / 2
        let t0 = clampedStart(size.width), span = visibleSpan(size.width)
        var kept = Path(), trimmed = Path()
        for col in 0..<columns {
            let a = t0 + span * Double(col) / Double(columns)
            let b = t0 + span * Double(col + 1) / Double(columns)
            let lo = features.hop(at: a), hi = max(lo + 1, features.hop(at: b))
            guard lo < n else { break }
            var m: Float = 0
            for i in lo..<min(n, hi) { m = max(m, features.peaks[i]) }
            let h = CGFloat(waveScale(m)) * (mid - 14)
            let rect = CGRect(x: CGFloat(col), y: mid - h, width: 1, height: max(1, 2 * h))
            if a >= edit.start && a <= edit.end { kept.addRect(rect) } else { trimmed.addRect(rect) }
        }
        context.fill(trimmed, with: .color(Theme.inkSoft.opacity(0.3)))
        context.fill(kept, with: .color(Theme.ink.opacity(0.75)))
    }

    private func drawMarkers(_ context: GraphicsContext, _ size: CGSize) {
        if let runout = analysis?.runoutStart {
            let rx = x(runout, size.width)
            var p = Path()
            p.move(to: CGPoint(x: rx, y: 0))
            p.addLine(to: CGPoint(x: rx, y: size.height))
            context.stroke(p, with: .color(Theme.brass), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        let points = markers
        for (i, t) in points.enumerated() {
            let mx = x(t, size.width)
            guard mx >= -40, mx <= size.width + 40 else { continue }
            let isEdge = i == 0 || i == points.count - 1
            let guess = !isEdge && edit.confidences[i - 1] < BoundarySuggester.lowConfidence
            let color: Color = isEdge ? Theme.accent : guess ? Theme.accentText : Theme.ink
            var line = Path()
            line.move(to: CGPoint(x: mx, y: 0))
            line.addLine(to: CGPoint(x: mx, y: size.height))
            context.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: selected == i ? 2.5 : 1.5, dash: guess ? [5, 3] : []))
            // Handle at the top.
            var handle = Path()
            handle.move(to: CGPoint(x: mx - 6, y: 0))
            handle.addLine(to: CGPoint(x: mx + 6, y: 0))
            handle.addLine(to: CGPoint(x: mx, y: 9))
            handle.closeSubpath()
            context.fill(handle, with: .color(color))
            if i < points.count - 1, i < edit.titles.count {
                // Label clipped to its own chapter so neighbours don't overprint.
                let room = x(points[i + 1], size.width) - mx - 9
                if room > 18 {
                    let label = context.resolve(Text(edit.titles[i]).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.ink))
                    var clipped = context
                    clipped.clip(to: Path(CGRect(x: mx + 4, y: size.height - 16, width: room, height: 16)))
                    clipped.draw(label, at: CGPoint(x: mx + 5, y: size.height - 8), anchor: .leading)
                }
            }
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                focused = true
                if dragging == nil {
                    // Grab the nearest mark within 8 points, or pan.
                    let hit = markers.enumerated()
                        .map { ($0.offset, abs(x($0.element, width) - value.startLocation.x)) }
                        .filter { $0.1 <= 8 }
                        .min { $0.1 < $1.1 }
                    dragging = hit.map { .marker($0.0) } ?? .pan(clampedStart(width))
                    if let hit { selected = hit.0 }
                }
                switch dragging {
                case let .marker(i):
                    let t = time(value.location.x, width)
                    recording.edit(side) { $0.move(marker: i, to: t, takeDuration: duration) }
                case let .pan(origin):
                    if zoom > 1 {
                        viewStart = origin - Double(value.translation.width / width) * visibleSpan(width)
                    }
                case nil:
                    break
                }
            }
            .onEnded { value in
                if case .pan = dragging, abs(value.translation.width) < 3, let url = recording.audioURL(for: side) {
                    selected = nil
                    player.play(sideId: side.id, url: url, from: time(value.location.x, width))
                }
                dragging = nil
            }
    }

    @State private var dragging: Drag?
    private enum Drag: Equatable { case marker(Int), pan(Double) }

    private func overview(width: CGFloat) -> some View {
        Canvas { context, size in
            let n = features.count
            guard n > 0 else { return }
            let columns = Int(size.width)
            var path = Path()
            for col in 0..<columns {
                let lo = n * col / columns, hi = max(lo + 1, n * (col + 1) / columns)
                var m: Float = 0
                for i in lo..<min(n, hi) { m = max(m, features.peaks[i]) }
                let h = CGFloat(waveScale(m)) * size.height / 2
                path.addRect(CGRect(x: CGFloat(col), y: size.height / 2 - h, width: 1, height: max(0.5, 2 * h)))
            }
            context.fill(path, with: .color(Theme.inkSoft.opacity(0.6)))
            let a = CGFloat(clampedStart(size.width) / duration) * size.width
            let w = CGFloat(1 / zoom) * size.width
            context.stroke(Path(CGRect(x: a, y: 0.5, width: w, height: size.height - 1)), with: .color(Theme.accent), lineWidth: 1.5)
        }
        .background(Theme.paperRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            let centre = Double(value.location.x / max(1, width)) * duration
            viewStart = centre - duration / zoom / 2
        })
        .accessibilityHidden(true)
    }

    // MARK: Keyboard

    private func nudge(_ direction: Int, shift: Bool) -> KeyPress.Result {
        guard let i = selected else { return .ignored }
        let step = shift ? 1.0 : 0.1
        let t = markers[i] + Double(direction) * step
        recording.edit(side) { $0.move(marker: i, to: t, takeDuration: duration) }
        return .handled
    }

    private func playSelected() -> KeyPress.Result {
        guard let url = recording.audioURL(for: side) else { return .ignored }
        if player.isPlaying {
            player.stop()
        } else if let i = selected {
            player.playAround(sideId: side.id, url: url, marker: markers[i])
        } else {
            player.play(sideId: side.id, url: url, from: player.sideId == side.id ? player.position : edit.start)
        }
        return .handled
    }

    private func deleteSelected() -> KeyPress.Result {
        guard let i = selected, i > 0, i < markers.count - 1 else { return .ignored }
        recording.edit(side) { $0.removeBoundary(i - 1) }
        selected = nil
        return .handled
    }

    private func addAtPlayhead() {
        let t = player.sideId == side.id ? player.position : (edit.start + edit.end) / 2
        recording.edit(side) { $0.addBoundary(at: t) }
    }

    private func markerName(_ i: Int) -> String {
        if i == 0 { return String(localized: "side start") }
        if i == markers.count - 1 { return String(localized: "side end") }
        return String(localized: "start of \(edit.titles[safe: i] ?? "")")
    }
}

// MARK: - Chapter list

private struct ChapterList: View {
    let recording: RecordingModel
    let side: PlannedSide
    let player: PreviewPlayer

    var body: some View {
        let edit = recording.edit(for: side)!
        VStack(spacing: 0) {
            ForEach(Array(edit.chapters.enumerated()), id: \.offset) { i, chapter in
                HStack(spacing: 12) {
                    Button {
                        if let url = recording.audioURL(for: side) {
                            player.play(sideId: side.id, url: url, from: chapter.start)
                        }
                    } label: {
                        Image(systemName: "play.fill").font(.system(size: 10))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Play chapter \(i + 1)")
                    TextField("Chapter title", text: Binding(
                        get: { recording.edit(for: side)?.titles[safe: i] ?? "" },
                        set: { value in recording.edit(side) { if $0.titles.indices.contains(i) { $0.titles[i] = value } } }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if i > 0, edit.confidences[i - 1] < BoundarySuggester.lowConfidence {
                        Text("guess").font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.accentText.opacity(0.18), in: Capsule())
                            .foregroundStyle(Theme.accentText)
                    }
                    Text(clock(chapter.start - edit.start))
                        .font(Theme.mono(12)).foregroundStyle(Theme.inkSoft)
                        .frame(width: 64, alignment: .trailing)
                    Text(clock(chapter.end - chapter.start))
                        .font(Theme.mono(12)).foregroundStyle(Theme.inkSoft)
                        .frame(width: 64, alignment: .trailing)
                }
                .padding(.vertical, 5)
                Divider().overlay(Theme.rule)
            }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
