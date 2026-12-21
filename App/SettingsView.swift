import SwiftUI

/// The app's Settings window, laid out as System Settings is: grouped sections, each setting with a
/// plain description under it. Opened from **Settings…** in the panel, or ⌘, while the app is in front.
struct SettingsView: View {
    @ObservedObject var keyboard: KeyboardController
    @ObservedObject var updater: Updater
    @ObservedObject private var store = DisplayStore.shared
    @ObservedObject private var names = DisplayNames.shared

    @State private var launchesAtLogin = LoginItem.isEnabled
    @AppStorage(DisplayAssistantApp.soundMenuKey) private var showsSoundMenu = false
    @AppStorage(ControlCenterOverlay.enabledKey) private var controlCenterSliders = false
    @State private var replacesSound = ControlCenterLayout.isSoundReplaced

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchesAtLogin)
                    .onChange(of: launchesAtLogin) { _, enabled in setLaunchesAtLogin(enabled) }
                Toggle(isOn: $showsSoundMenu) {
                    Text("Show Sound in the menu bar")
                    Text("A Sound menu with a slider for each app. To use it in place of Apple's, hide Sound in Control Center settings.")
                }
            }

            if !store.displays.isEmpty {
                Section {
                    ForEach(store.displays) { display in
                        TextField(text: Binding(
                            get: { names.typedName(for: display.uuid) },
                            set: { names.setName($0, for: display.uuid) }
                        ), prompt: Text(display.name)) {
                            Text(display.name)
                            if let position = Monitors.entity(for: display)?.position, !position.isEmpty {
                                Text(position)
                            }
                        }
                    }
                } header: {
                    Text("Displays")
                } footer: {
                    Text("Names show in the menu and in Shortcuts. Leave one empty to use the model name.")
                }
            }

            Section("Control Center") {
                Toggle(isOn: $controlCenterSliders) {
                    Text("Make the Display and Sound sliders work")
                    Text("Control Center greys out its sliders for monitors macOS can't adjust. This makes them set your monitor's brightness and volume.")
                }
                Toggle(isOn: Binding(get: { replacesSound }, set: setReplacesSound)) {
                    Text("Replace Sound with Display Assistant's")
                    Text("The same module, with a slider and an output for each app. Control Center restarts for a moment, and Apple's comes back when you quit.")
                }
            }

            // Only while something is missing; once allowed there's nothing to do here.
            if !keyboard.isActive {
                Section("Permissions") {
                    LabeledContent {
                        Button("Allow…") { keyboard.requestAccess() }
                    } label: {
                        Text("Accessibility")
                        Text("Needed for the keyboard's brightness and volume keys, and for Control Center.")
                    }
                }
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))
                Toggle("Download and install updates automatically", isOn: Binding(
                    get: { updater.automaticallyDownloadsUpdates },
                    set: { updater.automaticallyDownloadsUpdates = $0 }
                ))
                .disabled(!updater.automaticallyChecksForUpdates)
                LabeledContent("Version \(Self.version)") {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: ControlCenterLayout.didChange)) { _ in
            replacesSound = ControlCenterLayout.isSoundReplaced
        }
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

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
