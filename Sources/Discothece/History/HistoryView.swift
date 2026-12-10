import AppKit
import DiscotheceCore
import SwiftUI

/// Albums exported so far, with their files, Discogs status and re-export actions (brief §6.8).
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [RecordingSession] = []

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
                            HistoryRow(session: session)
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
    }

    private func reload() {
        sessions = SessionStore().all()
            .filter { !($0.exports ?? []).isEmpty }
            .sorted { ($0.exports?.last?.exportedAt ?? .distantPast) > ($1.exports?.last?.exportedAt ?? .distantPast) }
    }

    @ViewBuilder
    private var notices: some View {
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

private struct HistoryRow: View {
    @Environment(AppModel.self) private var app
    let session: RecordingSession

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
        let takesKept = session.takes.allSatisfy { FileManager.default.fileExists(atPath: SessionStore().url($0.audioFile, in: session).path) }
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
        }
        .controlSize(.small)
        .padding(.top, 2)
    }
}
