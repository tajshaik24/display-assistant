import AppIntents

// Actions for Siri, Shortcuts and Spotlight. They run inside the app (launching it in the
// background if needed) and act on the DDC monitors, like the Control Center controls.
//
// The ones that conform to ToolIntent (below) are what Siri AI can call, from macOS 27.3. It picks one from the
// titles and descriptions, so those say what is controlled and in which units. Once an app has any tool,
// Siri ignores its App Shortcuts phrases; Spotlight still uses them. The fixed-level intents exist only
// for those phrases, so they aren't tools: to Siri they would just duplicate the ones that take a number.
//
// While Siri AI is a developer preview, Siri only calls the tools of a development-signed build, and only on a
// Mac whose selected Xcode (xcode-select -p) is the one from developer.apple.com: it rejects the Mac App Store
// Xcode, logging "[AppIntegration] … not admitted … xcode: false" at debug level. Release builds don't get them.

enum DisplayIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noDisplay(DisplayModel.Control)
    case noHDR
    case hdrFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noDisplay(.brightness): "No connected display supports brightness control."
        case .noDisplay(.volume): "No connected display supports volume control."
        case .noHDR: "No connected display supports HDR."
        case .hdrFailed: "macOS didn't switch HDR."
        }
    }
}

@MainActor
private func displays(supporting control: DisplayModel.Control) async throws -> [DisplayModel] {
    let store = DisplayStore.shared
    await store.waitUntilLoaded()
    let displays = store.commandTargets(for: control)
    guard !displays.isEmpty else { throw DisplayIntentError.noDisplay(control) }
    // Report and toggle from what the monitors say now, not what they said when the app last looked.
    for display in displays { await display.refresh() }
    return displays
}

@MainActor
private func set(_ control: DisplayModel.Control, toPercent percent: Int) async throws {
    let displays = try await displays(supporting: control)
    for display in displays { display.set(control, to: Double(percent) / 100) }
    HUD.shared.show(control, for: displays[0])
}

/// Moves `control` up or down on each display from where it is now, and returns the first one's new percentage.
@MainActor
private func adjust(_ control: DisplayModel.Control, _ direction: AdjustDirection, byPercent percent: Int) async throws -> Int {
    let displays = try await displays(supporting: control)
    let delta = Double(percent) / 100
    for display in displays { display.step(control, by: direction == .up ? delta : -delta) }
    HUD.shared.show(control, for: displays[0])
    return Int((displays[0].value(control) * 100).rounded())
}

@MainActor
private func percent(of control: DisplayModel.Control) async throws -> Int {
    Int((try await displays(supporting: control)[0].value(control) * 100).rounded())
}

struct SetBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Display Brightness"
    static let description = IntentDescription("Sets the screen brightness of the external display or monitor connected to this Mac to an exact percentage.")

    @Parameter(title: "Brightness", description: "The brightness to set, as a percentage from 0 to 100.", inclusiveRange: (0, 100), requestValueDialog: "What brightness, from 0 to 100?")
    var percent: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Set display brightness to \(\.$percent)%")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await set(.brightness, toPercent: percent)
        return .result(dialog: "Display brightness set to \(percent)%.")
    }
}

struct SetVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Display Volume"
    static let description = IntentDescription("Sets the speaker volume of the external display or monitor connected to this Mac to an exact percentage.")

    @Parameter(title: "Volume", description: "The volume to set, as a percentage from 0 to 100.", inclusiveRange: (0, 100), requestValueDialog: "What volume, from 0 to 100?")
    var percent: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Set display volume to \(\.$percent)%")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await set(.volume, toPercent: percent)
        return .result(dialog: "Display volume set to \(percent)%.")
    }
}

enum MuteAction: String, AppEnum {
    case mute, unmute, toggle

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mute Action"
    static let caseDisplayRepresentations: [MuteAction: DisplayRepresentation] = [
        .mute: "Mute", .unmute: "Unmute", .toggle: "Toggle Mute",
    ]
}

struct SetMuteIntent: AppIntent {
    static let title: LocalizedStringResource = "Mute Display"
    static let description = IntentDescription("Mutes or unmutes the speakers of the external display or monitor connected to this Mac.")

    @Parameter(title: "Action", description: "Whether to mute, unmute, or switch between the two.", default: .toggle)
    var action: MuteAction

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) display sound")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let displays = try await displays(supporting: .volume)
        let muted = switch action {
        case .mute: true
        case .unmute: false
        case .toggle: !displays[0].isMuted
        }
        for display in displays { display.setMuted(muted) }
        HUD.shared.show(.volume, for: displays[0])
        return .result(dialog: muted ? "Display muted." : "Display unmuted.")
    }
}

struct SetHDRIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Display HDR"
    static let description = IntentDescription("Turns High Dynamic Range (HDR) on or off for the displays connected to this Mac that support it.")

    @Parameter(title: "Action", description: "Whether to turn HDR on, off, or switch between the two.", default: .toggle)
    var action: HDRAction

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) display HDR")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = DisplayStore.shared
        await store.waitUntilLoaded()
        let displays = store.displays.filter(\.supportsHDR)
        guard !displays.isEmpty else { throw DisplayIntentError.noHDR }
        let enabled = switch action {
        case .turnOn: true
        case .turnOff: false
        case .toggle: !displays[0].isHDREnabled
        }
        let switched = displays.map { $0.setHDR(enabled) }
        guard switched.contains(true) else { throw DisplayIntentError.hdrFailed }
        return .result(dialog: enabled ? "HDR turned on." : "HDR turned off.")
    }
}

enum HDRAction: String, AppEnum {
    case turnOn, turnOff, toggle

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "HDR Action"
    static let caseDisplayRepresentations: [HDRAction: DisplayRepresentation] = [
        .turnOn: "Turn On", .turnOff: "Turn Off", .toggle: "Toggle",
    ]
}

struct GetBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Display Brightness"
    static let description = IntentDescription("Returns the current screen brightness of the external display or monitor, as a percentage from 0 to 100.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let value = try await percent(of: .brightness)
        return .result(value: value, dialog: "Display brightness is \(value)%.")
    }
}

struct GetVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Display Volume"
    static let description = IntentDescription("Returns the current speaker volume of the external display or monitor, as a percentage from 0 to 100.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let value = try await percent(of: .volume)
        return .result(value: value, dialog: "Display volume is \(value)%.")
    }
}

// MARK: - Levels and steps

// Siri phrases can include a choice from a fixed list but not a number, so these are what let a level or
// a direction be said in one sentence, without a follow-up question.

enum DisplayLevel: Int, AppEnum {
    case quarter = 25, half = 50, threeQuarters = 75, maximum = 100

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Level"
    static let caseDisplayRepresentations: [DisplayLevel: DisplayRepresentation] = [
        .quarter: DisplayRepresentation(title: "25%", synonyms: ["25 percent", "a quarter"]),
        .half: DisplayRepresentation(title: "50%", synonyms: ["50 percent", "half"]),
        .threeQuarters: DisplayRepresentation(title: "75%", synonyms: ["75 percent", "three quarters"]),
        .maximum: DisplayRepresentation(title: "Maximum", synonyms: ["max", "full", "100 percent"]),
    ]
}

enum AdjustDirection: String, AppEnum {
    case up, down

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Direction"
    static let caseDisplayRepresentations: [AdjustDirection: DisplayRepresentation] = [.up: "Up", .down: "Down"]
}

struct SetBrightnessLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Display Brightness Level"
    static let description = IntentDescription("Sets the brightness of your external display to 25%, 50%, 75% or maximum.")

    @Parameter(title: "Level")
    var level: DisplayLevel

    static var parameterSummary: some ParameterSummary {
        Summary("Set display brightness level to \(\.$level)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await set(.brightness, toPercent: level.rawValue)
        return .result(dialog: "Display brightness set to \(level.rawValue)%.")
    }
}

struct AdjustBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Display Brightness"
    static let description = IntentDescription("Turns the screen brightness of the external display or monitor connected to this Mac up or down from where it is now. Use for requests to make the screen brighter or dimmer.")

    @Parameter(title: "Direction", description: "Whether to turn the brightness up or down.")
    var direction: AdjustDirection

    @Parameter(title: "Amount", description: "How far to move it, in percentage points from 1 to 100. Leave at 10 unless an amount is given.", default: 10, inclusiveRange: (1, 100))
    var amount: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Turn \(\.$direction) display brightness by \(\.$amount)%")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let percent = try await adjust(.brightness, direction, byPercent: amount)
        return .result(dialog: "Display brightness set to \(percent)%.")
    }
}

struct SetVolumeLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Display Volume Level"
    static let description = IntentDescription("Sets the speaker volume of your external display to 25%, 50%, 75% or maximum.")

    @Parameter(title: "Level")
    var level: DisplayLevel

    static var parameterSummary: some ParameterSummary {
        Summary("Set display volume level to \(\.$level)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await set(.volume, toPercent: level.rawValue)
        return .result(dialog: "Display volume set to \(level.rawValue)%.")
    }
}

struct AdjustVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Display Volume"
    static let description = IntentDescription("Turns the speaker volume of the external display or monitor connected to this Mac up or down from where it is now. Use for requests to make it louder or quieter.")

    @Parameter(title: "Direction", description: "Whether to turn the volume up or down.")
    var direction: AdjustDirection

    @Parameter(title: "Amount", description: "How far to move it, in percentage points from 1 to 100. Leave at 10 unless an amount is given.", default: 10, inclusiveRange: (1, 100))
    var amount: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Turn \(\.$direction) display volume by \(\.$amount)%")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let percent = try await adjust(.volume, direction, byPercent: amount)
        return .result(dialog: "Display volume set to \(percent)%.")
    }
}

// MARK: - Siri tools

// Declared here rather than with `@AppIntent(.tool)`, which can't be used on types that also run on macOS 26.

@available(macOS 27.3, *)
extension SetBrightnessIntent: ToolIntent {}

@available(macOS 27.3, *)
extension AdjustBrightnessIntent: ToolIntent {}

@available(macOS 27.3, *)
extension GetBrightnessIntent: ToolIntent {}

@available(macOS 27.3, *)
extension SetVolumeIntent: ToolIntent {}

@available(macOS 27.3, *)
extension AdjustVolumeIntent: ToolIntent {}

@available(macOS 27.3, *)
extension GetVolumeIntent: ToolIntent {}

@available(macOS 27.3, *)
extension SetMuteIntent: ToolIntent {}

@available(macOS 27.3, *)
extension SetHDRIntent: ToolIntent {}

struct DisplayShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .blue

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SetBrightnessIntent(),
            phrases: ["Set brightness with \(.applicationName)", "Set display brightness with \(.applicationName)"],
            shortTitle: "Set Brightness",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: SetVolumeIntent(),
            phrases: ["Set volume with \(.applicationName)", "Set display volume with \(.applicationName)"],
            shortTitle: "Set Volume",
            systemImageName: "speaker.wave.2.fill"
        )
        AppShortcut(
            intent: SetMuteIntent(),
            phrases: ["\(\.$action) sound with \(.applicationName)", "Mute display with \(.applicationName)"],
            shortTitle: "Mute Display",
            systemImageName: "speaker.slash.fill"
        )
        AppShortcut(
            intent: SetHDRIntent(),
            phrases: ["\(\.$action) HDR with \(.applicationName)", "Toggle HDR with \(.applicationName)"],
            shortTitle: "Set HDR",
            systemImageName: "sparkles.tv"
        )
        AppShortcut(
            intent: GetBrightnessIntent(),
            phrases: ["Get brightness with \(.applicationName)", "What's my display brightness in \(.applicationName)"],
            shortTitle: "Get Brightness",
            systemImageName: "sun.min"
        )
        AppShortcut(
            intent: AdjustBrightnessIntent(),
            phrases: [
                "Turn \(\.$direction) brightness with \(.applicationName)",
                "Turn brightness \(\.$direction) with \(.applicationName)",
                "Turn \(\.$direction) display brightness with \(.applicationName)",
            ],
            shortTitle: "Adjust Brightness",
            systemImageName: "sun.max"
        )
        AppShortcut(
            intent: SetBrightnessLevelIntent(),
            phrases: [
                "Set brightness to \(\.$level) with \(.applicationName)",
                "Set display brightness to \(\.$level) with \(.applicationName)",
            ],
            shortTitle: "Brightness Level",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: AdjustVolumeIntent(),
            phrases: [
                "Turn \(\.$direction) volume with \(.applicationName)",
                "Turn volume \(\.$direction) with \(.applicationName)",
                "Turn \(\.$direction) display volume with \(.applicationName)",
            ],
            shortTitle: "Adjust Volume",
            systemImageName: "speaker.wave.3"
        )
        AppShortcut(
            intent: SetVolumeLevelIntent(),
            phrases: [
                "Set volume to \(\.$level) with \(.applicationName)",
                "Set display volume to \(\.$level) with \(.applicationName)",
            ],
            shortTitle: "Volume Level",
            systemImageName: "speaker.wave.2.fill"
        )
    }
}
