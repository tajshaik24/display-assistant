import Foundation

/// Names people give their displays in Settings, keyed by the display's UUID so a name stays with its
/// monitor across reconnecting and sleep. The model name macOS reports stays `DisplayModel.name`: it is
/// what matches a display to its sound output and to Control Center's sliders, so it never changes.
@MainActor
final class DisplayNames: ObservableObject {
    static let shared = DisplayNames()
    static let key = "DisplayNames"

    @Published private(set) var names: [String: String]
    private var observation: NSKeyValueObservation?

    private init() {
        names = Self.stored()
        // Also picks up changes made outside the app (`defaults write`, the tests).
        observation = UserDefaults.standard.observe(\.DisplayNames) { _, _ in
            Task { @MainActor in DisplayNames.shared.reload() }
        }
    }

    /// The name to show for a display, or nil to use its model name.
    func name(for uuid: String) -> String? {
        let trimmed = names[uuid]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What was typed for a display, spaces and all, so editing in Settings isn't fought by trimming.
    func typedName(for uuid: String) -> String { names[uuid] ?? "" }

    /// Sets the name for a display; a blank name goes back to the model name.
    func setName(_ name: String, for uuid: String) {
        var updated = names
        updated[uuid] = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
        guard updated != names else { return }
        names = updated
        UserDefaults.standard.set(updated, forKey: Self.key)
    }

    private func reload() {
        let stored = Self.stored()
        if stored != names { names = stored }
    }

    private static func stored() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }
}

private extension UserDefaults {
    /// Named exactly like the defaults key: that is what lets key-value observing see changes to it.
    @objc dynamic var DisplayNames: [String: Any]? { dictionary(forKey: "DisplayNames") }
}
