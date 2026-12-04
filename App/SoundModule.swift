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
        let view = ModuleHostingView(rootView: SoundModuleView(
            outputs: .shared, store: .shared, hover: hover, expand: { ControlCenterOverlay.shared.expandSound() }
        ))
        view.hover = hover
        panel.contentView = view
        return panel
    }()

    private let hover = HoverState()

    /// Builds the window and its view now, so showing it later is immediate.
    func prepare() {
        _ = panel.contentView?.fittingSize
    }

    /// Whether the module has been shown since Control Center opened.
    private(set) var hasBeenShown = false

    /// Shows the module exactly over `frame`, the tile's frame in AppKit's screen coordinates, fading in
    /// over `fade` to keep pace with Control Center.
    func show(over frame: CGRect, fade: TimeInterval) {
        if frame != shownFrame {
            shownFrame = frame
            panel.setFrame(frame, display: true)
        }
        if let since = fadingSince {
            // Control Center is closing; if it's still here after its fade, it didn't close after all.
            guard ContinuousClock.now - since > .milliseconds(500) else { return }
            fadingSince = nil
            panel.alphaValue = 1
        }
        guard !panel.isVisible else { return }
        hasBeenShown = true
        SoundOutputs.shared.start()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fade
            panel.animator().alphaValue = 1
        }
    }

    private var fadingSince: ContinuousClock.Instant?

    /// Fades out in place as Control Center closes, matching its own fade: about half gone in the first
    /// frame, gone by a fifth of a second (measured from a screen recording).
    func fadeOut() {
        guard panel.isVisible, fadingSince == nil else { return }
        fadingSince = .now
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 0
        }
    }

    func hide() {
        fadingSince = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        shownFrame = nil
        hover.isHovering = false
    }

    /// Control Center closed: the next showing is an opening again.
    func reset() {
        hide()
        hasBeenShown = false
    }
}

/// Whether the pointer is over the module, for the chevron Control Center shows on expandable modules.
@MainActor
final class HoverState: ObservableObject {
    @Published var isHovering = false
}

private final class ModulePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click act, rather than only bringing the window forward, and follows the pointer
/// even though the window is never key (SwiftUI's own hover only works in the key window).
private final class ModuleHostingView<Content: View>: NSHostingView<Content> {
    var hover: HoverState?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.userInfo?["module"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: ["module": true]
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        withAnimation(.easeOut(duration: 0.15)) { hover?.isHovering = true }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        withAnimation(.easeOut(duration: 0.15)) { hover?.isHovering = false }
    }
}

/// Apple's Sound module, measured from its 292 × 64 layout: the heading at the top left, the volume row
/// below it, the button at the right that opens the outputs. Clicking anywhere but the slider expands it.
struct SoundModuleView: View {
    @ObservedObject var outputs: SoundOutputs
    @ObservedObject var store: DisplayStore
    @ObservedObject var hover: HoverState
    let expand: () -> Void

    /// Control Center's module corners, from its 64-point-high modules.
    static let cornerRadius: CGFloat = 24

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: expand)
            // The heading, and on hover the chevron Control Center puts on modules that expand: 15 points
            // in from the right, level with the heading.
            HStack {
                Text("Sound").font(.system(size: 13, weight: .bold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.8))
                    .opacity(hover.isHovering ? 1 : 0)
            }
            .padding(.leading, 16)
            .padding(.trailing, 15)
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
        .modifier(ModuleGlass(cornerRadius: Self.cornerRadius))
    }
}
