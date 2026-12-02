import SwiftUI

@main
struct ZKClockApp: App {
    @StateObject private var model = AppModel()

    init() {
        ZKClockAppShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environment(\.locale, model.locale)
                .environment(\.layoutDirection, model.language == .arabic ? .rightToLeft : .leftToRight)
                .preferredColorScheme(model.appearance.colorScheme)
        }
    }
}
