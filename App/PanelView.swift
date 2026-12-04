import SwiftUI

/// The slider panel, laid out like the system's own menu bar panels (Sound, Wi-Fi): Control Center
/// modules per display, then plain menu items.
struct PanelView: View {
    @ObservedObject var store: DisplayStore
    @ObservedObject var keyboard: KeyboardController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.displays.isEmpty, store.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            } else if store.displays.isEmpty {
                EmptyStateView()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(store.displays) { DisplaySection(display: $0) }
                }
            }
            if store.canSync {
                CircleToggle(title: "Sync Brightness", isOn: store.isSyncEnabled) {
                    store.isSyncEnabled.toggle()
                } glyph: {
                    Image(systemName: "link").font(.system(size: 12, weight: .semibold))
                }
                .help("Displays move together and reach 0% and 100% at the same time")
                .padding(.horizontal, 10)
                .padding(.top, 10)
            }
            AppsSection(mixer: .shared)
            if !keyboard.isActive {
                KeyboardAccessBanner { keyboard.requestAccess() }
                    .padding(.top, 6)
            }
            MenuDivider()
            SettingsSection()
            MenuDivider()
            MenuFooter()
        }
        .padding(6)
        .frame(width: 320)
        .onAppear { store.refreshValues() }
    }
}

private struct DisplaySection: View {
    @ObservedObject var display: DisplayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(display.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 2)

            if display.supports(.brightness) {
                ControlSlider(
                    control: .brightness,
                    value: display.value(.brightness),
                    onChange: { display.set(.brightness, to: $0) }
                ) {
                    if display.supportsHDR {
                        CircleToggle(title: "High Dynamic Range", isOn: display.isHDREnabled) {
                            display.setHDR(!display.isHDREnabled)
                        } glyph: {
                            Text("HDR").font(.system(size: 8.5, weight: .heavy))
                        }
                        .padding(.top, 3)
                    }
                }
                .modifier(ModuleBackground())
            }
            if display.supports(.volume) {
                ControlSlider(
                    control: .volume,
                    value: display.value(.volume),
                    isMuted: display.isMuted,
                    onChange: { display.set(.volume, to: $0) },
                    onIconTap: { display.setMuted(!display.isMuted) }
                )
                .modifier(ModuleBackground())
            }
        }
    }

    /// "5K · 144 Hz", from the display's current mode.
    private var subtitle: String {
        guard let mode = CGDisplayCopyDisplayMode(display.id) else { return "" }
        let resolution = switch (mode.pixelWidth, mode.pixelHeight) {
        case (6016, _): "6K"
        case (5120, _): "5K"
        case (3840, 2160), (4096, 2160): "4K"
        case let (width, height): "\(width) × \(height)"
        }
        let hertz = display.screen?.maximumFramesPerSecond ?? Int(mode.refreshRate.rounded())
        return hertz > 0 ? "\(resolution) · \(hertz) Hz" : resolution
    }
}

/// A slider for each app playing sound, headed like the system panels' sections. Hidden while none is.
private struct AppsSection: View {
    @ObservedObject var mixer: AppVolumeMixer

    var body: some View {
        if !mixer.apps.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Apps")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                VStack(spacing: 4) {
                    ForEach(mixer.apps) { app in
                        AppVolumeRow(app: app, mixer: mixer)
                    }
                }
                .modifier(ModuleBackground())
            }
            .padding(.top, 10)
        }
    }
}

/// The app's icon, which mutes it when clicked, beside its level.
private struct AppVolumeRow: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer

    var body: some View {
        let isMuted = mixer.isMuted(app)
        HStack(spacing: 12) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill").resizable() }
            }
            .frame(width: 22, height: 22)
            .opacity(isMuted ? 0.4 : 1)
            .contentShape(Rectangle())
            .onTapGesture { mixer.setMuted(!isMuted, for: app) }
            .help(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
            SegmentedTrack(value: mixer.level(of: app), style: .module) { mixer.setLevel($0, for: app) }
                .foregroundStyle(.primary.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(app.name)
        .accessibilityValue(isMuted ? "Muted" : "\(Int((mixer.level(of: app) * 100).rounded())) percent")
    }
}

/// A module's card inside the panel: a faint fill, since the panel itself is already glass.
private struct ModuleBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 11)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 16))
    }
}

private struct MenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 5)
    }
}

/// App preferences, headed like the sections of the system's menu bar panels.
private struct SettingsSection: View {
    @State private var launchesAtLogin = LoginItem.isEnabled
    @AppStorage(ControlCenterOverlay.enabledKey) private var controlCenterSliders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
            Toggle(isOn: $launchesAtLogin) {
                Text("Launch at Login").font(.system(size: 13))
            }
            .toggleStyle(SettingSwitchStyle())
            .onChange(of: launchesAtLogin) { _, enabled in
                guard enabled != (LoginItem.isEnabled || LoginItem.needsApproval) else { return }
                do {
                    try LoginItem.setEnabled(enabled)
                } catch {
                    launchesAtLogin = LoginItem.isEnabled
                }
                // Registered, but macOS wants the user to allow it first.
                if enabled, LoginItem.needsApproval { LoginItem.openSettings() }
            }
            Toggle(isOn: $controlCenterSliders) {
                Text("Control Center Sliders").font(.system(size: 13))
            }
            .toggleStyle(SettingSwitchStyle())
            .help("Makes Control Center's Sound and Display sliders work for monitors macOS can't adjust")
        }
    }
}

/// A label with a small switch at the far end, like the Wi-Fi switch at the top of its panel.
private struct SettingSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 24)
    }
}

private struct MenuFooter: View {
    private static let displaySettingsURL = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuItem(title: "Displays Settings…") {
                NSWorkspace.shared.open(Self.displaySettingsURL)
            }
            UpdateMenuItem(updater: .shared)
            MenuItem(title: "Quit Display Assistant") {
                NSApp.terminate(nil)
            } trailing: {
                Text("⌘Q").foregroundStyle(.secondary)
            }
            .keyboardShortcut("q")
        }
    }
}

/// "Check for Updates…", which hands over to Sparkle's update window.
private struct UpdateMenuItem: View {
    @ObservedObject var updater: Updater

    var body: some View {
        MenuItem(title: "Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// A row that looks and highlights like a menu item in the system's menu bar panels.
private struct MenuItem<Trailing: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder var trailing: Trailing

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                trailing
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(isHovering ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

extension MenuItem where Trailing == EmptyView {
    init(title: String, action: @escaping () -> Void) {
        self.init(title: title, action: action, trailing: { EmptyView() })
    }
}

private struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("No controllable displays").font(.system(size: 13, weight: .semibold))
            Text("Connect a display that supports DDC/CI over USB-C, DisplayPort or HDMI.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 10)
    }
}

private struct KeyboardAccessBanner: View {
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard").foregroundStyle(.secondary)
            Text("Use your keyboard's brightness and volume keys")
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Enable", action: action).controlSize(.small)
        }
        .padding(10)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 16))
    }
}
