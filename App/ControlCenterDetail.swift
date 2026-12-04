import AppKit
import SwiftUI

/// The Sound module expanded, drawn over Control Center where Apple's would expand: volume, a slider per
/// app, the outputs and Sound Settings.
///
/// Like the module, its window never takes focus, so Control Center stays open and the app in front keeps
/// its focus. It goes when Control Center closes, or on a click in Control Center outside it, which returns
/// to the grid as Apple's does.
@MainActor
final class ControlCenterDetail {
    static let shared = ControlCenterDetail()

    private var clickMonitor: Any?

    private lazy var panel: NSPanel = {
        let panel = DetailPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = DetailHostingView(rootView: DetailView())
        return panel
    }()

    var isShown: Bool { panel.isVisible }

    /// Expands over Control Center's window, given in AppKit's screen coordinates: the view sits at its top,
    /// at its width, like Apple's expanded modules.
    func show(over controlCenter: CGRect) {
        guard let content = panel.contentView else { return }
        SoundOutputs.shared.start()
        AppVolumeMixer.shared.start()
        DisplayStore.shared.refreshValues()
        // All of Control Center, as the expanded module replaces the grid; the view sits at the top.
        panel.setFrame(controlCenter, display: true)
        // Fades in as Control Center's own content does; the timing is matched by eye for now.
        _ = content
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
        }
        watchClicks(in: controlCenter)
    }

    func hide() {
        guard panel.isVisible else { return }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                guard self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    /// A click elsewhere in Control Center returns to the grid; one outside closes Control Center, which
    /// takes this with it.
    private func watchClicks(in controlCenter: CGRect) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.hide()
            }
        }
    }
}

private final class DetailPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DetailHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct DetailView: View {
    var body: some View {
        SoundView(outputs: .shared, mixer: .shared, store: .shared, width: nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Blurred past recognition: the grid is behind it.
            .modifier(ModuleGlass(cornerRadius: SoundModuleView.cornerRadius, tuning: .init(blurRadius: 60, saturation: 1.8, gain: 0.9, brightness: 0.02)))
    }
}
