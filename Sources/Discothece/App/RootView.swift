import DiscotheceCore
import SwiftUI

enum SidebarItem: Hashable {
    case setup
    case allRecords
    case notDigitized
    case digitized
    case recording
    case history

    var status: LibraryQuery.Status? {
        switch self {
        case .allRecords: return .all
        case .notDigitized: return .notDigitized
        case .digitized: return .digitized
        default: return nil
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .setup
    @State private var path: [Int] = []

    var body: some View {
        @Bindable var library = model.library

        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.paper)
                    .navigationDestination(for: Int.self) { instanceId in
                        if let entry = model.library.entry(instanceId: instanceId) {
                            ReleaseView(entry: entry)
                                .background(Theme.paper)
                        }
                    }
            }
        }
        .searchable(text: $library.query.text, placement: .toolbar, prompt: "Artist, title, label, cat no")
        .toolbar { libraryToolbar }
        .onAppear {
            if model.isSetUp, selection == .setup { selection = .notDigitized }
        }
        .onChange(of: selection) { _, item in
            path = []
            if let status = item?.status { model.library.query.status = status }
        }
        .onChange(of: model.library.query.text) { _, text in
            // Searching from Setup, Recording or History jumps to the whole library.
            if !text.isEmpty, selection?.status == nil { selection = .allRecords }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let counts = model.library.counts
        return List(selection: $selection) {
            if !model.isSetUp {
                Label("Set up", systemImage: "checklist").tag(SidebarItem.setup)
            }
            Section("Library") {
                row("All records", "square.grid.2x2", .allRecords, counts.all)
                row("Not digitized", "opticaldisc", .notDigitized, counts.notDigitized)
                row("Digitized", "checkmark.seal", .digitized, counts.digitized)
            }
            Section("Recording") {
                Label("Recording", systemImage: "record.circle").tag(SidebarItem.recording)
            }
            Section("History") {
                Label("Exported", systemImage: "clock").tag(SidebarItem.history)
            }
            if model.isSetUp {
                Section {
                    Label("Setup", systemImage: "checklist").tag(SidebarItem.setup)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        .safeAreaInset(edge: .bottom) {
            Text("Data provided by Discogs")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ item: SidebarItem, _ count: Int) -> some View {
        Label(title, systemImage: symbol)
            .badge(model.library.snapshot == nil ? 0 : count)
            .tag(item)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        if selection?.status != nil && path.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) {
                @Bindable var library = model.library
                Picker("Format", selection: $library.query.format) {
                    Text("Any format").tag(FormatKind?.none)
                    Divider()
                    ForEach([FormatKind.lp, .twelveInch, .sevenInch, .boxSet, .other], id: \.self) { kind in
                        Text(kind.label).tag(Optional(kind))
                    }
                }
                .pickerStyle(.menu)
                .help("Show one format")

                Picker("Sort", selection: $library.query.sort) {
                    Text("Artist").tag(LibraryQuery.Sort.artist)
                    Text("Title").tag(LibraryQuery.Sort.title)
                    Text("Year").tag(LibraryQuery.Sort.year)
                    Text("Date added").tag(LibraryQuery.Sort.dateAdded)
                }
                .pickerStyle(.menu)
                .help("Sort order")

                Picker("View", selection: $library.viewStyle) {
                    Label("Covers", systemImage: "square.grid.2x2").tag(LibraryModel.ViewStyle.covers)
                    Label("List", systemImage: "list.bullet").tag(LibraryModel.ViewStyle.list)
                }
                .pickerStyle(.segmented)
                .help("Covers or list")

                Button {
                    Task { await model.refreshLibrary() }
                } label: {
                    Label("Refresh from Discogs", systemImage: "arrow.clockwise")
                }
                .disabled(model.library.isSyncing)
                .keyboardShortcut("r", modifiers: .command)
                .help("Sync your collection with Discogs (⌘R)")
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .setup {
        case .setup:
            SetupView()
        case .allRecords, .notDigitized, .digitized:
            LibraryView(path: $path)
        case .recording:
            EmptyStateView(
                title: "Nothing on the turntable",
                message: "Choose a record in your library and press Start recording.",
                systemImage: "record.circle"
            )
        case .history:
            EmptyStateView(
                title: "No albums yet",
                message: "Albums you export are listed here, with their files and Discogs status.",
                systemImage: "clock"
            )
        }
    }
}

/// Serif headline and one plain sentence, as in the Android app's empty states.
struct EmptyStateView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let systemImage: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Theme.inkSoft)
                .accessibilityHidden(true)
            Text(title)
                .font(Theme.serif(28))
                .foregroundStyle(Theme.ink)
            Text(message)
                .foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(40)
    }
}
