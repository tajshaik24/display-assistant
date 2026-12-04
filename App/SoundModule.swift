import AppKit
import SwiftUI

/// The app's Sound module, drawn over its tile in Control Center in place of Apple's: the same size,
/// glass and layout (a "Sound" heading, the volume row, and a button that opens the expanded view).
///
/// A window of its own that never takes focus, since Control Center closes when another app becomes active.
@MainActor
final class ModuleOverlay {
    private var shownFrame: CGRect?

    private lazy var panel: NSPanel = {
        let panel = ModulePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = ModuleHostingView(rootView: SoundModuleView(
            outputs: .shared, store: .shared, expand: { QuickPanel.shared.show(.sound) }
        ))
        return panel
    }()

    /// Shows the module exactly over `frame`, the tile's frame in AppKit's screen coordinates.
    func show(over frame: CGRect) {
        if frame != shownFrame {
            shownFrame = frame
            panel.setFrame(frame, display: true)
        }
        guard !panel.isVisible else { return }
        SoundOutputs.shared.start()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        shownFrame = nil
    }
}

private final class ModulePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click act, rather than only bringing the window forward.
private final class ModuleHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Apple's Sound module, measured from its 292 × 64 layout: the heading at the top left, the volume row
/// below it, the button at the right that opens the outputs. Clicking anywhere but the slider expands it.
struct SoundModuleView: View {
    @ObservedObject var outputs: SoundOutputs
    @ObservedObject var store: DisplayStore
    let expand: () -> Void

    /// Control Center's module corners, from its 64-point-high modules.
    static let cornerRadius: CGFloat = 24

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: expand)
            Text("Sound")
                .font(.system(size: 13, weight: .bold))
                .padding(.leading, 16)
                .padding(.top, 9)
                .allowsHitTesting(false)
            HStack(spacing: 10) {
                CurrentVolumeRow(outputs: outputs, store: store)
                Button(action: expand) {
                    Image(systemName: "airplay.audio")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 26, height: 26)
                        .background(.primary.opacity(0.15), in: .circle)
                }
                .buttonStyle(.plain)
                .help("Outputs and apps")
            }
            .padding(.leading, 14)
            .padding(.trailing, 14)
            .padding(.top, 29)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cornerRadius))
    }
}
