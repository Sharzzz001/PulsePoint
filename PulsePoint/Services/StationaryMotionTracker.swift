@preconcurrency import CoreMotion
import Foundation
import Observation

/// Tracks whether the user is mostly stationary during Rest Mode using device activity & motion.
@Observable
@MainActor
final class StationaryMotionTracker {
    private(set) var isStationary: Bool = true
    private(set) var statusDescription: String = "Stationary"

    private let activityManager = CMMotionActivityManager()
    private let motionManager = CMMotionManager()
    private var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isStationary = true
        statusDescription = "Stationary"

        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] activity in
                guard let self, let activity else { return }
                let moving = activity.walking || activity.running || activity.cycling
                Task { @MainActor in
                    self.isStationary = !moving
                    if activity.running {
                        self.statusDescription = "Running"
                    } else if activity.walking {
                        self.statusDescription = "Walking"
                    } else if activity.stationary {
                        self.statusDescription = "Stationary"
                    } else {
                        self.statusDescription = moving ? "Moving" : "Mostly Still"
                    }
                }
            }
        } else if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = 0.5
            motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let self, let accel = data?.acceleration else { return }
                let magnitude = sqrt(accel.x * accel.x + accel.y * accel.y + accel.z * accel.z)
                let deltaFromGravity = abs(magnitude - 1.0)
                Task { @MainActor in
                    let moving = deltaFromGravity > 0.16
                    self.isStationary = !moving
                    self.statusDescription = moving ? "Moving" : "Stationary"
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        activityManager.stopActivityUpdates()
        motionManager.stopAccelerometerUpdates()
    }
}
