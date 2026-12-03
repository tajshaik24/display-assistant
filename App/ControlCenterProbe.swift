import AppKit
import ApplicationServices

/// Spike: records Control Center's accessibility tree so we can tell whether the Sound module
/// can be found reliably enough to place a slider over it.
///
/// Off unless turned on with `defaults write com.tajshaik.DisplayAssistant ControlCenterProbe -bool YES`.
/// Each time Control Center's windows appear or change size, the tree is appended to
/// ~/Library/Logs/DisplayAssistant/ControlCenterAX.txt. Needs the Accessibility permission the app
/// already asks for.
@MainActor
final class ControlCenterProbe {
    static let shared = ControlCenterProbe()

    private static let bundleID = "com.apple.controlcenter"
    private static let maxDepth = 40

    private var timer: Timer?
    private var lastSignature = ""
    private var dumpedMenuBar = false
    private let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DisplayAssistant/ControlCenterAX.txt")

    func startIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "ControlCenterProbe") else { return }
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        append("=== Probe started \(Date()) — trusted: \(AXIsProcessTrusted())\n")
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func poll() {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
        else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)

        if !dumpedMenuBar, let extras: AXUIElement = attribute(root, "AXExtrasMenuBar") {
            dumpedMenuBar = true
            append("\n=== Control Center menu bar items \(Date())\n" + describeTree(extras, depth: 0))
        }

        let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
        let signature = windows.map { frame(of: $0).map { "\($0)" } ?? "?" }.joined(separator: "|")
        guard signature != lastSignature else { return }
        lastSignature = signature
        guard !windows.isEmpty else { return }

        // Let the open/expand animation settle before reading.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let current: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
            var text = "\n=== Control Center windows \(Date()) — \(current.count) window(s)\n"
            for window in current { text += describeTree(window, depth: 0) }
            append(text)
        }
    }

    private func describeTree(_ element: AXUIElement, depth: Int) -> String {
        var fields: [String] = []
        let role: String? = attribute(element, kAXRoleAttribute)
        fields.append(role ?? "?")
        if let subrole: String = attribute(element, kAXSubroleAttribute) { fields.append("subrole=\(subrole)") }
        if let identifier: String = attribute(element, kAXIdentifierAttribute) { fields.append("id=\(identifier)") }
        if let title: String = attribute(element, kAXTitleAttribute), !title.isEmpty { fields.append("title=\(quoted(title))") }
        if let description: String = attribute(element, kAXDescriptionAttribute), !description.isEmpty {
            fields.append("desc=\(quoted(description))")
        }
        if let help: String = attribute(element, kAXHelpAttribute), !help.isEmpty { fields.append("help=\(quoted(help))") }
        if let value = valueString(element) { fields.append("value=\(quoted(value))") }
        if let enabled: Bool = attribute(element, kAXEnabledAttribute), !enabled { fields.append("disabled") }
        if let frame = frame(of: element) {
            fields.append("frame=(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)))")
        }
        var actions: CFArray?
        if AXUIElementCopyActionNames(element, &actions) == .success, let names = actions as? [String], !names.isEmpty {
            fields.append("actions=\(names.joined(separator: ","))")
        }

        var text = String(repeating: "  ", count: depth) + fields.joined(separator: " ") + "\n"
        guard depth < Self.maxDepth else { return text }
        let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
        for child in children { text += describeTree(child, depth: depth + 1) }
        return text
    }

    private func valueString(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success, let value else {
            return nil
        }
        let text = (value as? String) ?? (value as? NSNumber)?.stringValue
        return text.map { String($0.prefix(80)) }
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue: AXValue = attribute(element, kAXPositionAttribute),
              let sizeValue: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position), AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\n", with: " ") + "\""
    }

    private func append(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}
