import AppKit

/// The window of something drawn over other apps, made anew each time it is shown.
///
/// macOS can lose track of which Spaces a long-lived window belongs to. The window then still orders in and
/// fades up as far as the app can tell, but never appears again. A new window always joins the current
/// Spaces. The content is kept between showings, so only the window itself, which is cheap, is made again.
@MainActor
final class FreshPanel {
    private let content: NSView
    private let make: () -> NSPanel
    private var current: NSPanel?

    init(content: NSView, make: @escaping () -> NSPanel) {
        self.content = content
        self.make = make
    }

    /// The window for this showing, made on first use after `dismiss`.
    var panel: NSPanel {
        if let current { return current }
        let panel = make()
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        current = panel
        return panel
    }

    /// Lays the content out now, so the first showing doesn't wait for it.
    func prepare() { _ = content.fittingSize }

    /// Whether the window is up, without making one to find out.
    var isVisible: Bool { current?.isVisible ?? false }

    /// Takes the window away for good; the next showing gets a new one.
    func dismiss() {
        guard let panel = current else { return }
        current = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }
}
