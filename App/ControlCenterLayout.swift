import AppKit
import OSLog

/// Swaps Apple's Sound module in Control Center for the app's Display Sound tile, at the same place and
/// size, and back again.
///
/// Control Center keeps its layout in two preferences: the grid of modules and controls
/// (`com.apple.controlcenter.bentoboxes`, per host) and the list of app controls it shows
/// (`ControlCenterDisplayableChronoControlsProviderConfiguration` in `com.apple.controlcenter`). The swap
/// puts the tile's entry where Sound's was in both, keeps what it replaced to undo it exactly, and
/// restarts Control Center, which only reads them at launch. Undone when the app quits.
@MainActor
enum ControlCenterLayout {
    enum Failure: LocalizedError {
        case unreadable, noSoundModule, notReplaced

        var errorDescription: String? {
            switch self {
            case .unreadable: "Control Center's layout couldn't be read."
            case .noSoundModule: "Apple's Sound module isn't in Control Center."
            case .notReplaced: "Sound isn't replaced in Control Center."
            }
        }
    }

    static let didChange = Notification.Name("ControlCenterLayout.didChange")

    private static let log = Logger(subsystem: "com.tajshaik.DisplayAssistant", category: "ControlCenterLayout")
    private static let gridDomain = "com.apple.controlcenter.bentoboxes" as CFString
    private static let gridKey = "boxes" as CFString
    private static let controlsDomain = "com.apple.controlcenter" as CFString
    private static let controlsKey = "ControlCenterDisplayableChronoControlsProviderConfiguration" as CFString
    /// What the swap replaced: Sound's instance ID and the tile's, to put Sound back exactly.
    private static let swapKey = "controlCenterSoundSwap"

    private struct Swap: Codable {
        let soundID: String
        let tileID: String
    }

    private static var swap: Swap? {
        get { UserDefaults.standard.data(forKey: swapKey).flatMap { try? JSONDecoder().decode(Swap.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: swapKey) }
    }

    static var isSoundReplaced: Bool { swap != nil }

    /// Whether the user wants Sound replaced: kept while the app isn't running, when Sound is back.
    static let wantedKey = "replacesSoundInControlCenter"
    static var isWanted: Bool {
        get { UserDefaults.standard.bool(forKey: wantedKey) }
        set { UserDefaults.standard.set(newValue, forKey: wantedKey) }
    }

    /// Swaps Sound out at launch if the user wants it, and puts it back when the app quits.
    static func start() {
        if isWanted, !isSoundReplaced {
            do { try replaceSound() } catch { log.error("Replacing Sound at launch failed: \(error.localizedDescription, privacy: .public)") }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard isSoundReplaced else { return }
                try? restoreSound(keepWanted: true)
            }
        }
    }

    // MARK: - Swapping

    static func replaceSound() throws {
        isWanted = true
        guard swap == nil else { return }
        try backUp()
        var layout = try GridLayout.read()
        guard let soundID = layout.placedModuleID(named: "Sound") else { throw Failure.noSoundModule }
        let tileID = UUID().uuidString
        layout.replace(soundID, with: tileID, asControl: true)

        var controls = try readControls()
        controls.append(tileEntry(id: tileID))
        try layout.write()
        try writeControls(controls)
        swap = Swap(soundID: soundID, tileID: tileID)
        log.notice("Replaced Sound \(soundID, privacy: .public) with tile \(tileID, privacy: .public)")
        restartControlCenter()
    }

    /// Puts Apple's Sound back. `keepWanted` is for quitting: Sound is swapped out again at next launch.
    static func restoreSound(keepWanted: Bool = false) throws {
        if !keepWanted { isWanted = false }
        guard let swap else { throw Failure.notReplaced }
        var layout = try GridLayout.read()
        // Wherever the user has since moved the tile, Sound goes back there; if they removed it, Sound
        // stays out, as they left it.
        layout.replace(swap.tileID, with: swap.soundID, asControl: false)
        var controls = try readControls()
        controls.removeAll { ($0["Identifier"] as? [String])?.contains(swap.tileID) == true }
        try layout.write()
        try writeControls(controls)
        self.swap = nil
        log.notice("Put Sound \(swap.soundID, privacy: .public) back")
        restartControlCenter()
    }

    /// Control Center reads its layout only at launch; macOS starts it again at once.
    private static func restartControlCenter() {
        CFPreferencesAppSynchronize(gridDomain)
        CFPreferencesAppSynchronize(controlsDomain)
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter") {
            app.forceTerminate()
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// A copy of both preferences as they were before the first swap, in case anything goes wrong.
    private static func backUp() throws {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Display Assistant", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("ControlCenterLayoutBackup.plist")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        var backup: [String: Any] = [:]
        if let grid = CFPreferencesCopyValue(gridKey, gridDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) {
            backup["boxes"] = grid
        }
        if let controls = CFPreferencesCopyAppValue(controlsKey, controlsDomain) { backup["controls"] = controls }
        try PropertyListSerialization.data(fromPropertyList: backup, format: .binary, options: 0).write(to: file)
    }

    // MARK: - The app controls list

    private static func readControls() throws -> [[String: Any]] {
        guard let data = CFPreferencesCopyAppValue(controlsKey, controlsDomain) as? Data else { return [] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        return object["Controls"] as? [[String: Any]] ?? []
    }

    private static func writeControls(_ controls: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["Controls": controls], options: .withoutEscapingSlashes)
        CFPreferencesSetAppValue(controlsKey, data as CFData, controlsDomain)
    }

    /// The tile's entry, as Control Center writes one when a control is added in Edit Controls.
    private static func tileEntry(id: String) -> [String: Any] {
        let identity = ControlIdentity(
            kind: Shared.soundModuleKind,
            extensionBundleIdentifier: "com.tajshaik.DisplayAssistant.Controls",
            containerBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.tajshaik.DisplayAssistant"
        )
        return [
            "ControlDescription": "A Sound module with a working slider for your display and a slider for each app.",
            "ControlType": 2, // A button.
            "Identifier": [id],
            "ControlIdentity": identity.archived.base64EncodedString(),
            "OverrideSizeForMenuBar": false,
            "ControlSize": 0,
            "DisplayName": "Display Sound",
            "PromptsForUserConfiguration": false,
        ]
    }
}

// MARK: - The grid

/// Control Center's grid: where each module and control sits and at what size, and which instance IDs
/// are modules (with their kind) and which are app controls.
private struct GridLayout {
    private var boxes: [[String: Any]]
    private var displayables: [String: Any]
    private var modules: [[String: Any]]
    private var controls: [[String: Any]]

    private static let domain = "com.apple.controlcenter.bentoboxes" as CFString
    private static let key = "boxes" as CFString

    static func read() throws -> GridLayout {
        guard let data = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? Data,
              let boxes = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let encoded = boxes.first?["displayablesData"] as? String,
              let displayablesData = Data(base64Encoded: encoded),
              let displayables = try PropertyListSerialization.propertyList(from: displayablesData, format: nil) as? [String: Any]
        else { throw ControlCenterLayout.Failure.unreadable }
        return GridLayout(
            boxes: boxes,
            displayables: displayables,
            modules: Self.nested(displayables["modules"]),
            controls: Self.nested(displayables["chronoControls"])
        )
    }

    /// Modules and controls are each a property list of their own inside the displayables.
    private static func nested(_ value: Any?) -> [[String: Any]] {
        guard let data = value as? Data,
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return [] }
        return list
    }

    private var elements: [[String: Any]] {
        get { (boxes.first?["grid"] as? [String: Any])?["elements"] as? [[String: Any]] ?? [] }
        set {
            guard var grid = boxes.first?["grid"] as? [String: Any] else { return }
            grid["elements"] = newValue
            boxes[0]["grid"] = grid
        }
    }

    private static func id(of item: [String: Any]) -> String? {
        (item["id"] as? [String: Any])?["rawValue"] as? String
    }

    /// The instance ID of the module of that kind that's in the grid (others are past ones, kept by Control Center).
    func placedModuleID(named name: String) -> String? {
        let ids = Set(modules.filter { $0["moduleId"] as? String == name }.compactMap(Self.id(of:)))
        return elements.compactMap(Self.id(of:)).first(where: ids.contains)
    }

    /// Puts `newID` in the grid where `oldID` is, at its size. The tile becomes an app control; Sound,
    /// already a known module, needs only its place back.
    mutating func replace(_ oldID: String, with newID: String, asControl: Bool) {
        elements = elements.map { element in
            guard Self.id(of: element) == oldID else { return element }
            var element = element
            element["id"] = ["rawValue": newID]
            return element
        }
        var instanceIDs = displayables["instanceIds"] as? [[String: Any]] ?? []
        if asControl {
            instanceIDs.append(["rawValue": newID])
            controls.append(["rawValue": newID])
        } else {
            instanceIDs.removeAll { $0["rawValue"] as? String == oldID }
            controls.removeAll { $0["rawValue"] as? String == oldID }
            if !instanceIDs.contains(where: { $0["rawValue"] as? String == newID }) {
                instanceIDs.append(["rawValue": newID])
            }
        }
        displayables["instanceIds"] = instanceIDs
    }

    func write() throws {
        var displayables = displayables
        displayables["modules"] = try PropertyListSerialization.data(fromPropertyList: modules, format: .binary, options: 0)
        displayables["chronoControls"] = try PropertyListSerialization.data(fromPropertyList: controls, format: .binary, options: 0)
        var boxes = boxes
        boxes[0]["displayablesData"] = try PropertyListSerialization.data(fromPropertyList: displayables, format: .binary, options: 0)
            .base64EncodedString()
        let data = try JSONSerialization.data(withJSONObject: boxes, options: .withoutEscapingSlashes)
        CFPreferencesSetValue(Self.key, data as CFData, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
}

// MARK: - Control identity

/// Archived as Control Center archives its own `CHSControlIdentity`: which extension, which app and
/// which kind of control.
@objc(DAControlIdentity)
private final class ControlIdentity: NSObject, NSSecureCoding {
    static let supportsSecureCoding = true

    let kind: String
    let extensionIdentity: ExtensionIdentity

    init(kind: String, extensionBundleIdentifier: String, containerBundleIdentifier: String) {
        self.kind = kind
        extensionIdentity = ExtensionIdentity(extensionBundleIdentifier: extensionBundleIdentifier, containerBundleIdentifier: containerBundleIdentifier)
    }

    required init?(coder: NSCoder) { nil }

    func encode(with coder: NSCoder) {
        coder.encode(nil as NSObject?, forKey: "intentRef")
        coder.encode(kind as NSString, forKey: "kind")
        coder.encode(extensionIdentity, forKey: "extId")
    }

    var archived: Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.setClassName("CHSControlIdentity", for: ControlIdentity.self)
        archiver.setClassName("CHSExtensionIdentity", for: ExtensionIdentity.self)
        archiver.encode(self, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        // Renamed classes are written without their class chain, which Apple's archives carry; add it.
        guard var archive = try? PropertyListSerialization.propertyList(from: archiver.encodedData, format: nil) as? [String: Any],
              var objects = archive["$objects"] as? [Any] else { return archiver.encodedData }
        for (index, object) in objects.enumerated() {
            guard var description = object as? [String: Any], let name = description["$classname"] as? String,
                  description["$classes"] == nil else { continue }
            description["$classes"] = [name, "NSObject"]
            objects[index] = description
        }
        archive["$objects"] = objects
        return (try? PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)) ?? archiver.encodedData
    }
}

@objc(DAExtensionIdentity)
private final class ExtensionIdentity: NSObject, NSSecureCoding {
    static let supportsSecureCoding = true

    let extensionBundleIdentifier: String
    let containerBundleIdentifier: String

    init(extensionBundleIdentifier: String, containerBundleIdentifier: String) {
        self.extensionBundleIdentifier = extensionBundleIdentifier
        self.containerBundleIdentifier = containerBundleIdentifier
    }

    required init?(coder: NSCoder) { nil }

    func encode(with coder: NSCoder) {
        coder.encode(nil as NSObject?, forKey: "deviceIdentifier")
        coder.encode(containerBundleIdentifier as NSString, forKey: "containerBundleIdentifier")
        coder.encode(extensionBundleIdentifier as NSString, forKey: "extensionBundleIdentifier")
    }
}
