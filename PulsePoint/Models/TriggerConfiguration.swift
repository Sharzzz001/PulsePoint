import Foundation
import Observation

/// How Activity Mode acquires Heart Rate when running alongside third-party running apps.
enum ActivityEnginePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoDetect = "auto_detect"
    case companionOnly = "companion_only"
    case standaloneOnly = "standalone_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoDetect: return "Auto-Detect (Recommended)"
        case .companionOnly: return "Companion Only"
        case .standaloneOnly: return "Standalone Session"
        }
    }

    var description: String {
        switch self {
        case .autoDetect:
            return "Checks HealthKit for 8s first; stays passive if another running app is active, otherwise activates AirPods HR."
        case .companionOnly:
            return "Never starts an HKWorkoutSession. Relies on your running app or Apple Fitness keeping AirPods active."
        case .standaloneOnly:
            return "Always starts an HKWorkoutSession (best for solo runs or running apps without HealthKit sessions)."
        }
    }
}

enum IntervalCadenceUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case seconds = "seconds"
    case minutes = "minutes"

    var id: String { rawValue }
    var shortUnit: String { self == .seconds ? "sec" : "min" }
}

enum SpeechFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case bpmAndZone = "bpm_zone"
    case bpmOnly = "bpm_only"
    case bpmZoneAndElapsed = "bpm_zone_elapsed"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bpmAndZone: return "BPM + Zone"
        case .bpmOnly: return "BPM Only"
        case .bpmZoneAndElapsed: return "BPM + Zone + Elapsed"
        }
    }
}

enum GestureSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case low = "low"
    case medium = "medium"
    case high = "high"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low: return "Low (Firm)"
        case .medium: return "Medium"
        case .high: return "High (Sensitive)"
        }
    }
}

/// Persisted trigger, audio, and engine settings.
struct TriggerConfiguration: Codable, Equatable, Sendable {
    // Timed interval callouts
    var intervalEnabled: Bool = true
    var intervalValue: Int = 60
    var intervalUnit: IntervalCadenceUnit = .seconds

    // Speech formatting, voice & volume memory
    var speechFormat: SpeechFormat = .bpmAndZone
    var speechRate: Float = 0.50
    var cueSpeechVolume: Float = 0.85
    var rememberVolumeAfterSleep: Bool = true

    // Zero-touch zone transitions & guardrails
    var zoneChangeAlertsEnabled: Bool = true
    var zoneChangeHysteresisSeconds: TimeInterval = 5.0
    var targetCeilingEnabled: Bool = false
    var targetCeilingZone: Int = 2
    var targetCeilingHoldSeconds: TimeInterval = 10.0

    // AirPods CoreMotion triggers
    var headNodEnabled: Bool = true
    var headNodDoubleRequired: Bool = false
    var headNodSensitivity: GestureSensitivity = .medium

    var headShakeEnabled: Bool = false
    var headShakeSensitivity: GestureSensitivity = .medium
    var gestureCooldownSeconds: TimeInterval = 2.5

    // Volume double-press trigger
    var volumeDoublePressEnabled: Bool = true
    var volumeDoublePressWindowSeconds: TimeInterval = 0.45
    var volumeDoublePressCooldownSeconds: TimeInterval = 1.5

    // Activity & HealthKit options
    var activityEnginePreference: ActivityEnginePreference = .autoDetect
    var autoProbeSeconds: TimeInterval = 8.0
    var discardHealthWorkoutOnStop: Bool = true

    // Rest Mode options
    var restHighHRAlertEnabled: Bool = false
    var restHighHRThresholdBPM: Int = 100

    // Simulation fallback (defaults true on sideload builds lacking HealthKit entitlements)
    var useSimulatedHeartRate: Bool = TriggerConfiguration.defaultSimulationFlag

    static var defaultSimulationFlag: Bool {
        #if SIDELOAD_NO_HEALTHKIT
        return true
        #else
        return false
        #endif
    }

    var intervalDurationSeconds: TimeInterval {
        let clamped = max(5, intervalValue)
        switch intervalUnit {
        case .seconds: return TimeInterval(clamped)
        case .minutes: return TimeInterval(clamped * 60)
        }
    }
}

/// Central UserDefaults-backed configuration store.
@Observable
@MainActor
final class SettingsStore {
    static let shared = SettingsStore()

    private enum Keys {
        static let triggers = "pulsepoint.triggers.v1"
        static let zoneInputs = "pulsepoint.zone_inputs.v1"
        static let zones = "pulsepoint.zones.v1"
        static let onboarded = "pulsepoint.onboarded.v1"
        static let savedSystemVolume = "pulsepoint.saved_system_volume.v1"
    }

    private let defaults: UserDefaults

    var triggers: TriggerConfiguration {
        didSet { save(triggers, key: Keys.triggers) }
    }

    var zoneInputs: ZoneQuestionnaireInputs {
        didSet { save(zoneInputs, key: Keys.zoneInputs) }
    }

    var zones: [HeartRateZoneDefinition] {
        didSet { save(zones, key: Keys.zones) }
    }

    var hasCompletedZoneSetup: Bool {
        didSet { defaults.set(hasCompletedZoneSetup, forKey: Keys.onboarded) }
    }

    var savedSystemVolume: Float? {
        didSet {
            if let savedSystemVolume {
                defaults.set(savedSystemVolume, forKey: Keys.savedSystemVolume)
            } else {
                defaults.removeObject(forKey: Keys.savedSystemVolume)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let loadedTriggers = Self.load(TriggerConfiguration.self, from: defaults, key: Keys.triggers)
            ?? TriggerConfiguration()
        let loadedInputs = Self.load(ZoneQuestionnaireInputs.self, from: defaults, key: Keys.zoneInputs)
            ?? ZoneQuestionnaireInputs()
        let loadedZones = Self.load([HeartRateZoneDefinition].self, from: defaults, key: Keys.zones)
            ?? HeartRateZoneCalculator.calculateZones(from: loadedInputs)

        self.triggers = loadedTriggers
        self.zoneInputs = loadedInputs
        self.zones = loadedZones
        self.hasCompletedZoneSetup = defaults.bool(forKey: Keys.onboarded)
        if defaults.object(forKey: Keys.savedSystemVolume) != nil {
            self.savedSystemVolume = defaults.float(forKey: Keys.savedSystemVolume)
        } else {
            self.savedSystemVolume = nil
        }
    }

    func applyZoneQuestionnaire(_ inputs: ZoneQuestionnaireInputs, customZones: [HeartRateZoneDefinition]? = nil) {
        self.zoneInputs = inputs
        self.zones = HeartRateZoneCalculator.calculateZones(from: inputs, existingCustom: customZones)
        self.hasCompletedZoneSetup = true
    }

    func zone(for bpm: Double) -> HeartRateZoneDefinition {
        HeartRateZoneCalculator.zone(for: bpm, in: zones)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
