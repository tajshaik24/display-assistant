import SwiftUI
import AppUpdater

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
            if !keyboard.isActive {
                KeyboardAccessBanner { keyboard.requestAccess() }
                    .padding(.top, 6)
            }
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
    @ObservedObject private var names = DisplayNames.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                DisplayNameField(display: display)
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
                    onChange: { display.set(.brightness, to: $0); Donations.level(.brightness, $0, on: display) }
                ) {
                    if display.supportsHDR {
                        CircleToggle(title: "High Dynamic Range", isOn: display.isHDREnabled) {
                            if display.setHDR(!display.isHDREnabled) { Donations.hdr(display.isHDREnabled, on: display) }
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
                    onChange: { display.set(.volume, to: $0); Donations.level(.volume, $0, on: display) },
                    onIconTap: { display.setMuted(!display.isMuted); Donations.mute(display.isMuted, on: display) }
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

/// The display's name as the section heading. Clicking it edits the name in place, as in the Finder:
/// Return or clicking away keeps it, Escape puts it back, and an empty name goes back to the model name.
private struct DisplayNameField: View {
    @ObservedObject var display: DisplayModel
    @ObservedObject private var names = DisplayNames.shared
    @State private var isEditing = false
    @State private var draft = ""
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    private let font = Font.system(size: 13, weight: .semibold)

    var body: some View {
        Group {
            if isEditing {
                TextField(display.name, text: $draft)
                    .textFieldStyle(.plain)
                    .font(font)
                    .focused($isFocused)
                    .onSubmit(save)
                    .onExitCommand { isEditing = false }
                    .onChange(of: isFocused) { _, focused in if !focused && isEditing { save() } }
                    .onAppear { isFocused = true }
            } else {
                Text(display.displayName)
                    .font(font)
                    .lineLimit(1)
                    .onTapGesture(perform: edit)
                    .help("Rename")
                    .contextMenu { Button("Rename", action: edit) }
            }
        }
        // The same faint fill a menu item gets on hover, so the name reads as something to click.
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(
            isEditing ? AnyShapeStyle(.background.opacity(0.6))
                : isHovering ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear),
            in: .rect(cornerRadius: 5)
        )
        .padding(.horizontal, -4)
        .onHover { isHovering = $0 }
    }

    private func edit() {
        draft = names.name(for: display.uuid) ?? ""
        isEditing = true
    }

    private func save() {
        names.setName(draft, for: display.uuid)
        isEditing = false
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

private struct MenuFooter: View {
    private static let displaySettingsURL = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuItem(title: "Settings…") {
                // A menu bar app isn't frontmost, so bring it forward or the window opens behind others.
                NSApp.activate()
                openSettings()
            } trailing: {
                Text("⌘,").foregroundStyle(.secondary)
            }
            .keyboardShortcut(",")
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

/// "Check for Updates…", which hands over to the update window ("Restart to Update to X" once one is downloaded).
private struct UpdateMenuItem: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        MenuItem(title: updater.menuTitle) { updater.performMenuAction() }
            .disabled(!updater.isMenuItemEnabled)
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
        }
        .multilineTextAlignment(.center)
        // Take the height the wrapped text needs; a menu bar panel can offer less and truncate it.
        .fixedSize(horizontal: false, vertical: true)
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
