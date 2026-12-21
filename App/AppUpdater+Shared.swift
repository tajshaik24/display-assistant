import AppKit
import AppUpdater

/// Software updates through the AppUpdater package (github.com/tajshaik24/app-updater): it checks this
/// repository's latest GitHub release once a day, shows the update window, verifies the download
/// against GitHub's checksum and this build's own signing team, and swaps the app in place.
extension AppUpdater {
    static let shared = AppUpdater(configuration: .init(
        feedRepository: "tajshaik24/display-assistant",
        // Each release attaches this zip (build-app.sh makes it next to the versioned one Sparkle used).
        assetName: "DisplayAssistant.zip",
        // Sparkle's own defaults, copied once so a person's choices carry over from the Sparkle releases.
        legacyAutoCheckKey: "SUEnableAutomaticChecks",
        legacyAutoInstallKey: "SUAutomaticallyUpdate"))

    /// Starts the daily check, and installs a downloaded update when the app quits (the panel's Quit
    /// button and a system shutdown both end in this notification).
    static func startForApp() {
        shared.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { shared.installOnQuit() }
        }
    }
}
