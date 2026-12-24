import SwiftUI
import AppUpdater

/// The app's Settings window, laid out as System Settings is: grouped sections with short labels, and a
/// footer only where a setting does something its label can't say. Opened from **Settings…** in the panel, or ⌘, while the app is in front.
struct SettingsView: View {
    @ObservedObject var store: DisplayStore
    @ObservedObject var keyboard: KeyboardController
    @ObservedObject var updater: AppUpdater

    @State private var launchesAtLogin = LoginItem.isEnabled
    @AppStorage(DisplayAssistantApp.soundMenuKey) private var showsSoundMenu = false
    @AppStorage(ControlCenterOverlay.enabledKey) private var controlCenterSliders = false
    @State private var replacesSound = ControlCenterLayout.isSoundReplaced

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: $launchesAtLogin)
                    .onChange(of: launchesAtLogin) { _, enabled in setLaunchesAtLogin(enabled) }
                Toggle("Show volume for each app in the menu bar", isOn: $showsSoundMenu)
            }

            Section {
                Toggle("Adjust brightness for time of day", isOn: $store.followsTimeOfDay)
            } header: {
                Text("Brightness")
            } footer: {
                if store.followsTimeOfDay, let display = store.syncedAppleDisplay {
                    Text("Paused while Sync Brightness matches your monitors to \(display.displayName).")
                } else {
                    Text("Monitors dim around sunset, to no less than 20%, and brighten around sunrise. The brightness you set by day or by night is remembered for next time.")
                }
            }

            Section {
                Toggle("Use the Display and Sound sliders with monitors", isOn: $controlCenterSliders)
                Toggle("Replace the Sound module", isOn: Binding(get: { replacesSound }, set: setReplacesSound))
            } header: {
                Text("Control Center")
            } footer: {
                Text("The replacement adds a slider and an output for each app. Control Center restarts to switch, and Apple's module returns when you quit.")
            }

            // Only while access is missing; once allowed there's nothing to do here.
            if !keyboard.isActive {
                Section {
                    LabeledContent("Brightness and volume keys") {
                        Button("Allow Access…") { keyboard.requestAccess() }
                    }
                } footer: {
                    Text("The keys and the Control Center sliders need Accessibility access.")
                }
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                Toggle("Download and install updates automatically", isOn: $updater.automaticallyInstalls)
                    .disabled(!updater.automaticallyChecks)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: ControlCenterLayout.didChange)) { _ in
            replacesSound = ControlCenterLayout.isSoundReplaced
        }
    }

    private func setLaunchesAtLogin(_ enabled: Bool) {
        guard enabled != (LoginItem.isEnabled || LoginItem.needsApproval) else { return }
        do {
            try LoginItem.setEnabled(enabled)
        } catch {
            launchesAtLogin = LoginItem.isEnabled
        }
        // Registered, but macOS wants the user to allow it first.
        if enabled, LoginItem.needsApproval { LoginItem.openSettings() }
    }

    private func setReplacesSound(_ replace: Bool) {
        do {
            try replace ? ControlCenterLayout.replaceSound() : ControlCenterLayout.restoreSound()
        } catch {
            NSAlert(error: error).runModal()
        }
        replacesSound = ControlCenterLayout.isSoundReplaced
    }
}
