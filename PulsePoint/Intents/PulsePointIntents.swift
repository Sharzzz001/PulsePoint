import AppIntents
import Foundation

struct SpeakHeartRateIntent: AppIntent {
    static let title: LocalizedStringResource = "Speak Current Heart Rate"
    static let description = IntentDescription("Announces your current PulsePoint heart rate and training zone.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Speak via PulsePoint Audio (for Action Button)", default: false)
    var speakInApp: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let coordinator = TrackingCoordinator.shared
        let phrase = coordinator.speakCurrentHeartRate(
            source: .shortcut,
            speakAloud: speakInApp
        )
        if speakInApp {
            return .result(dialog: IntentDialog(stringLiteral: ""))
        }
        return .result(dialog: IntentDialog(stringLiteral: phrase))
    }
}

struct StartActivityModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Start PulsePoint Activity Mode"
    static let description = IntentDescription("Starts Activity Mode to announce heart rate cues alongside Runna or other running apps.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let coordinator = TrackingCoordinator.shared
        if !coordinator.isSessionRunning {
            coordinator.startSession(mode: .activity)
            return .result(dialog: "PulsePoint Activity Mode started.")
        }
        return .result(dialog: "PulsePoint is already tracking.")
    }
}

struct StartRestModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Start PulsePoint Rest Mode"
    static let description = IntentDescription("Starts continuous resting heart rate monitoring.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let coordinator = TrackingCoordinator.shared
        if !coordinator.isSessionRunning {
            coordinator.startSession(mode: .rest)
            return .result(dialog: "PulsePoint Rest Mode started.")
        }
        return .result(dialog: "PulsePoint is already tracking.")
    }
}

struct StopTrackingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop PulsePoint Tracking"
    static let description = IntentDescription("Stops the active PulsePoint Activity or Rest session and saves results.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let coordinator = TrackingCoordinator.shared
        if coordinator.isSessionRunning {
            await coordinator.stopSession()
            return .result(dialog: "PulsePoint session stopped and saved.")
        }
        return .result(dialog: "No active PulsePoint session.")
    }
}

struct PulsePointShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SpeakHeartRateIntent(),
            phrases: [
                "Check heart rate in \(.applicationName)",
                "Speak heart rate with \(.applicationName)",
                "What is my heart rate in \(.applicationName)"
            ],
            shortTitle: "Speak Heart Rate",
            systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: StartActivityModeIntent(),
            phrases: [
                "Start activity mode in \(.applicationName)",
                "Start running cues in \(.applicationName)"
            ],
            shortTitle: "Start Activity Mode",
            systemImageName: "figure.run"
        )
        AppShortcut(
            intent: StopTrackingIntent(),
            phrases: [
                "Stop tracking in \(.applicationName)",
                "Stop \(.applicationName)"
            ],
            shortTitle: "Stop Tracking",
            systemImageName: "stop.circle"
        )
    }
}
