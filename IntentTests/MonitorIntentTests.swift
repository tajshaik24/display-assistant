import AppIntentsTesting
import Foundation
import Testing

// Runs the app's actions the way Shortcuts and Siri do, against the installed Display Assistant and the
// monitors connected to this Mac. Install the build first (./build-app.sh release --install), keep a monitor
// connected, then:
//
//   xcodebuild test -scheme IntentTests -destination 'platform=macOS,arch=arm64'
//
// It changes the monitor's brightness and volume while it runs and puts them back afterwards.

private let app = IntentDefinitions(bundleIdentifier: "com.tajshaik.DisplayAssistant")
private let monitors = app.entities["MonitorEntity"]

private func monitor() async throws -> AnyAppEntity {
    try #require(try await monitors.allEntities().first, "No monitor connected")
}

private func run(_ intent: String, _ arguments: KeyValuePairs<String, (any IntentValueExpressing)?>) async throws -> ResolvedIntentResult {
    var made = app.intents[intent].makeIntent()
    for (name, value) in arguments { made[dynamicMember: name] = value }
    return try await made.run()
}

private func percent(_ control: String, on monitor: AnyAppEntity? = nil) async throws -> Int {
    try await run("Get\(control)Intent", ["monitor": monitor]).value
}

/// Runs `body`, then puts `control` back where it was, even if `body` fails.
private func restoring(_ control: String, on monitor: AnyAppEntity, _ body: () async throws -> Void) async throws {
    let before = try await percent(control, on: monitor)
    do { try await body() } catch {
        _ = try? await run("Set\(control)Intent", ["percent": before, "monitor": monitor])
        throw error
    }
    try await run("Set\(control)Intent", ["percent": before, "monitor": monitor])
}

/// Whether the error is the one an action reports, by its message.
private func says(_ error: any Error, _ text: String) -> Bool {
    "\(error)".contains(text) || error.localizedDescription.contains(text)
}

@Suite("Monitor actions", .serialized)
struct MonitorIntentTests {
    @Test("Each connected monitor is listed with its name and place")
    func listsMonitors() async throws {
        let all = try await monitors.allEntities()
        try #require(!all.isEmpty, "No monitor connected")
        for entity in all {
            let name: String = try entity.name
            let position: String = try entity.position
            #expect(!name.isEmpty)
            if all.count == 1 {
                #expect(position.isEmpty, "A display on its own has no position")
            } else {
                #expect(["Left", "Right", "Middle", "Top", "Bottom"].contains(position))
            }
        }
        #expect(all.filter { (try? $0.isMain) == true }.count <= 1)
    }

    @Test("A monitor is found again by its identifier")
    func resolvesByIdentifier() async throws {
        let entity = try await monitor()
        let again = try await monitors.entities(identifiers: [entity.identifier.instanceIdentifier])
        let name: String = try entity.name
        let againName: String = try #require(again.first).name
        #expect(againName == name)
    }

    @Test("Setting brightness on a chosen monitor changes that monitor")
    func setsBrightnessOnMonitor() async throws {
        let entity = try await monitor()
        try await restoring("Brightness", on: entity) {
            for target in [30, 70] {
                try await run("SetBrightnessIntent", ["percent": target, "monitor": entity])
                let now = try await percent("Brightness", on: entity)
                #expect(abs(now - target) <= 1, "Asked for \(target)%, monitor reports \(now)%")
            }
        }
    }

    @Test("Turning brightness up on a chosen monitor moves it by the amount")
    func adjustsBrightnessOnMonitor() async throws {
        let entity = try await monitor()
        let up = app.enums["AdjustDirection"].makeCase("up")
        try await restoring("Brightness", on: entity) {
            try await run("SetBrightnessIntent", ["percent": 40, "monitor": entity])
            let result = try await run("AdjustBrightnessIntent", ["direction": up, "amount": 20, "monitor": entity])
            _ = result
            let now = try await percent("Brightness", on: entity)
            #expect(abs(now - 60) <= 1, "40% turned up by 20 should be 60%, monitor reports \(now)%")
        }
    }

    @Test("With no monitor chosen, actions still work as before")
    func worksWithoutMonitor() async throws {
        let entity = try await monitor()
        try await restoring("Brightness", on: entity) {
            try await run("SetBrightnessIntent", ["percent": 50])
            let all = try await monitors.allEntities()
            if all.count == 1 {
                #expect(abs(try await percent("Brightness", on: entity) - 50) <= 1)
            }
            #expect(abs(try await percent("Brightness") - 50) <= 1)
        }
    }

    @Test("Volume on a chosen monitor, when it has speakers")
    func setsVolumeOnMonitor() async throws {
        let entity = try await monitor()
        let before: Int
        do { before = try await percent("Volume", on: entity) } catch where says(error, "doesn't support volume control") {
            return  // No speakers on this monitor: the error above is the right answer.
        }
        do {
            try await run("SetVolumeIntent", ["percent": 20, "monitor": entity])
            #expect(abs(try await percent("Volume", on: entity) - 20) <= 1)
        } catch {
            _ = try? await run("SetVolumeIntent", ["percent": before, "monitor": entity])
            throw error
        }
        try await run("SetVolumeIntent", ["percent": before, "monitor": entity])
    }

    @Test("A monitor that isn't connected is named in the error, and nothing else changes")
    func disconnectedMonitorFails() async throws {
        let entity = try await monitor()
        let before = try await percent("Brightness", on: entity)
        let gone = monitors.makeReference(identifier: "00000000-0000-0000-0000-000000000000")
        do {
            try await run("SetBrightnessIntent", ["percent": before > 50 ? 10 : 90, "monitor": gone])
            Issue.record("Setting brightness on a missing monitor should fail")
        } catch {
            #expect(says(error, "isn't connected"), "Unexpected error: \(error)")
        }
        #expect(try await percent("Brightness", on: entity) == before)
    }

    @Test("A renamed monitor shows its new name, keeps its model name, and still works")
    func renamedMonitor() async throws {
        let entity = try await monitor()
        let id = entity.identifier.instanceIdentifier
        let model: String = try entity.model
        // The panel stores names here and the app watches it, so writing it is the same as renaming there.
        let defaults = try #require(UserDefaults(suiteName: "com.tajshaik.DisplayAssistant"))
        let before = defaults.dictionary(forKey: "DisplayNames")
        defer {
            if let before { defaults.set(before, forKey: "DisplayNames") } else { defaults.removeObject(forKey: "DisplayNames") }
        }

        var names = before ?? [:]
        names[id] = "  Test Desk "
        defaults.set(names, forKey: "DisplayNames")
        let renamed = try await waitForName(of: id) { $0 == "Test Desk" }
        #expect(try renamed.model == model, "The model name stays available")
        try await restoring("Brightness", on: renamed) {
            try await run("SetBrightnessIntent", ["percent": 35, "monitor": renamed])
            #expect(abs(try await percent("Brightness", on: renamed) - 35) <= 1)
        }

        names[id] = "   "
        defaults.set(names, forKey: "DisplayNames")
        _ = try await waitForName(of: id) { $0 == model }
    }
}

/// Polls the app's monitors until the one with `id` has a name `matching`, for up to 5 seconds.
private func waitForName(of id: String, matching: (String) -> Bool) async throws -> AnyAppEntity {
    var last = ""
    for _ in 0..<25 {
        if let entity = try await monitors.allEntities().first(where: { $0.identifier.instanceIdentifier == id }) {
            last = try entity.name
            if matching(last) { return entity }
        }
        try await Task.sleep(for: .milliseconds(200))
    }
    Issue.record("The monitor's name stayed \"\(last)\"")
    throw CancellationError()
}

