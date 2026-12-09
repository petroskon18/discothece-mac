import DiscotheceCore
import SwiftUI

enum SidebarItem: Hashable {
    case setup
    case allRecords
    case notDigitized
    case digitized
    case recording
    case history
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .setup

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if !model.isSetUp {
                    Label("Set up", systemImage: "checklist")
                        .tag(SidebarItem.setup)
                }
                Section("Library") {
                    Label("All records", systemImage: "square.grid.2x2").tag(SidebarItem.allRecords)
                    Label("Not digitized", systemImage: "opticaldisc").tag(SidebarItem.notDigitized)
                    Label("Digitized", systemImage: "checkmark.seal").tag(SidebarItem.digitized)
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
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.paper)
        }
        .onAppear {
            if model.isSetUp, selection == .setup { selection = .notDigitized }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .setup {
        case .setup:
            SetupView()
        case .allRecords, .notDigitized, .digitized:
            EmptyStateView(
                title: "Your library",
                message: "Your Discogs collection appears here in the next build.",
                systemImage: "square.grid.2x2"
            )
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
