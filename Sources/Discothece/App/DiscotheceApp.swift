import DiscotheceCore
import SwiftUI

@main
struct DiscotheceApp: App {
    @State private var model: AppModel

    init() {
        Theme.registerFonts()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        Window(AppInfo.displayName, id: "main") {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .frame(minWidth: 820, minHeight: 560)
                .task { await model.checkTools() }
        }
        .defaultSize(width: 1100, height: 740)
        .commands {
            SidebarCommands()
        }

        Settings {
            SettingsView()
                .environment(model)
                .tint(Theme.accent)
        }
    }
}
