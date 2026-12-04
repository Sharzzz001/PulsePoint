import Foundation
import SwiftUI

/// Supported physiological formulas for deriving 5 running heart rate zones.
enum ZoneFormulaType: String, Codable, CaseIterable, Identifiable, Sendable {
    case maxHeartRate = "max_hr"
    case karvonenHRR = "karvonen_hrr"
    case lthrFriel = "lthr_friel"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .maxHeartRate: return "% Max HR"
        case .karvonenHRR: return "Karvonen (HRR)"
        case .lthrFriel: return "LTHR (Joe Friel)"
        case .custom: return "Custom Bounds"
        }
    }

    var subtitle: String {
        switch self {
        case .maxHeartRate:
            return "Uses your tested or age-predicted Max HR (50–100%)."
        case .karvonenHRR:
            return "Accounts for both Max HR and Resting HR (Heart Rate Reserve)."
        case .lthrFriel:
            return "Anchors zones directly to your Lactate Threshold HR."
        case .custom:
            return "Manually define exact BPM ranges for Zones 1–5."
        }
    }
}

/// Method used to establish Maximum Heart Rate when deriving zones.
enum MaxHREstimationMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case tanaka = "tanaka"
    case fox = "fox"
    case knownMax = "known_max"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tanaka: return "Tanaka (208 - 0.7 x Age)"
        case .fox: return "Classic Fox (220 - Age)"
        case .knownMax: return "Field-Tested Max HR"
        }
    }
}

/// Inputs collected from the guided Zone Setup Wizard.
struct ZoneQuestionnaireInputs: Codable, Equatable, Sendable {
    var formula: ZoneFormulaType = .karvonenHRR
    var maxHRMethod: MaxHREstimationMethod = .tanaka
    var age: Int = 30
    var knownMaxHR: Int = 188
    var restingHR: Int = 58
    var lthr: Int = 168

    var resolvedMaxHR: Int {
        HeartRateZoneCalculator.estimateMaxHR(
            method: maxHRMethod,
            age: age,
            knownMaxHR: knownMaxHR
        )
    }
}

/// Immutable representation of a single heart rate training zone.
struct HeartRateZoneDefinition: Codable, Equatable, Identifiable, Hashable, Sendable {
    var number: Int
    var name: String
    var minBPM: Int
    var maxBPM: Int

    var id: Int { number }
    var shortLabel: String { "Z\(number)" }

    var rangeText: String {
        "\(minBPM)–\(maxBPM) BPM"
    }

    var color: Color {
        switch number {
        case 1: return .blue
        case 2: return .green
        case 3: return .yellow
        case 4: return .orange
        default: return .red
        }
    }
}

/// Pure, deterministic calculator for all 3 HR zone formulas and manual validation.
enum HeartRateZoneCalculator {
    static let zoneNames: [Int: String] = [
        1: "Recovery",
        2: "Aerobic Base",
        3: "Tempo",
        4: "Threshold",
        5: "VO2 Max"
    ]

    static func estimateMaxHR(method: MaxHREstimationMethod, age: Int, knownMaxHR: Int) -> Int {
        let clampedAge = min(max(age, 12), 100)
        switch method {
        case .tanaka:
            return Int((208.0 - 0.7 * Double(clampedAge)).rounded())
        case .fox:
            return 220 - clampedAge
        case .knownMax:
            return min(max(knownMaxHR, 110), 230)
        }
    }

    /// Estimates LTHR from a 20-minute all-out effort / 30-min TT average BPM or 10K effort.
    static func estimateLTHR(fromMaxHR maxHR: Int) -> Int {
        Int((Double(maxHR) * 0.89).rounded())
    }

    static func calculateZones(
        from inputs: ZoneQuestionnaireInputs,
        existingCustom: [HeartRateZoneDefinition]? = nil
    ) -> [HeartRateZoneDefinition] {
        switch inputs.formula {
        case .maxHeartRate:
            let maxHR = inputs.resolvedMaxHR
            return buildContiguousZones(lowerBounds: [
                Int((Double(maxHR) * 0.50).rounded()),
                Int((Double(maxHR) * 0.60).rounded()),
                Int((Double(maxHR) * 0.70).rounded()),
                Int((Double(maxHR) * 0.80).rounded()),
                Int((Double(maxHR) * 0.90).rounded())
            ], topBound: max(maxHR, 200))

        case .karvonenHRR:
            let maxHR = inputs.resolvedMaxHR
            let rhr = min(max(inputs.restingHR, 35), maxHR - 25)
            let hrr = Double(maxHR - rhr)
            return buildContiguousZones(lowerBounds: [
                Int((Double(rhr) + hrr * 0.50).rounded()),
                Int((Double(rhr) + hrr * 0.60).rounded()),
                Int((Double(rhr) + hrr * 0.70).rounded()),
                Int((Double(rhr) + hrr * 0.80).rounded()),
                Int((Double(rhr) + hrr * 0.90).rounded())
            ], topBound: max(maxHR, 200))

        case .lthrFriel:
            let lthr = min(max(inputs.lthr, 100), 210)
            return buildContiguousZones(lowerBounds: [
                max(45, Int((Double(lthr) * 0.65).rounded())),
                Int((Double(lthr) * 0.85).rounded()),
                Int((Double(lthr) * 0.90).rounded()),
                Int((Double(lthr) * 0.95).rounded()),
                lthr
            ], topBound: max(lthr + 30, 210))

        case .custom:
            if let existingCustom, existingCustom.count == 5 {
                return validateAndNormalizeCustomZones(existingCustom)
            }
            var fallback = inputs
            fallback.formula = .karvonenHRR
            return calculateZones(from: fallback)
        }
    }

    /// Ensures custom zones stay monotonic, contiguous, and valid (Z1..Z5).
    static func validateAndNormalizeCustomZones(_ zones: [HeartRateZoneDefinition]) -> [HeartRateZoneDefinition] {
        let sorted = zones.sorted { $0.number < $1.number }
        guard sorted.count == 5 else {
            return calculateZones(from: ZoneQuestionnaireInputs())
        }

        var mins: [Int] = []
        for (idx, zone) in sorted.enumerated() {
            let proposed = min(max(zone.minBPM, 35), 215)
            if idx == 0 {
                mins.append(proposed)
            } else {
                mins.append(max(proposed, mins[idx - 1] + 2))
            }
        }
        let top = max(sorted[4].maxBPM, mins[4] + 10)
        return buildContiguousZones(lowerBounds: mins, topBound: min(top, 235))
    }

    static func zone(for bpm: Double, in zones: [HeartRateZoneDefinition]) -> HeartRateZoneDefinition {
        let sorted = zones.sorted { $0.number < $1.number }
        guard let first = sorted.first, let last = sorted.last else {
            return HeartRateZoneDefinition(number: 1, name: "Recovery", minBPM: 80, maxBPM: 120)
        }
        let roundedBPM = Int(bpm.rounded())
        if roundedBPM <= first.maxBPM {
            return first
        }
        for zone in sorted where roundedBPM >= zone.minBPM && roundedBPM <= zone.maxBPM {
            return zone
        }
        return last
    }

    private static func buildContiguousZones(lowerBounds: [Int], topBound: Int) -> [HeartRateZoneDefinition] {
        precondition(lowerBounds.count == 5)
        var normalizedMins = [Int]()
        for (index, bound) in lowerBounds.enumerated() {
            if index == 0 {
                normalizedMins.append(max(35, bound))
            } else {
                normalizedMins.append(max(bound, normalizedMins[index - 1] + 2))
            }
        }

        return (0..<5).map { idx in
            let zoneNumber = idx + 1
            let minVal = normalizedMins[idx]
            let maxVal: Int = idx < 4 ? (normalizedMins[idx + 1] - 1) : max(topBound, minVal + 8)
            return HeartRateZoneDefinition(
                number: zoneNumber,
                name: zoneNames[zoneNumber] ?? "Zone \(zoneNumber)",
                minBPM: minVal,
                maxBPM: maxVal
            )
        }
    }
}
