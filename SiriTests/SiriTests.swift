import SiriEvaluations
import Testing

// Asks the real Siri for things Display Assistant does, and checks it calls the right action.
//
// Needs a Mac with Apple Intelligence and Siri AI on, a monitor connected, and, while Siri AI is a developer
// preview, a development-signed build and the Xcode from developer.apple.com selected (see Intents.swift).
// The run takes over the screen and moves the monitor's brightness and volume; leave the Mac alone.
//
//   xcodebuild test -scheme SiriEval -destination 'platform=macOS,arch=arm64'
//
// The first request may make Siri ask whether it can use the app from now on; that run fails. Run it again.
// Requests name the app: it lives in the menu bar, so Siri never sees it as the app in front.

struct DisplayEvaluation: Evaluation {
    let name: String
    let dataset: SiriScenarioLoader

    func subject(from sample: SiriScenario) async throws -> SiriScenarioSubject {
        let subject = try await SiriService.run(scenario: sample)
        for (turn, asked) in zip(subject.siriTranscript.turns, sample.turns) {
            print("SIRI-ASKED: \(asked.utterance)")
            print("SIRI-REPLY: \(turn.response.value)")
            for call in turn.intentInvocations {
                print("SIRI-CALL: \(call.value.intent) \(call.value.arguments) \(call.value.outcome)")
            }
            if turn.intentInvocations.isEmpty { print("SIRI-CALL: none") }
        }
        return subject
    }

    var evaluators: Evaluators { SiriExpectationEvaluator() }

    func aggregateMetrics(using aggregator: inout MetricsAggregator) {
        Self.computeSiriMetrics(into: &aggregator)
    }
}

@Suite("Siri", .serialized)
struct SiriTests {
    static let app = IntentDefinitions(bundleIdentifier: "com.tajshaik.DisplayAssistant")
    static let setBrightness = app.intents["SetBrightnessIntent"]
    static let adjustBrightness = app.intents["AdjustBrightnessIntent"]
    static let getBrightness = app.intents["GetBrightnessIntent"]
    static let setVolume = app.intents["SetVolumeIntent"]
    static let adjustVolume = app.intents["AdjustVolumeIntent"]
    static let getVolume = app.intents["GetVolumeIntent"]
    static let setMute = app.intents["SetMuteIntent"]

    static let brightness = DisplayEvaluation(name: "Brightness", dataset: SiriScenarioLoader {
        SiriScenario { UserTurn("Make my monitor brighter with Display Assistant") { Calls { adjustBrightness } } }
        SiriScenario { UserTurn("Set my monitor's brightness to 40% with Display Assistant") { Calls { setBrightness } } }
        SiriScenario { UserTurn("What's my monitor's brightness in Display Assistant?") { Calls { getBrightness } } }
        // Picks the monitor entity by a property; "main" holds on any setup, unlike "left" or a model name.
        SiriScenario { UserTurn("Set the brightness of my main monitor to 60% with Display Assistant") { Calls { setBrightness } } }
    })

    static let sound = DisplayEvaluation(name: "Sound", dataset: SiriScenarioLoader {
        SiriScenario { UserTurn("Turn down my monitor's volume with Display Assistant") { Calls { adjustVolume } } }
        SiriScenario { UserTurn("Set my monitor's volume to 30% with Display Assistant") { Calls { setVolume } } }
        SiriScenario { UserTurn("How loud is my monitor in Display Assistant?") { Calls { getVolume } } }
        SiriScenario { UserTurn("Mute my monitor with Display Assistant") { Calls { setMute } } }
    })

    @Test("Brightness requests", .evaluates(brightness)) func brightnessRequests() {
        #expect(EvaluationContext.current.result.aggregateValue(.mean(of: .intentsAllPass)) == 1.0)
    }

    @Test("Volume and mute requests", .evaluates(sound)) func soundRequests() {
        #expect(EvaluationContext.current.result.aggregateValue(.mean(of: .intentsAllPass)) == 1.0)
    }
}
