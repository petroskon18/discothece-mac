import DiscotheceCore
import SwiftUI

/// The collection as a cover grid or a list, filtered by the sidebar, the format menu and search.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Binding var path: [Int]

    private var library: LibraryModel { app.library }

    var body: some View {
        Group {
            if library.snapshot == nil {
                emptyLibrary
            } else if library.shown.isEmpty {
                VStack(spacing: 12) {
                    EmptyStateView(title: "Nothing matches", message: noMatchMessage, systemImage: "magnifyingglass")
                    Button("Clear search and filters") {
                        app.library.query.text = ""
                        app.library.query.format = nil
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if library.viewStyle == .covers { grid } else { list }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                }
            }
        }
        .navigationTitle(title)
    }

    private var title: String {
        switch library.query.status {
        case .all: return String(localized: "Library")
        case .notDigitized: return String(localized: "Not digitized")
        case .digitized: return String(localized: "Digitized")
        }
    }

    private var noMatchMessage: LocalizedStringKey {
        library.query.text.isEmpty ? "No records in this view." : "No records match “\(library.query.text)”."
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Theme.serif(34))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            SyncStatusLine()
        }
    }

    // MARK: Grid

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 22, alignment: .top)],
                  alignment: .leading, spacing: 26) {
            ForEach(library.shown) { entry in
                Button { path.append(entry.id) } label: { CoverCell(entry: entry) }
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: List

    private var list: some View {
        LazyVStack(spacing: 0) {
            ForEach(library.shown) { entry in
                Button { path.append(entry.id) } label: { ListRow(entry: entry) }
                    .buttonStyle(.plain)
                Divider().overlay(Theme.rule)
            }
        }
    }

    // MARK: Empty

    @ViewBuilder
    private var emptyLibrary: some View {
        if library.isSyncing {
            VStack(spacing: 14) {
                Text("Bringing in your collection")
                    .font(Theme.serif(28))
                    .foregroundStyle(Theme.ink)
                SyncStatusLine()
            }
        } else if case .signedIn = app.account {
            VStack(spacing: 12) {
                EmptyStateView(title: "Your library", message: "Your Discogs collection isn't on this Mac yet.", systemImage: "square.grid.2x2")
                Button("Bring in my collection") { Task { await app.refreshLibrary() } }
                    .buttonStyle(.borderedProminent)
                if let error = library.syncError {
                    Text(error).foregroundStyle(Theme.accentText)
                }
            }
        } else {
            EmptyStateView(title: "Your library", message: "Sign in to Discogs in Set up to see your collection.", systemImage: "square.grid.2x2")
        }
    }
}

/// "synced 17 minutes ago · 412 records", or sync progress, or the last error.
struct SyncStatusLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let library = app.library
        Group {
            if library.isSyncing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if let p = library.syncProgress {
                        Text("syncing \(p.fetched) of \(p.total)")
                    } else {
                        Text("syncing with Discogs")
                    }
                }
            } else if let error = library.syncError {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.accentText)
                    .lineLimit(2)
            } else if let snapshot = library.snapshot {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("synced \(snapshot.syncedAt, format: .relative(presentation: .named)) · \(library.shown.count) of \(library.entries.count) records")
                }
            }
        }
        .font(Theme.mono(12))
        .foregroundStyle(Theme.inkSoft)
    }
}

struct CoverCell: View {
    let entry: LibraryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverImage(url: entry.item.basic.coverImage.isEmpty ? entry.item.basic.thumb : entry.item.basic.coverImage)
                .overlay(alignment: .topTrailing) {
                    if entry.isDigitized { DigitizedSeal().padding(6) }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text(entry.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSoft)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText(entry)))
        .accessibilityAddTraits(.isButton)
    }
}

struct ListRow: View {
    let entry: LibraryEntry

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(url: entry.item.basic.thumb.isEmpty ? entry.item.basic.coverImage : entry.item.basic.thumb,
                       cornerRadius: 2, shadow: false)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(entry.artist).font(.system(size: 12)).foregroundStyle(Theme.inkSoft).lineLimit(1)
            }
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            Text(entry.labelLine)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.inkSoft)
                .lineLimit(1)
                .frame(width: 190, alignment: .leading)
            Text(entry.year > 0 ? String(entry.year) : "")
                .font(Theme.mono(11))
                .foregroundStyle(Theme.inkSoft)
                .frame(width: 40, alignment: .leading)
            Text(entry.formatSummary)
                .font(.system(size: 11))
                .foregroundStyle(Theme.inkSoft)
                .lineLimit(1)
                .frame(width: 160, alignment: .leading)
            Group {
                if entry.isDigitized { DigitizedSeal(size: 14) } else { Color.clear }
            }
            .frame(width: 18)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText(entry)))
        .accessibilityAddTraits(.isButton)
    }
}

/// Brass seal for digitized records.
struct DigitizedSeal: View {
    var size: CGFloat = 18

    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: size))
            .foregroundStyle(Theme.brassInk, Theme.brass)
            .symbolRenderingMode(.palette)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            .accessibilityLabel("Digitized")
    }
}

private func accessibilityText(_ entry: LibraryEntry) -> String {
    var parts = [entry.title, entry.artist]
    if entry.year > 0 { parts.append(String(entry.year)) }
    parts.append(entry.formatSummary)
    if let date = entry.digitized { parts.append(String(localized: "digitized \(date)")) }
    return parts.joined(separator: ", ")
}
