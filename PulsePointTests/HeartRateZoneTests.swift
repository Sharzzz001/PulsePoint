import XCTest
@testable import PulsePoint

final class HeartRateZoneTests: XCTestCase {
    func testMaxHREstimationFormulas() {
        XCTAssertEqual(
            HeartRateZoneCalculator.estimateMaxHR(method: .fox, age: 30, knownMaxHR: 190),
            190
        )
        XCTAssertEqual(
            HeartRateZoneCalculator.estimateMaxHR(method: .tanaka, age: 30, knownMaxHR: 190),
            187
        )
        XCTAssertEqual(
            HeartRateZoneCalculator.estimateMaxHR(method: .knownMax, age: 30, knownMaxHR: 196),
            196
        )
    }

    func testMaxHRPercentageZonesContiguous() {
        var inputs = ZoneQuestionnaireInputs()
        inputs.formula = .maxHeartRate
        inputs.maxHRMethod = .fox
        inputs.age = 20 // Max HR = 200

        let zones = HeartRateZoneCalculator.calculateZones(from: inputs)
        XCTAssertEqual(zones.count, 5)
        XCTAssertEqual(zones[0].minBPM, 100)
        XCTAssertEqual(zones[1].minBPM, 120)
        XCTAssertEqual(zones[2].minBPM, 140)
        XCTAssertEqual(zones[3].minBPM, 160)
        XCTAssertEqual(zones[4].minBPM, 180)

        for i in 0..<4 {
            XCTAssertEqual(zones[i].maxBPM + 1, zones[i + 1].minBPM, "Zones must be contiguous with no gaps")
        }
    }

    func testKarvonenHRRZones() {
        var inputs = ZoneQuestionnaireInputs()
        inputs.formula = .karvonenHRR
        inputs.maxHRMethod = .knownMax
        inputs.knownMaxHR = 190
        inputs.restingHR = 50 // HRR = 140

        let zones = HeartRateZoneCalculator.calculateZones(from: inputs)
        XCTAssertEqual(zones[0].minBPM, 120) // 50 + 140*0.50 = 120
        XCTAssertEqual(zones[1].minBPM, 134) // 50 + 140*0.60 = 134
        XCTAssertEqual(zones[2].minBPM, 148) // 50 + 140*0.70 = 148
        XCTAssertEqual(zones[3].minBPM, 162) // 50 + 140*0.80 = 162
        XCTAssertEqual(zones[4].minBPM, 176) // 50 + 140*0.90 = 176
    }

    func testLTHRFrielZones() {
        var inputs = ZoneQuestionnaireInputs()
        inputs.formula = .lthrFriel
        inputs.lthr = 170

        let zones = HeartRateZoneCalculator.calculateZones(from: inputs)
        XCTAssertEqual(zones[1].minBPM, 145) // 85% of 170 = 144.5 -> 145
        XCTAssertEqual(zones[2].minBPM, 153) // 90% of 170 = 153
        XCTAssertEqual(zones[3].minBPM, 162) // 95% of 170 = 161.5 -> 162
        XCTAssertEqual(zones[4].minBPM, 170) // 100% of 170 = 170
    }

    func testCustomZoneNormalizationPreventsOverlaps() {
        let custom = [
            HeartRateZoneDefinition(number: 1, name: "Recovery", minBPM: 90, maxBPM: 120),
            HeartRateZoneDefinition(number: 2, name: "Aerobic Base", minBPM: 118, maxBPM: 140),
            HeartRateZoneDefinition(number: 3, name: "Tempo", minBPM: 145, maxBPM: 160),
            HeartRateZoneDefinition(number: 4, name: "Threshold", minBPM: 162, maxBPM: 175),
            HeartRateZoneDefinition(number: 5, name: "VO2 Max", minBPM: 176, maxBPM: 195)
        ]

        let normalized = HeartRateZoneCalculator.validateAndNormalizeCustomZones(custom)
        for i in 0..<4 {
            XCTAssertLessThan(normalized[i].maxBPM, normalized[i + 1].minBPM)
            XCTAssertEqual(normalized[i].maxBPM + 1, normalized[i + 1].minBPM)
        }
    }

    func testZoneLookupBoundaries() {
        var inputs = ZoneQuestionnaireInputs()
        inputs.formula = .maxHeartRate
        inputs.maxHRMethod = .knownMax
        inputs.knownMaxHR = 200
        let zones = HeartRateZoneCalculator.calculateZones(from: inputs)

        XCTAssertEqual(HeartRateZoneCalculator.zone(for: 80, in: zones).number, 1)
        XCTAssertEqual(HeartRateZoneCalculator.zone(for: 120, in: zones).number, 2)
        XCTAssertEqual(HeartRateZoneCalculator.zone(for: 145, in: zones).number, 3)
        XCTAssertEqual(HeartRateZoneCalculator.zone(for: 205, in: zones).number, 5)
    }
}
