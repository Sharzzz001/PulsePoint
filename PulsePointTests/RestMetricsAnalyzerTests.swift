import XCTest
@testable import PulsePoint

final class RestMetricsAnalyzerTests: XCTestCase {
    func testExcludesMovingSpikesAndFindsSustainedRestingHR() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var samples: [RestSampleInput] = []

        // First 60s stationary around 64 BPM
        for sec in stride(from: 0, to: 60, by: 5) {
            samples.append(RestSampleInput(
                timestamp: base.addingTimeInterval(TimeInterval(sec)),
                bpm: 64,
                isStationary: true
            ))
        }

        // Next 30s walking spike around 105 BPM (non-stationary)
        for sec in stride(from: 60, to: 90, by: 5) {
            samples.append(RestSampleInput(
                timestamp: base.addingTimeInterval(TimeInterval(sec)),
                bpm: 105,
                isStationary: false
            ))
        }

        // Final 75s settled stationary around 55 BPM
        for sec in stride(from: 90, to: 165, by: 5) {
            samples.append(RestSampleInput(
                timestamp: base.addingTimeInterval(TimeInterval(sec)),
                bpm: 55,
                isStationary: true
            ))
        }

        let result = try XCTUnwrap(RestMetricsAnalyzer.analyze(samples: samples))
        XCTAssertEqual(result.sessionRestingHR, 55, accuracy: 0.5)
        XCTAssertLessThan(result.hrDriftBPM, -4.0) // Cooled from 64 down to 55
        XCTAssertLessThan(result.stationaryRatio, 0.90)
        XCTAssertGreaterThan(result.stationaryRatio, 0.70)
        XCTAssertEqual(result.maxBPM, 105, accuracy: 0.1)
    }

    func testShortSessionFallbackUsesLowPercentile() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let bpms: [Double] = [62, 60, 58, 57, 56, 59, 61, 63]
        let samples = bpms.enumerated().map { idx, bpm in
            RestSampleInput(
                timestamp: base.addingTimeInterval(TimeInterval(idx * 5)),
                bpm: bpm,
                isStationary: true
            )
        }

        let result = try XCTUnwrap(RestMetricsAnalyzer.analyze(samples: samples))
        XCTAssertLessThanOrEqual(result.sessionRestingHR, 58)
        XCTAssertGreaterThanOrEqual(result.sessionRestingHR, 56)
        XCTAssertGreaterThan(result.sampleVariabilityIndex, 0)
    }

    func testEmptyOrInvalidSamplesReturnsNil() {
        let invalid = [RestSampleInput(timestamp: Date(), bpm: 0, isStationary: true)]
        XCTAssertNil(RestMetricsAnalyzer.analyze(samples: invalid))
    }
}
