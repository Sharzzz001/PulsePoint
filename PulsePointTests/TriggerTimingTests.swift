import XCTest
@testable import PulsePoint

final class TriggerTimingTests: XCTestCase {
    func testVolumeDoublePressWindowAndCooldown() {
        var tracker = VolumePressTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        tracker.reset(initialVolume: 0.50)

        // Single press -> false
        XCTAssertFalse(tracker.registerVolumeChange(
            newVolume: 0.5625,
            timestamp: t0.addingTimeInterval(0.10),
            windowSeconds: 0.45,
            cooldownSeconds: 1.5
        ))

        // Second press within 0.45s -> triggers true
        XCTAssertTrue(tracker.registerVolumeChange(
            newVolume: 0.625,
            timestamp: t0.addingTimeInterval(0.35),
            windowSeconds: 0.45,
            cooldownSeconds: 1.5
        ))

        // Rapid presses inside 1.5s cooldown -> ignored
        XCTAssertFalse(tracker.registerVolumeChange(
            newVolume: 0.5625,
            timestamp: t0.addingTimeInterval(0.55),
            windowSeconds: 0.45,
            cooldownSeconds: 1.5
        ))
        XCTAssertFalse(tracker.registerVolumeChange(
            newVolume: 0.50,
            timestamp: t0.addingTimeInterval(0.70),
            windowSeconds: 0.45,
            cooldownSeconds: 1.5
        ))
    }

    func testAutoDetectProbeDecision() {
        XCTAssertTrue(AutoDetectProbeEvaluator.shouldStayCompanion(
            recentSampleCount: 1,
            receivedLiveSampleDuringProbe: false
        ))
        XCTAssertTrue(AutoDetectProbeEvaluator.shouldStayCompanion(
            recentSampleCount: 0,
            receivedLiveSampleDuringProbe: true
        ))
        XCTAssertFalse(AutoDetectProbeEvaluator.shouldStayCompanion(
            recentSampleCount: 0,
            receivedLiveSampleDuringProbe: false
        ))
    }

    func testZoneTransitionHysteresisPreventsJitterSpam() {
        var state = CueFormattingAndZoneState()
        let cfg = TriggerConfiguration()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Initial Zone 2 sets baseline silently
        XCTAssertNil(state.evaluateZoneAlerts(zoneNumber: 2, timestamp: t0, config: cfg))

        // Brief 2-second blip to Zone 3 then back to Zone 2 should NOT fire (hysteresis is 5s)
        XCTAssertNil(state.evaluateZoneAlerts(zoneNumber: 3, timestamp: t0.addingTimeInterval(1), config: cfg))
        XCTAssertNil(state.evaluateZoneAlerts(zoneNumber: 2, timestamp: t0.addingTimeInterval(3), config: cfg))

        // Sustained Zone 3 for 5 seconds fires .zoneChange
        XCTAssertNil(state.evaluateZoneAlerts(zoneNumber: 3, timestamp: t0.addingTimeInterval(5), config: cfg))
        XCTAssertEqual(
            state.evaluateZoneAlerts(zoneNumber: 3, timestamp: t0.addingTimeInterval(10), config: cfg),
            .zoneChange
        )
    }

    func testCuePhraseFormatting() {
        let z3 = HeartRateZoneDefinition(number: 3, name: "Tempo", minBPM: 140, maxBPM: 159)
        XCTAssertEqual(
            CueFormattingAndZoneState.formatCueText(bpm: 152.4, zone: z3, elapsed: 125, format: .bpmOnly),
            "152 BPM"
        )
        XCTAssertEqual(
            CueFormattingAndZoneState.formatCueText(bpm: 152.4, zone: z3, elapsed: 125, format: .bpmAndZone),
            "152, Zone 3, Tempo"
        )
        XCTAssertEqual(
            CueFormattingAndZoneState.formatCueText(bpm: 152.4, zone: z3, elapsed: 125, format: .bpmZoneAndElapsed),
            "152, Zone 3, 2 minutes"
        )
    }
}
