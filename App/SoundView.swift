import AppKit
import CoreAudio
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

    private static let soundSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sound")
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 14)
                .padding(.top, 16)
            CurrentVolumeRow(outputs: outputs, store: store)
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 10)
            if !mixer.apps.isEmpty {
                SectionDivider()
                SectionHeader(title: "Apps")
                VStack(spacing: 6) {
                    ForEach(mixer.apps) { AppRow(app: $0, mixer: mixer, outputs: outputs) }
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
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            SectionDivider()
            HoverRow { NSWorkspace.shared.open(Self.soundSettingsURL) } label: {
                Text("Sound Settings…").font(.system(size: 13))
            }
            .padding(6)
        }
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

/// The app's icon, which mutes it when clicked, its own slider, and the output it plays on.
private struct AppRow: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var outputs: SoundOutputs

    var body: some View {
        let isMuted = mixer.isMuted(app)
        HStack(spacing: 10) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill").resizable() }
            }
            .frame(width: 22, height: 22)
            .opacity(isMuted ? 0.4 : 1)
            .contentShape(Rectangle())
            .onTapGesture { mixer.setMuted(!isMuted, for: app) }
            .help(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
            ControlCenterSlider(value: mixer.level(of: app), label: app.name) { mixer.setLevel($0, for: app) }
            AppOutputMenu(app: app, mixer: mixer, outputs: outputs)
        }
        .help(app.name)
    }
}

/// Which output an app plays on: the system's, or one chosen for it. Shows the output's icon, filled
/// white when the app was sent somewhere of its own, as Control Center marks the output in use.
private struct AppOutputMenu: View {
    let app: AppVolumeMixer.App
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var outputs: SoundOutputs

    var body: some View {
        let chosen = mixer.output(of: app)
        let shown = outputs.outputs.first { $0.id == (chosen ?? outputs.current) }
        Menu {
            Picker("Output", selection: Binding(get: { chosen }, set: { mixer.setOutput($0, for: app) })) {
                Text("System Output\(outputs.currentOutput.map { " (\($0.name))" } ?? "")")
                    .tag(AudioDeviceID?.none)
                Divider()
                ForEach(outputs.outputs) { output in
                    Text(output.name).tag(AudioDeviceID?.some(output.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: shown?.symbol ?? "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(chosen == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                .frame(width: 22, height: 22)
                .background(chosen == nil ? AnyShapeStyle(.primary.opacity(0.15)) : AnyShapeStyle(.white), in: .circle)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(app.name) plays on \(shown?.name ?? "the system output")")
    }
}

/// An output: its icon in a circle, white when it's the one in use, then its name.
private struct OutputRow: View {
    let output: SoundOutputs.Output
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        HoverRow(action: action) {
            HStack(spacing: 10) {
                Image(systemName: output.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(width: 26, height: 26)
                    .background(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.15)), in: .circle)
                Text(output.name).font(.system(size: 13)).lineLimit(1)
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
            .padding(.top, 8)
            .padding(.bottom, 6)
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
                .padding(.vertical, 4)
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
