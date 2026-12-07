import AppKit
import SwiftUI

/// The Sound module's expanded view, as macOS draws it, plus a slider for each app playing: the volume,
/// then Apps, Output and Sound Settings. Shown from the Display Sound tile in Control Center and from
/// the app's own Sound menu bar item.
struct SoundView: View {
    @ObservedObject var outputs: SoundOutputs
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var store: DisplayStore
    /// Fixed for the menu bar; nil fills the space given, as inside Control Center.
    var width: CGFloat? = 320
    /// Clicking the heading, as in Control Center, where it goes back to the grid.
    var onTitleTap: (() -> Void)? = nil

    /// The app whose outputs are listed under it, if any; one at a time.
    @State private var listingOutputsFor: pid_t?

    private static let soundSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sound")
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 14)
                .padding(.top, 13.5)
                .contentShape(Rectangle())
                .onTapGesture { onTitleTap?() }
            CurrentVolumeRow(outputs: outputs, store: store)
                .padding(.horizontal, 14)
                .padding(.top, 9.5)
                .padding(.bottom, 10)
            if !mixer.apps.isEmpty {
                SectionDivider()
                SectionHeader(title: "Apps")
                VStack(spacing: 6) {
                    ForEach(mixer.apps) { app in
                        AppRow(app: app, mixer: mixer, outputs: outputs, isListingOutputs: Binding(
                            get: { listingOutputsFor == app.id },
                            set: { isListing in
                                withAnimation(.easeInOut(duration: 0.2)) { listingOutputsFor = isListing ? app.id : nil }
                            }
                        ))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
            SectionDivider()
            SectionHeader(title: "Output")
            VStack(spacing: 0) {
                ForEach(outputs.outputs) { output in
                    OutputRow(output: output, isSelected: output.id == outputs.current) { outputs.select(output) }
                }
                // AirPlay devices aren't listed until chosen; Apple's picker lists them and switches between them.
                AirPlayRow()
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4.5)
            SectionDivider()
            HoverRow { NSWorkspace.shared.open(Self.soundSettingsURL) } label: {
                Text("Sound Settings…").font(.system(size: 13))
            }
            .padding(.horizontal, 6)
            .padding(.top, 4.5)
            .padding(.bottom, 6)
        }
        // Spacing measured against Apple's expanded Sound module, frame by frame.
        .environment(\.isExpandedModule, true)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .onAppear {
            outputs.start()
            mixer.start()
            store.refreshValues()
        }
    }

}

/// The volume of whatever sound goes to: a display's through the display, any other output's through macOS.
struct CurrentVolumeRow: View {
    @ObservedObject var outputs: SoundOutputs
    @ObservedObject var store: DisplayStore

    var body: some View {
        if outputs.currentOutput?.isDisplay == true, let display = store.soundOutputDisplay() {
            DisplayVolume(display: display)
        } else if let level = outputs.systemVolume {
            VolumeRow(value: outputs.isSystemMuted ? 0 : level) { outputs.setSystemVolume($0) }
        } else {
            VolumeRow(value: 0, onChange: nil)
        }
    }
}

private struct DisplayVolume: View {
    @ObservedObject var display: DisplayModel

    var body: some View {
        VolumeRow(value: display.isMuted ? 0 : display.value(.volume)) { display.set(.volume, to: $0) }
    }
}

/// The volume row, as Control Center's. Nil `onChange` greys it out.
private struct VolumeRow: View {
    let value: Double
    let onChange: ((Double) -> Void)?

    var body: some View {
        LevelRow(control: .volume, value: value, onChange: onChange)
    }
}

/// The app's icon, which mutes it when clicked, its own slider, and the button for the output it plays
/// on, which lists the outputs under the row.
private struct AppRow: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var outputs: SoundOutputs
    @Binding var isListingOutputs: Bool

    var body: some View {
        VStack(spacing: 4) {
            controls
            if isListingOutputs {
                AppOutputList(app: app, mixer: mixer, outputs: outputs)
                    .transition(.opacity)
            }
        }
    }

    private var controls: some View {
        let isMuted = mixer.isMuted(app)
        return HStack(spacing: 10) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill").resizable() }
            }
            .frame(width: 22, height: 22)
            .opacity(isMuted ? 0.4 : 1)
            .contentShape(Rectangle())
            .onTapGesture { mixer.setMuted(!isMuted, for: app) }
            .help(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
            ControlCenterSlider(value: mixer.level(of: app), label: app.name) { mixer.setLevel($0, for: app) }
            OutputGlyphButton(app: app, mixer: mixer, outputs: outputs) { isListingOutputs.toggle() }
        }
        .help(app.name)
    }
}

/// The output an app plays on, as its icon in a circle: grey while it follows the system's output, white
/// when it was sent somewhere of its own, as the Output list marks the output in use.
private struct OutputGlyphButton: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var outputs: SoundOutputs
    let action: () -> Void

    var body: some View {
        let isRouted = mixer.output(of: app) != nil
        let shown = outputs.outputs.first { $0.id == (mixer.output(of: app) ?? outputs.current) }
        Button(action: action) {
            Image(systemName: shown?.symbol ?? "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isRouted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: 22, height: 22)
                .background(isRouted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.15)), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help("\(app.name) plays on \(shown?.name ?? "the system output")")
    }
}

/// The outputs an app can play on, under its row, drawn as the Output list is: System Output to follow
/// the system's, or a device to keep the app on it.
private struct AppOutputList: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var outputs: SoundOutputs

    var body: some View {
        let pinned = mixer.output(of: app)
        VStack(spacing: 0) {
            // Following the system's output, wherever it goes; the devices below pin the app to one.
            OutputRow(symbol: "speaker.wave.2.fill", name: "System Output", isSelected: pinned == nil) {
                mixer.setOutput(nil, for: app)
            }
            ForEach(outputs.outputs) { output in
                OutputRow(output: output, isSelected: output.id == pinned) {
                    mixer.setOutput(output.id, for: app)
                }
            }
        }
        // Rows line up with the app's slider; their highlight reaches as far as the Output list's.
        .padding(.leading, 32 - 8)
        .padding(.trailing, -8)
    }
}

/// An output: its icon in a circle, white when it's the one in use, then its name.
private struct OutputRow: View {
    let symbol: String
    let name: String
    let isSelected: Bool
    let action: () -> Void

    init(output: SoundOutputs.Output, isSelected: Bool, action: @escaping () -> Void) {
        self.init(symbol: output.symbol, name: output.name, isSelected: isSelected, action: action)
    }

    init(symbol: String, name: String, isSelected: Bool, action: @escaping () -> Void) {
        self.symbol = symbol
        self.name = name
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        HoverRow(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(width: 26, height: 26)
                    .background(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.15)), in: .circle)
                Text(name).font(.system(size: 13)).lineLimit(1)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 5)
    }
}

private struct SectionDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 14)
    }
}

/// A full-width row that highlights under the pointer, like a menu item.
private struct HoverRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .background(isHovering ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(PointerTracker { isHovering = $0 })
    }
}

/// Reports the pointer entering and leaving, in any window: SwiftUI's `onHover` only works in the key
/// window, and the expanded view over Control Center never becomes key. Clicks pass straight through.
struct PointerTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        TrackingView()
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
