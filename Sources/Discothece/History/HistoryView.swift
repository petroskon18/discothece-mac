import AppKit
import DiscotheceCore
import SwiftUI

/// Albums exported so far, with their files, Discogs status and re-export actions (brief §6.8).
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SettingsKey.keepRawTakesDays) private var keepDays = SettingsDefault.keepRawTakesDays
    @State private var sessions: [RecordingSession] = []
    /// Bytes of raw takes still on disk, per instance id.
    @State private var takeBytes: [Int: Int64] = [:]
    @State private var confirmCleanup = false
    @State private var cleanupError: String?

    var body: some View {
        Group {
            if sessions.isEmpty {
                EmptyStateView(title: "No albums yet",
                               message: "Albums you export are listed here, with their files and Discogs status.",
                               systemImage: "clock")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Exported")
                            .font(Theme.serif(30))
                            .foregroundStyle(Theme.ink)
                            .accessibilityAddTraits(.isHeader)
                        notices
                        ForEach(sessions) { session in
                            HistoryRow(session: session, takeBytes: takeBytes[session.instanceId] ?? 0,
                                       keepDays: keepDays, onRemoveTakes: { remove([session]) })
                            Divider().overlay(Theme.rule)
                        }
                    }
                    .padding(36)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Theme.paper)
        .task(id: app.historyVersion) { reload() }
        .onAppear { reload() }
        .onChange(of: keepDays) { reload() }
        .alert("Couldn't move the recordings to the Trash", isPresented: Binding(
            get: { cleanupError != nil }, set: { if !$0 { cleanupError = nil } })) {
            Button("OK") { cleanupError = nil }
        } message: {
            Text(cleanupError ?? "")
        }
    }

    private func reload() {
        let store = SessionStore()
        sessions = store.all()
            .filter { !($0.exports ?? []).isEmpty }
            .sorted { ($0.exports?.last?.exportedAt ?? .distantPast) > ($1.exports?.last?.exportedAt ?? .distantPast) }
        takeBytes = Dictionary(uniqueKeysWithValues: sessions.map { ($0.instanceId, store.rawTakeBytes(of: $0)) })
    }

    private var due: [RecordingSession] {
        sessions.filter { TakeCleanup.isDue($0, keepDays: keepDays) && (takeBytes[$0.instanceId] ?? 0) > 0 }
    }

    private func remove(_ targets: [RecordingSession]) {
        let store = SessionStore()
        for var session in targets {
            do {
                try store.removeRawTakes(of: &session)
            } catch {
                cleanupError = error.localizedDescription
                break
            }
        }
        reload()
    }

    @ViewBuilder
    private var notices: some View {
        let due = due
        if !due.isEmpty {
            let bytes = due.reduce(Int64(0)) { $0 + (takeBytes[$1.instanceId] ?? 0) }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(due.count == 1
                         ? String(localized: "The raw recordings of 1 album exported over \(keepDays) days ago take \(byteText(bytes)).")
                         : String(localized: "The raw recordings of \(due.count) albums exported over \(keepDays) days ago take \(byteText(bytes))."))
                        .foregroundStyle(Theme.ink)
                    Text("The album files stay. Without the recordings you can't move track marks any more, but you can still regenerate the iPod copy from the master.")
                        .font(.callout).foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                Button("Move to Trash…") { confirmCleanup = true }
            }
            .padding(12)
            .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
            .confirmationDialog(due.count == 1 ? String(localized: "Move the raw recordings of “\(due[0].title)” to the Trash?")
                                               : String(localized: "Move the raw recordings of \(due.count) albums to the Trash?"),
                                isPresented: $confirmCleanup, titleVisibility: .visible) {
                Button("Move to Trash") { remove(due) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(due.map(\.title).joined(separator: ", "))
            }
        }
        if let notice = app.writeBackNotice {
            HStack {
                Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(Theme.accentText)
                Spacer()
                Button("OK") { app.writeBackNotice = nil }
            }
        }
        let waiting = app.pendingWriteBacks
        if !waiting.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(waiting.count == 1 ? String(localized: "1 date is waiting to be written to Discogs.")
                                            : String(localized: "\(waiting.count) dates are waiting to be written to Discogs."))
                        .foregroundStyle(Theme.ink)
                    if let error = waiting.compactMap(\.lastError).first {
                        Text(error).font(.callout).foregroundStyle(Theme.inkSoft)
                    }
                }
                Spacer()
                Button("Try again") { Task { await app.processWriteBacks(force: true) } }
            }
            .padding(12)
            .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private struct HistoryRow: View {
    @Environment(AppModel.self) private var app
    let session: RecordingSession
    let takeBytes: Int64
    let keepDays: Int
    let onRemoveTakes: () -> Void
    @State private var confirmRemove = false

    private var last: ExportRecord? { session.exports?.last }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            CoverImage(url: session.coverURL, cornerRadius: 2)
                .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.title).font(Theme.serif(19, weight: 600)).foregroundStyle(Theme.ink)
                Text(session.artist).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
                if let last {
                    Text("Exported \(last.exportedAt.formatted(date: .abbreviated, time: .shortened)) · \(last.chapters.count) chapters · \(clock(last.duration))")
                        .font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
                    files(last)
                    takes(last)
                }
                discogs
                music
                regenerate
                actions
            }
            Spacer(minLength: 0)
        }
    }

    private func files(_ record: ExportRecord) -> some View {
        let fm = FileManager.default
        let items: [(URL, String)] = [(record.ipod, String(localized: "iPod copy"))]
            + (record.master.map { [($0, String(localized: "lossless master"))] } ?? [])
            + (record.cue.map { [($0, String(localized: "Rockbox cue sheet"))] } ?? [])
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(items, id: \.0) { url, kind in
                let present = fm.fileExists(atPath: url.path)
                Label {
                    Text("\(url.lastPathComponent) — \(kind)\(present ? "" : String(localized: " (missing)"))")
                } icon: {
                    Image(systemName: present ? "doc" : "questionmark.folder")
                }
                .font(.system(size: 12))
                .foregroundStyle(present ? Theme.ink : Theme.accentText)
            }
        }
    }

    @ViewBuilder
    private func takes(_ record: ExportRecord) -> some View {
        if takeBytes > 0 {
            let until = record.exportedAt.addingTimeInterval(Double(keepDays) * 86_400)
            Label(until > Date()
                  ? String(localized: "Raw recordings: \(byteText(takeBytes)), kept until \(until.formatted(date: .abbreviated, time: .omitted))")
                  : String(localized: "Raw recordings: \(byteText(takeBytes)), past the \(keepDays) days you keep them"),
                  systemImage: "waveform")
                .font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
        } else if let removed = session.rawTakesRemovedAt {
            Label("Raw recordings moved to the Trash on \(removed.formatted(date: .abbreviated, time: .omitted))",
                  systemImage: "trash")
                .font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
        }
    }

    @ViewBuilder
    private var discogs: some View {
        switch app.discogsStatus(instanceId: session.instanceId) {
        case let .written(value):
            Label("Digitized \(value) on Discogs", systemImage: "checkmark.seal")
                .font(.system(size: 12)).foregroundStyle(Theme.ink)
        case let .waiting(job):
            Label(job.lastError.map { String(localized: "Discogs date waiting: \($0)") }
                  ?? String(localized: "Writing \(job.value) to Discogs…"), systemImage: "clock.arrow.circlepath")
                .font(.system(size: 12)).foregroundStyle(Theme.accentText)
        case .unknown:
            EmptyView()
        }
    }

    @ViewBuilder
    private var music: some View {
        switch app.musicImports[session.instanceId] {
        case .adding:
            Label("Adding to Apple Music…", systemImage: "music.note").font(.system(size: 12))
        case let .added(name):
            Label("In Apple Music as “\(name)”. Sync your iPod in Finder; it appears under Audiobooks.", systemImage: "music.note")
                .font(.system(size: 12)).foregroundStyle(Theme.ink)
        case .copiedToAutoAdd:
            Label("Handed to Apple Music's “Automatically Add” folder. Sync your iPod in Finder; it appears under Audiobooks.",
                  systemImage: "music.note")
                .font(.system(size: 12)).foregroundStyle(Theme.ink)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Theme.accentText)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var regenerate: some View {
        if let progress = app.regenerating[session.instanceId] {
            HStack(spacing: 8) {
                ProgressView(value: progress.fraction).frame(width: 140).tint(Theme.accent)
                Text(progress.step.label).font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
            }
        } else if let result = app.regenerateResults[session.instanceId] {
            Text(result).font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
        }
    }

    private var actions: some View {
        let master = last?.master.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let ipod = last.flatMap { FileManager.default.fileExists(atPath: $0.ipod.path) ? $0.ipod : nil }
        let takesKept = SessionStore().hasRawTakes(session)
        return HStack(spacing: 8) {
            if let folder = last?.folder {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([ipod ?? folder])
                }
            }
            Button("Edit and export again") { app.openSession(session) }
                .disabled(!takesKept)
                .help(takesKept ? String(localized: "Open the track marks; export again from there.")
                                : String(localized: "The raw recordings have been cleaned up; regenerate from the master instead."))
            if master != nil {
                Button("Regenerate iPod copy") { app.regenerateIPodCopy(session) }
                    .disabled(app.regenerating[session.instanceId] != nil)
                    .help("Make the .m4b again from the lossless master, with the current loudness setting.")
            }
            if let ipod {
                Button("Add to Apple Music") { app.addToAppleMusic(ipod, instanceId: session.instanceId) }
            }
            if takeBytes > 0 {
                Button("Remove raw recordings…") { confirmRemove = true }
                    .help("Move this album's raw side recordings to the Trash.")
            }
        }
        .confirmationDialog("Move the raw recordings of “\(session.title)” to the Trash?",
                            isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Move to Trash") { onRemoveTakes() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(master != nil
                 ? String(localized: "Frees \(byteText(takeBytes)). The album files stay, and you can still regenerate the iPod copy from the master; you can't move track marks any more.")
                 : String(localized: "Frees \(byteText(takeBytes)). There's no lossless master for this album, so without the recordings it can't be exported again."))
        }
        .controlSize(.small)
        .padding(.top, 2)
    }
}
