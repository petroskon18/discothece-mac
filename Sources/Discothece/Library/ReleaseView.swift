import DiscotheceCore
import SwiftUI

/// One record: cover with the record sliding out of its sleeve, details, and the tracklist
/// grouped by disc and side, the way it will be recorded.
struct ReleaseView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: LibraryEntry

    @State private var release: DiscogsRelease?
    @State private var loadError: String?
    @State private var recordOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                top
                tracklist
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(entry.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await app.startRecording(entry) }
                } label: {
                    Label(entry.isDigitized ? "Re-record" : "Start recording", systemImage: "record.circle")
                }
                .disabled(app.recording?.isBusy == true)
                .help(app.recording?.isBusy == true ? "Another side is being recorded." : "Record this record side by side.")
            }
        }
        .task(id: entry.releaseId) { await load(refresh: false) }
        .onAppear {
            if reduceMotion {
                recordOut = true
            } else {
                withAnimation(.easeOut(duration: 0.6).delay(0.15)) { recordOut = true }
            }
        }
    }

    // MARK: Top

    private var top: some View {
        HStack(alignment: .top, spacing: 36) {
            ZStack(alignment: .leading) {
                VinylDisc()
                    .frame(width: 262, height: 262)
                    .offset(x: recordOut ? 70 : 6)
                    .padding(.top, 9)
                CoverImage(url: coverURL, cornerRadius: 3)
                    .frame(width: 280, height: 280)
            }
            .frame(width: 350, alignment: .leading)

            VStack(alignment: .leading, spacing: 10) {
                Text(entry.title)
                    .font(Theme.serif(34))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(entry.artist)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                Text(catalogueLine)
                    .font(Theme.mono(13))
                    .foregroundStyle(Theme.inkSoft)
                    .textSelection(.enabled)
                Text(entry.formatSummary)
                    .foregroundStyle(Theme.inkSoft)
                if !genres.isEmpty {
                    Text(genres).foregroundStyle(Theme.inkSoft)
                }
                if let parsed {
                    Text(discLine(parsed))
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.inkSoft)
                }
                if let date = entry.digitized {
                    HStack(spacing: 6) {
                        DigitizedSeal(size: 15)
                        Text("Digitized \(date)")
                    }
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var coverURL: String {
        release?.primaryImage?.uri ?? (entry.item.basic.coverImage.isEmpty ? entry.item.basic.thumb : entry.item.basic.coverImage)
    }

    private var catalogueLine: String {
        var parts: [String] = []
        if !entry.labelLine.isEmpty { parts.append(entry.labelLine) }
        if entry.year > 0 { parts.append(String(entry.year)) }
        if let country = release?.country, !country.isEmpty { parts.append(country) }
        return parts.joined(separator: " · ")
    }

    private var genres: String {
        (entry.item.basic.genres + entry.item.basic.styles).joined(separator: " · ")
    }

    private var parsed: ParsedTracklist? {
        release.map { TracklistParser.parse($0.tracklist, albumArtists: $0.artists) }
    }

    private func discLine(_ parsed: ParsedTracklist) -> String {
        let discs = parsed.discCount == 1 ? String(localized: "1 disc") : String(localized: "\(parsed.discCount) discs")
        let sides = parsed.needsSideAssignment ? String(localized: "sides to mark") : String(localized: "\(parsed.sides.count) sides")
        return "\(discs) · \(sides) · \(String(localized: "\(parsed.trackCount) tracks"))"
    }

    // MARK: Tracklist

    @ViewBuilder
    private var tracklist: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Tracklist")
                .font(Theme.serif(24, weight: 600))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let parsed {
                if parsed.needsSideAssignment {
                    Label("Discogs doesn't say which side each track is on. You'll mark where each side ends in the editor.",
                          systemImage: "info.circle")
                        .foregroundStyle(Theme.inkSoft)
                }
                if parsed.sides.isEmpty {
                    Text("Discogs has no tracklist for this release.").foregroundStyle(Theme.inkSoft)
                }
                ForEach(parsed.sides) { side in
                    SideSection(side: side, showHeader: !parsed.needsSideAssignment)
                }
            } else if let loadError {
                VStack(alignment: .leading, spacing: 8) {
                    Label(loadError, systemImage: "exclamationmark.circle").foregroundStyle(Theme.accentText)
                    Button("Try again") { Task { await load(refresh: true) } }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading the tracklist from Discogs…").foregroundStyle(Theme.inkSoft)
                }
            }
        }
    }

    private func load(refresh: Bool) async {
        loadError = nil
        do {
            if !refresh, let cached = await app.library.store.cachedRelease(id: entry.releaseId) {
                release = cached
                return
            }
            let client = try app.discogsClient()
            release = try await app.library.store.release(id: entry.releaseId, client: client, refresh: refresh)
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct SideSection: View {
    let side: RecordSide
    let showHeader: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader {
                HStack(alignment: .firstTextBaseline) {
                    Text("Disc \(side.disc) — Side \(side.letter)")
                        .font(Theme.serif(17, weight: 600))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    if let total = side.knownDuration {
                        Text(formatDuration(total)).font(Theme.mono(12)).foregroundStyle(Theme.inkSoft)
                    }
                }
                .padding(.bottom, 6)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(side.tracks.enumerated()), id: \.offset) { _, track in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(track.position)
                        .font(Theme.mono(13))
                        .foregroundStyle(Theme.inkSoft)
                        .frame(width: 44, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).foregroundStyle(Theme.ink)
                        if let artist = track.artist {
                            Text(artist).font(.callout).foregroundStyle(Theme.inkSoft)
                        }
                    }
                    Spacer()
                    if let d = track.duration {
                        Text(formatDuration(d)).font(Theme.mono(12)).foregroundStyle(Theme.inkSoft)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                Divider().overlay(Theme.rule)
            }
        }
    }
}

func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// A flat black record with faint grooves and a brass label: the hint of vinyl behind the cover.
struct VinylDisc: View {
    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x141210))
            // A faint rim, so the black record still reads against the dark-mode background.
            Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            ForEach(1..<9) { i in
                Circle()
                    .strokeBorder(Color.white.opacity(0.05), lineWidth: 0.6)
                    .padding(CGFloat(i) * 12)
            }
            Circle().fill(Theme.brass).padding(96)
            Circle().fill(Color(hex: 0x141210)).frame(width: 7, height: 7)
        }
        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        .accessibilityHidden(true)
    }
}
