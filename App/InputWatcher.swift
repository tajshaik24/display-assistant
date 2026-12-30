import AppKit
import ApplicationServices

/// Sees every click and key press as it comes from the hardware, before any app or the menu bar takes it,
/// without changing or holding it. `NSEvent`'s global monitors miss some, such as a click on Control
/// Center's menu bar item while Control Center is open. Requires the Accessibility permission.
@MainActor
final class InputWatcher {
    enum Input {
        /// A mouse button going down, at a point in screen coordinates with the origin at the top left
        /// (as Accessibility reports frames).
        case click(CGPoint)
        case key(keyCode: Int64)
    }

    private let handler: (Input) -> Void
    private var tap: CFMachPort?
    /// Whether the tap should be on. Switching it off is itself reported, just like macOS cutting it off.
    private var isWanted = false

    init(handler: @escaping (Input) -> Void) {
        self.handler = handler
    }

    func start() {
        isWanted = true
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let watcher = Unmanaged<InputWatcher>.fromOpaque(userInfo).takeUnretainedValue()
            // The tap's run loop source lives on the main run loop.
            MainActor.assumeIsolated { watcher.handle(type: type, event: event) }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            // An active tap that passes everything through: Accessibility allows it, where a listen-only tap
            // also needs Input Monitoring.
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
    }

    func stop() {
        isWanted = false
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    var isRunning: Bool { tap.map(CGEvent.tapIsEnabled(tap:)) ?? false }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if isWanted, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            handler(.key(keyCode: event.getIntegerValueField(.keyboardEventKeycode)))
        default:
            handler(.click(event.location))
        }
    }
}
