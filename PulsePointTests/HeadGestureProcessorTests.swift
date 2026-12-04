import XCTest
@testable import PulsePoint

final class HeadGestureProcessorTests: XCTestCase {
    func testRunningCadenceBounceDoesNotFalseTrigger() {
        var processor = HeadGestureProcessor()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        var triggerCount = 0
        // Simulate 6 seconds of 40 Hz running stride bounce (2.8 Hz vertical oscillation, modest pitch)
        for frame in 0..<240 {
            let t = Double(frame) / 40.0
            let pitch = 0.08 * sin(2.0 * .pi * 2.8 * t)
            let rotX = 0.08 * 2.0 * .pi * 2.8 * cos(2.0 * .pi * 2.8 * t)
            let detected = processor.processSample(
                timestamp: start.addingTimeInterval(t),
                pitch: pitch,
                yaw: 0.03 * sin(2.0 * .pi * 1.4 * t),
                rotX: rotX,
                rotY: 0.2,
                userAccelMagnitude: 0.55,
                nodEnabled: true,
                nodDoubleRequired: false,
                nodSensitivity: .medium,
                shakeEnabled: true,
                shakeSensitivity: .medium,
                cooldownSeconds: 2.5
            )
            if detected != nil {
                triggerCount += 1
            }
        }

        XCTAssertEqual(triggerCount, 0, "Normal running bounce must not false-trigger head gestures")
    }

    func testDeliberateNodTriggersOnceWithCooldown() {
        var processor = HeadGestureProcessor()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var triggers: [HeadGestureProcessor.DetectedGesture] = []

        // 1.5s neutral baseline
        for frame in 0..<60 {
            let t = Double(frame) / 40.0
            _ = processor.processSample(
                timestamp: start.addingTimeInterval(t),
                pitch: 0.0,
                yaw: 0.0,
                rotX: 0.0,
                rotY: 0.0,
                userAccelMagnitude: 0.05,
                nodEnabled: true,
                nodDoubleRequired: false,
                nodSensitivity: .medium,
                shakeEnabled: false,
                shakeSensitivity: .medium,
                cooldownSeconds: 2.5
            )
        }

        // Deliberate downward nod then return over ~0.4s (starting at t=1.5s)
        let nodCurve: [(Double, Double, Double)] = [
            (1.55, -0.20, -2.0),
            (1.62, -0.42, -2.4),
            (1.72, -0.30, 1.8),
            (1.82, -0.02, 2.2)
        ]

        for (t, pitch, rotX) in nodCurve {
            if let detected = processor.processSample(
                timestamp: start.addingTimeInterval(t),
                pitch: pitch,
                yaw: 0.0,
                rotX: rotX,
                rotY: 0.0,
                userAccelMagnitude: 0.1,
                nodEnabled: true,
                nodDoubleRequired: false,
                nodSensitivity: .medium,
                shakeEnabled: false,
                shakeSensitivity: .medium,
                cooldownSeconds: 2.5
            ) {
                triggers.append(detected)
            }
        }

        XCTAssertEqual(triggers, [.nod])
    }

    func testDeliberateHeadShakeTriggersOnce() {
        var processor = HeadGestureProcessor()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var triggers: [HeadGestureProcessor.DetectedGesture] = []

        // Neutral baseline
        for frame in 0..<40 {
            _ = processor.processSample(
                timestamp: start.addingTimeInterval(Double(frame) * 0.025),
                pitch: 0,
                yaw: 0,
                rotX: 0,
                rotY: 0,
                userAccelMagnitude: 0.05,
                nodEnabled: false,
                nodDoubleRequired: false,
                nodSensitivity: .medium,
                shakeEnabled: true,
                shakeSensitivity: .medium,
                cooldownSeconds: 2.5
            )
        }

        // Left then right yaw excursion
        let shakeCurve: [(Double, Double, Double)] = [
            (1.10, -0.38, -2.1),
            (1.30, 0.36, 2.3)
        ]
        for (t, yaw, rotY) in shakeCurve {
            if let detected = processor.processSample(
                timestamp: start.addingTimeInterval(t),
                pitch: 0,
                yaw: yaw,
                rotX: 0,
                rotY: rotY,
                userAccelMagnitude: 0.08,
                nodEnabled: false,
                nodDoubleRequired: false,
                nodSensitivity: .medium,
                shakeEnabled: true,
                shakeSensitivity: .medium,
                cooldownSeconds: 2.5
            ) {
                triggers.append(detected)
            }
        }

        XCTAssertEqual(triggers, [.shake])
    }
}
