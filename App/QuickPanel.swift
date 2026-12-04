import AppKit
import SwiftUI

/// A free-standing panel opened from Control Center: the slider panel from the Display Sliders button,
/// or the Sound view from the Display Sound tile, standing in for Apple's expanded Sound module.
/// It appears where Control Center does and closes as soon as the user clicks elsewhere.
@MainActor
final class QuickPanel: NSObject, NSWindowDelegate {
    static let shared = QuickPanel()

    enum Content {
        case sliders, sound
    }

    private static let margin: CGFloat = 10

    private lazy var panel: NSPanel = {
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        return panel
    }()

    func show(_ content: Content = .sliders) {
        // The hosted view stays alive between showings, so its onAppear won't re-read the displays.
        DisplayStore.shared.refreshValues()
        let services = Services.shared
        let view: AnyView = switch content {
        case .sliders: AnyView(PanelView(store: services.store, keyboard: services.keyboard))
        case .sound: AnyView(SoundView(outputs: .shared, mixer: .shared, store: services.store))
        }
        let hosting = NSHostingView(rootView: QuickPanelView(content: view))
        panel.contentView = hosting
        let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main
        let size = hosting.fittingSize
        if let frame = screen?.visibleFrame {
            let origin = CGPoint(x: frame.maxX - size.width - Self.margin, y: frame.maxY - size.height - Self.margin)
            panel.setFrame(CGRect(origin: origin, size: size), display: true)
        }
        // Taking focus is what dismisses Control Center, leaving the panel in its place.
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        panel.orderOut(nil)
    }
}

/// Borderless panels refuse key status by default, which the click-outside dismissal relies on.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}

private struct QuickPanelView: View {
    let content: AnyView

    var body: some View {
        content
            .background(.regularMaterial, in: .rect(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.12)))
    }
}
