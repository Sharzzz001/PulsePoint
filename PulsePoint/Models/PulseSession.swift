import Foundation
import SwiftData

/// Explicit user-selected tracking mode (never auto-started).
enum TrackingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case activity = "activity"
    case rest = "rest"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .activity: return "Activity"
        case .rest: return "Rest"
        }
    }
}

/// Which ingestion path supplied HR samples for a session.
enum ResolvedHeartRateEngine: String, Codable, Sendable {
    case companionListener = "companion_listener"
    case standaloneWorkout = "standalone_workout"
    case autoFallbackToCompanion = "auto_fallback_companion"
    case simulated = "simulated"

    var displayName: String {
        switch self {
        case .companionListener: return "Companion (HealthKit Listener)"
        case .standaloneWorkout: return "Standalone (HKWorkoutSession)"
        case .autoFallbackToCompanion: return "Auto-Yielded to External App"
        case .simulated: return "Simulated Demo"
        }
    }

    var shortBadge: String {
        switch self {
        case .companionListener: return "Companion"
        case .standaloneWorkout: return "Standalone"
        case .autoFallbackToCompanion: return "Auto-Yielded"
        case .simulated: return "Simulated"
        }
    }
}

/// What triggered a spoken heart rate cue.
enum CueTriggerSource: String, Codable, Sendable {
    case interval = "interval"
    case zoneChange = "zone_change"
    case zoneGuardrail = "zone_guardrail"
    case headNod = "head_nod"
    case headShake = "head_shake"
    case volumeDoublePress = "volume_double_press"
    case shortcut = "shortcut"
    case manualTest = "manual_test"

    var displayName: String {
        switch self {
        case .interval: return "Interval"
        case .zoneChange: return "Zone Change"
        case .zoneGuardrail: return "Zone Guardrail"
        case .headNod: return "Head Nod"
        case .headShake: return "Head Shake"
        case .volumeDoublePress: return "Volume 2x"
        case .shortcut: return "Siri / Shortcut"
        case .manualTest: return "Test Button"
        }
    }
}

/// Lightweight Sendable reading emitted by HeartRateProviding streams.
struct HeartRateReading: Equatable, Sendable {
    let timestamp: Date
    let bpm: Double
    let sourceName: String
    let isSimulated: Bool
}

@Model
final class PulseSession {
    var id: UUID
    var modeRaw: String
    var engineRaw: String
    var startDate: Date
    var endDate: Date
    var avgBPM: Double
    var minBPM: Double
    var maxBPM: Double

    // Rest Mode metrics
    var calculatedRestingHR: Double?
    var hrDriftBPM: Double?
    var sampleVariabilityIndex: Double?
    var stationaryRatio: Double?

    // Zone breakdown (5 elements: seconds in Z1..Z5)
    var zoneSeconds: [Int]
    var triggerCalloutCount: Int
    var isSimulated: Bool
    var notes: String

    @Relationship(deleteRule: .cascade, inverse: \HRSamplePoint.session)
    var samples: [HRSamplePoint] = []

    @Relationship(deleteRule: .cascade, inverse: \CueEvent.session)
    var cueEvents: [CueEvent] = []

    init(
        id: UUID = UUID(),
        mode: TrackingMode,
        engine: ResolvedHeartRateEngine,
        startDate: Date,
        endDate: Date,
        avgBPM: Double = 0,
        minBPM: Double = 0,
        maxBPM: Double = 0,
        calculatedRestingHR: Double? = nil,
        hrDriftBPM: Double? = nil,
        sampleVariabilityIndex: Double? = nil,
        stationaryRatio: Double? = nil,
        zoneSeconds: [Int] = [0, 0, 0, 0, 0],
        triggerCalloutCount: Int = 0,
        isSimulated: Bool = false,
        notes: String = ""
    ) {
        self.id = id
        self.modeRaw = mode.rawValue
        self.engineRaw = engine.rawValue
        self.startDate = startDate
        self.endDate = endDate
        self.avgBPM = avgBPM
        self.minBPM = minBPM
        self.maxBPM = maxBPM
        self.calculatedRestingHR = calculatedRestingHR
        self.hrDriftBPM = hrDriftBPM
        self.sampleVariabilityIndex = sampleVariabilityIndex
        self.stationaryRatio = stationaryRatio
        self.zoneSeconds = zoneSeconds
        self.triggerCalloutCount = triggerCalloutCount
        self.isSimulated = isSimulated
        self.notes = notes
    }

    var mode: TrackingMode {
        TrackingMode(rawValue: modeRaw) ?? .activity
    }

    var engine: ResolvedHeartRateEngine {
        ResolvedHeartRateEngine(rawValue: engineRaw) ?? .companionListener
    }

    var durationSeconds: TimeInterval {
        max(0, endDate.timeIntervalSince(startDate))
    }

    var dominantZoneNumber: Int {
        guard let maxIdx = zoneSeconds.indices.max(by: { zoneSeconds[$0] < zoneSeconds[$1] }),
              zoneSeconds[maxIdx] > 0 else {
            return 1
        }
        return maxIdx + 1
    }

    func sortedSamples() -> [HRSamplePoint] {
        samples.sorted { $0.timestamp < $1.timestamp }
    }

    func sortedCueEvents() -> [CueEvent] {
        cueEvents.sorted { $0.timestamp < $1.timestamp }
    }

    func exportCSV() -> String {
        var lines = ["timestamp_iso8601,bpm,zone,is_stationary"]
        let formatter = ISO8601DateFormatter()
        for sample in sortedSamples() {
            lines.append("\(formatter.string(from: sample.timestamp)),\(Int(sample.bpm.rounded())),\(sample.zoneNumber),\(sample.isStationary)")
        }
        return lines.joined(separator: "\n")
    }
}

@Model
final class HRSamplePoint {
    var timestamp: Date
    var bpm: Double
    var zoneNumber: Int
    var isStationary: Bool
    var session: PulseSession?

    init(
        timestamp: Date,
        bpm: Double,
        zoneNumber: Int,
        isStationary: Bool = false
    ) {
        self.timestamp = timestamp
        self.bpm = bpm
        self.zoneNumber = zoneNumber
        self.isStationary = isStationary
    }
}

@Model
final class CueEvent {
    var timestamp: Date
    var triggerSourceRaw: String
    var bpm: Double
    var zoneNumber: Int
    var spokenText: String
    var session: PulseSession?

    init(
        timestamp: Date,
        triggerSource: CueTriggerSource,
        bpm: Double,
        zoneNumber: Int,
        spokenText: String
    ) {
        self.timestamp = timestamp
        self.triggerSourceRaw = triggerSource.rawValue
        self.bpm = bpm
        self.zoneNumber = zoneNumber
        self.spokenText = spokenText
    }

    var triggerSource: CueTriggerSource {
        CueTriggerSource(rawValue: triggerSourceRaw) ?? .interval
    }
}
