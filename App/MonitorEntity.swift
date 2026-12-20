import AppIntents
import AppKit
import DisplayKit

/// A connected display, so Siri, Shortcuts and Spotlight can act on one of them: "dim the left monitor",
/// "mute the LG". Its position and orientation come from the arrangement in System Settings > Displays and
/// are worked out each time, since they change when displays are moved or unplugged.
struct MonitorEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Monitor",
        synonyms: ["Display", "Screen"]
    )
    static let defaultQuery = MonitorQuery()

    /// The display's UUID, which survives reconnecting and sleep, unlike its CGDirectDisplayID.
    let id: String

    // Property descriptions for Siri need macOS 27.3 and the app runs on 26, so the titles carry the
    // meaning; the Monitor parameter's description on each action spells out how to pick one.

    @Property(title: "Name")
    var name: String

    @Property(title: "Position")
    var position: String

    @Property(title: "Vertical")
    var isVertical: Bool

    @Property(title: "Main Display")
    var isMain: Bool

    @Property(title: "Built-in")
    var isBuiltIn: Bool

    var displayRepresentation: DisplayRepresentation {
        let details = [position, isVertical ? "Vertical" : ""].filter { !$0.isEmpty }
        return DisplayRepresentation(
            title: "\(name)",
            subtitle: details.isEmpty ? nil : "\(details.joined(separator: ", "))"
        )
    }

    init(id: String, name: String, position: String, isVertical: Bool, isMain: Bool, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.position = position
        self.isVertical = isVertical
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
    }
}

struct MonitorQuery: EnumerableEntityQuery {
    @MainActor
    func allEntities() async throws -> [MonitorEntity] {
        await DisplayStore.shared.waitUntilLoaded()
        return Monitors.entities()
    }

    @MainActor
    func entities(for identifiers: [MonitorEntity.ID]) async throws -> [MonitorEntity] {
        await DisplayStore.shared.waitUntilLoaded()
        let connected = Monitors.entities()
        // A display that isn't connected still resolves, under its last name, so the action can say so
        // instead of failing with a generic error.
        return identifiers.map { id in
            connected.first { $0.id == id }
                ?? MonitorEntity(id: id, name: Monitors.lastName(of: id) ?? "That display", position: "",
                                 isVertical: false, isMain: false, isBuiltIn: false)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [MonitorEntity] {
        try await allEntities()
    }
}

@MainActor
enum Monitors {
    private static let namesKey = "MonitorNames"

    static func stableID(of id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) as String?
        else { return "display-\(id)" }
        return string
    }

    /// An entity for each display the app knows, placed among every active display (including ones it
    /// can't control, so "left" means left on the desk as macOS has it). Mirrors count once.
    static func entities() -> [MonitorEntity] {
        let displays = DisplayStore.shared.displays
        let arranged = activeDisplays()
        let positions = DisplayPosition.positions(of: arranged.map(CGDisplayBounds))
        var names = UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]
        let entities = displays.map { display -> MonitorEntity in
            let id = stableID(of: display.id)
            names[id] = display.name
            let index = arranged.firstIndex(of: primary(of: display.id))
            let rotation = Int(CGDisplayRotation(display.id))
            return MonitorEntity(
                id: id,
                name: display.name,
                position: index.flatMap { positions[$0] }.map(\.title) ?? "",
                isVertical: rotation == 90 || rotation == 270,
                isMain: CGDisplayIsMain(display.id) != 0,
                isBuiltIn: display.isBuiltIn
            )
        }
        UserDefaults.standard.set(names, forKey: namesKey)
        return entities
    }

    static func display(for entity: MonitorEntity) -> DisplayModel? {
        DisplayStore.shared.displays.first { stableID(of: $0.id) == entity.id }
    }

    static func entity(for display: DisplayModel) -> MonitorEntity? {
        let id = stableID(of: display.id)
        return entities().first { $0.id == id }
    }

    static func lastName(of id: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String])?[id]
    }

    private static func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
    }

    /// The display a mirror copies, or the display itself.
    private static func primary(of id: CGDirectDisplayID) -> CGDirectDisplayID {
        let source = CGDisplayMirrorsDisplay(id)
        return source == kCGNullDirectDisplay ? id : source
    }
}

private extension DisplayPosition {
    var title: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .middle: "Middle"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }
}
