import AppKit
import SwiftUI

/// The app's Sound module, drawn over its tile in Control Center in place of Apple's: the same size,
/// glass and layout (a "Sound" heading, the volume row, and a button that opens the expanded view).
///
/// A window of its own that never takes focus, since Control Center closes when another app becomes active.
@MainActor
final class ModuleOverlay {
    private var shownFrame: CGRect?

    private var panel: NSPanel { window.panel }

    private lazy var window: FreshPanel = {
        let view = ModuleHostingView(rootView: SoundModuleView(
            outputs: .shared, store: .shared, hover: hover, expand: { ControlCenterOverlay.shared.expandSound() }
        ))
        view.hover = hover
        // The app sizes the panel to the tile; SwiftUI sizing it too loops until AppKit gives up.
        view.sizingOptions = []
        return FreshPanel(content: view, make: Self.makePanel)
    }()

    private static func makePanel() -> NSPanel {
        let panel = ModulePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }

    private let hover = HoverState()

    /// Builds the view now, so showing it later is immediate.
    func prepare() {
        window.prepare()
    }

    /// Whether the module is meant to be on screen; fades run toward this, so one never undoes another.
    private(set) var isShown = false

    /// Shows the module exactly over `frame`, the tile's frame in AppKit's screen coordinates, fading in
    /// over `fade` to keep pace with Control Center.
    func show(over frame: CGRect, fade: TimeInterval) {
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        guard !isShown else { return }
        isShown = true
        SoundOutputs.shared.start()
        if !window.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        // Opening, Control Center appears almost at once; its grid returning comes in evenly.
        animateAlpha(to: 1, over: fade, curve: fade > 0.1 ? .init(name: .easeInEaseOut) : nil)
    }

    /// Fades out in place, as Control Center's content does when it closes or another module expands:
    /// about half gone in the first frame, gone by a fifth of a second (measured from screen recordings).
    func fadeOut() {
        guard isShown else { return }
        isShown = false
        hover.isHovering = false
        animateAlpha(to: 0, over: 0.2) { [weak self] in
            guard let self, !self.isShown else { return }
            self.window.dismiss()
        }
    }

    /// How long Control Center's grid takes to fade as a module expands.
    static let gridFade: TimeInterval = 0.2

    /// Fades out with Control Center's grid as another module expands. The grid holds for a frame after
    /// the click, then fades evenly, slower at the start than when Control Center closes.
    func fadeWithGrid() {
        guard isShown else { return }
        isShown = false
        hover.isHovering = false
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gridHold) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isShown, self.window.isVisible else { return }
                self.animateAlpha(to: 0, over: Self.gridFade, curve: .init(name: .easeInEaseOut)) { [weak self] in
                    guard let self, !self.isShown else { return }
                    self.window.dismiss()
                }
            }
        }
    }

    private static let gridHold: TimeInterval = 0.05

    /// Takes the module away at once, as when Control Center enters Edit mode.
    func hide() {
        isShown = false
        hover.isHovering = false
        window.dismiss()
    }

    private func animateAlpha(to alpha: CGFloat, over duration: TimeInterval, curve: CAMediaTimingFunction? = nil,
                              then completion: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = curve ?? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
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
