import SwiftUI
import AppUpdater

@main
struct DisplayAssistantApp: App {
    private let services = Services.shared

    /// MenuBarExtra ignores font and frame modifiers on its label, so the symbol is sized up front.
    private static let menuBarIcon: NSImage = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15.3, weight: .medium)
        let image = NSImage(systemSymbolName: "display", accessibilityDescription: "Display Assistant")?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = true
        return image
    }()

    /// A Sound item of the app's own, to use in place of Apple's: the same view, with a slider per app.
    static let soundMenuKey = "soundMenuBarItem"
    @AppStorage(soundMenuKey) private var showsSoundMenu = false

    var body: some Scene {
        MenuBarExtra {
            PanelView(store: services.store, keyboard: services.keyboard)
        } label: {
            Image(nsImage: Self.menuBarIcon)
        }
        .menuBarExtraStyle(.window)

        MenuBarExtra(isInserted: $showsSoundMenu) {
            SoundView(outputs: .shared, mixer: .shared, store: services.store)
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .accessibilityLabel("Sound")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: services.store, keyboard: services.keyboard, updater: .shared)
        }
        .windowResizability(.contentSize)
    }
}

/// Owns the long-lived objects; created at launch so the keyboard keys and
/// Control Center work without the panel ever being opened.
@MainActor
final class Services {
    static let shared = Services()

    let store: DisplayStore
    let keyboard: KeyboardController

    private init() {
        store = .shared
        keyboard = KeyboardController(store: store)
        LoginItem.enableOnFirstLaunch()
        AppUpdater.startForApp()
        ControlCenterOverlay.shared.start()
        AppVolumeMixer.shared.start()
        ControlCenterLayout.start()
    }
}
