import AppKit
import DiscotheceCore
import SwiftUI

/// Confirms what will be written, runs the export with progress, then shows the result and the
/// iPod check the owner does by hand (brief §9, Milestone 5 gate).
struct ExportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let recording: RecordingModel
    @State private var release: DiscogsRelease?
    @State private var plan: ExportPlan?
    @State private var planError: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title)
                .font(Theme.serif(24))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            switch recording.exportState {
            case .idle: summary
            case let .running(progress): running(progress)
            case let .done(record): done(record)
            case let .failed(message): failed(message)
            }
        }
        .padding(28)
        .frame(width: 560)
        .interactiveDismissDisabled(recording.isExporting)
        .task {
            release = await app.library.store.cachedRelease(id: recording.session.releaseId)
            do {
                plan = try recording.exportPlan(release: release)
            } catch {
                planError = error.localizedDescription
            }
            loaded = true
        }
    }

    private var title: String {
        switch recording.exportState {
        case .done: String(localized: "Exported")
        case .failed: String(localized: "Export didn't finish")
        default: String(localized: "Export \(recording.session.title)")
        }
    }

    private var tools: FFmpegTools? {
        if case let .found(t) = app.tools { return t }
        return nil
    }

    // MARK: Before

    @ViewBuilder
    private var summary: some View {
        let options = RecordingModel.exportOptions()
        if let plan {
            let name = Exporter.albumName(baseName: plan.baseName, instanceId: recording.session.instanceId,
                                          in: options.outputFolder)
            VStack(alignment: .leading, spacing: 10) {
                fileRow(name: name + ".m4b",
                        detail: String(localized: "iPod copy · AAC 256 kbps · about \(megabytes(256_000 / 8 * plan.duration))"))
                if options.makeMaster {
                    fileRow(name: name + ".m4a",
                            detail: String(localized: "Lossless master · ALAC \(rateText(plan.sampleRate)) · about \(megabytes(plan.sampleRate * 2 * 3 * 0.75 * plan.duration))"))
                }
                fileRow(name: "cover.jpg, session.json", detail: String(localized: "Artwork, and everything a re-export needs"))
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Folder").foregroundStyle(Theme.inkSoft)
                    Text((options.outputFolder.appendingPathComponent(name).path as NSString).abbreviatingWithTildeInPath)
                        .font(Theme.mono(12)).lineLimit(1).truncationMode(.middle)
                }
                GridRow {
                    Text("Length").foregroundStyle(Theme.inkSoft)
                    Text("\(clock(plan.duration)) · \(plan.chapters.count) chapters · \(plan.segments.count) sides")
                        .font(Theme.mono(12))
                }
            }
            notes(plan: plan, options: options, folder: options.outputFolder.appendingPathComponent(name), name: name)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Export") {
                    if let tools { recording.startExport(tools: tools, release: release, images: app.library.images) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(tools?.isUsable != true)
            }
        } else if let planError {
            Label(planError, systemImage: "exclamationmark.circle").foregroundStyle(Theme.accentText)
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        } else if loaded == false {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private func notes(plan: ExportPlan, options: ExportOptions, folder: URL, name: String) -> some View {
        let items: [String] = [
            !options.makeMaster && Self.exists(folder, name, "m4a")
                ? String(localized: "The lossless master from an earlier export stays in the folder, but it won't have these track marks. Turn on “Lossless master” in Settings to replace it.") : nil,
            !options.writeCueSheet && Self.exists(folder, name, "cue")
                ? String(localized: "The cue sheet from an earlier export will be moved to the Trash.") : nil,
            tools == nil ? String(localized: "FFmpeg wasn't found: see Settings → FFmpeg.") : nil,
            tools.map { $0.isUsable } == false ? String(localized: "This FFmpeg is missing ffprobe, ALAC or the loudness filters.") : nil,
            tools.map { !$0.hasAudioToolboxAAC } == true
                ? String(localized: "Apple's AAC encoder isn't in this FFmpeg; using FFmpeg's own with noise substitution off, which the iPod needs.") : nil,
            plan.coverURL == nil ? String(localized: "Discogs has no cover for this release; the files will have no artwork.") : nil,
            plan.isTooLongForIPod ? String(localized: "Over 12 hours: the iPod mis-seeks in audiobooks this long. Consider exporting disc by disc.") : nil,
            release == nil ? String(localized: "Release details aren't cached, so genre and styles will be missing. Open the release once to fetch them.") : nil,
        ].compactMap { $0 }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.self) { Label($0, systemImage: "exclamationmark.circle") }
            }
            .font(.callout)
            .foregroundStyle(Theme.accentText)
        }
    }

    private static func exists(_ folder: URL, _ name: String, _ ext: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + "." + ext).path)
    }

    private func fileRow(name: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
        }
    }

    // MARK: During

    private func running(_ progress: ExportProgress) -> some View {
        let steps = ExportStep.allCases.filter { $0 != .master || RecordingModel.exportOptions().makeMaster }
        let current = steps.firstIndex(of: progress.step) ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.element) { i, step in
                    HStack(spacing: 8) {
                        Image(systemName: i < current ? "checkmark.circle.fill" : i == current ? "circle.dotted" : "circle")
                            .foregroundStyle(i < current ? Theme.brass : i == current ? Theme.accent : Theme.inkSoft.opacity(0.5))
                        Text(step.label).foregroundStyle(i <= current ? Theme.ink : Theme.inkSoft)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(step.label)
                    .accessibilityValue(i < current ? Text("Done") : i == current ? Text("In progress") : Text("Waiting"))
                }
            }
            ProgressView(value: (Double(current) + progress.fraction) / Double(steps.count))
                .tint(Theme.accent)
                .accessibilityLabel("Export progress")
            HStack {
                Text("You can keep using the app; the Mac won't sleep until this is done.")
                    .font(.callout).foregroundStyle(Theme.inkSoft)
                Spacer()
                Button("Stop") { recording.cancelExport() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: After

    private func done(_ record: ExportRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label(record.ipod.lastPathComponent, systemImage: "checkmark.circle.fill")
                if let master = record.master {
                    Label(master.lastPathComponent, systemImage: "checkmark.circle.fill")
                }
                if let cue = record.cue {
                    Label("\(cue.lastPathComponent) (for Rockbox, untested)", systemImage: "checkmark.circle.fill")
                }
                ForEach(record.movedToTrash ?? [], id: \.self) { file in
                    Label("\(file.lastPathComponent) from an earlier export, moved to the Trash", systemImage: "trash")
                        .foregroundStyle(Theme.inkSoft)
                }
            }
            .foregroundStyle(Theme.ink)
            Text("\(record.chapters.count) chapters, \(clock(record.duration)). iPod copy gain \(signed(record.gainDB)) dB (measured \(String(format: "%.1f", record.measuredLUFS)) LUFS). Chapters, tags and artwork checked.")
                .font(.callout).foregroundStyle(Theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)

            afterExport

            VStack(alignment: .leading, spacing: 6) {
                Text("Try it on the iPod").font(Theme.serif(17, weight: 600)).foregroundStyle(Theme.ink)
                Text(app.musicImports[recording.session.instanceId] == nil
                     ? "Drag the .m4b into Apple Music, then sync the iPod in Finder. It appears under Audiobooks. Check:"
                     : "Sync the iPod in Finder. The album appears under Audiobooks. Check:")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(checklist, id: \.self) { Label($0, systemImage: "square") }
                }
                .padding(.leading, 4)
            }
            .font(.callout)
            .foregroundStyle(Theme.ink)

            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([record.ipod]) }
                Spacer()
                Button("Done") { recording.resetExport(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Discogs write-back and Apple Music, which run on their own after the files are saved.
    private var afterExport: some View {
        let id = recording.session.instanceId
        return VStack(alignment: .leading, spacing: 4) {
            switch app.discogsStatus(instanceId: id) {
            case let .written(value):
                Label("Discogs: Digitized set to \(value)", systemImage: "checkmark.seal")
            case let .waiting(job):
                Label(job.lastError.map { String(localized: "Discogs: not written yet. \($0) It'll be tried again automatically.") }
                      ?? String(localized: "Discogs: writing \(job.value)…"), systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(job.lastError == nil ? Theme.ink : Theme.accentText)
            case .unknown:
                EmptyView()
            }
            switch app.musicImports[id] {
            case .adding: Label("Apple Music: adding…", systemImage: "music.note")
            case let .added(name): Label("Apple Music: added as “\(name)”", systemImage: "music.note")
            case .copiedToAutoAdd: Label("Apple Music: handed to the “Automatically Add” folder", systemImage: "music.note")
            case let .failed(message): Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Theme.accentText)
            case nil: EmptyView()
            }
        }
        .font(.callout)
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var checklist: [String] {
        [String(localized: "the chapters are listed, in the right order"),
         String(localized: "the cover shows"),
         String(localized: "each side starts with its needle drop"),
         String(localized: "there's no flipping or disc-change noise between sides")]
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(message).foregroundStyle(Theme.accentText).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Text("Nothing was replaced: files from an earlier export are as they were.")
                .font(.callout).foregroundStyle(Theme.inkSoft)
            HStack {
                Button("Close") { recording.resetExport(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Try again") { recording.resetExport() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Formatting

    private func megabytes(_ bytes: Double) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", bytes / 1_000_000_000) : String(format: "%.0f MB", bytes / 1_000_000)
    }

    private func signed(_ x: Double) -> String {
        (x >= 0 ? "+" : "−") + String(format: "%.1f", abs(x))
    }
}
