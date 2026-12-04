@preconcurrency import CoreMotion
import Foundation
import Observation

/// Pure-Swift processor separating intentional AirPods head nods & shakes from running stride bounce.
struct HeadGestureProcessor: Sendable {
    enum DetectedGesture: Equatable, Sendable {
        case nod
        case shake
    }

    private var pitchBaseline: Double?
    private var yawBaseline: Double?
    private var runningAccelEMA: Double = 0

    // Nod state machine
    private var nodPeakTime: Date?
    private var nodPeakSigned: Double = 0
    private var lastCompletedSingleNodTime: Date?

    // Shake state machine
    private var shakeFirstPeakTime: Date?
    private var shakeFirstDirection: Int = 0

    // Shared cooldown
    private var lastTriggerTime: Date = .distantPast

    mutating func reset() {
        pitchBaseline = nil
        yawBaseline = nil
        runningAccelEMA = 0
        nodPeakTime = nil
        nodPeakSigned = 0
        lastCompletedSingleNodTime = nil
        shakeFirstPeakTime = nil
        shakeFirstDirection = 0
        lastTriggerTime = .distantPast
    }

    /// Processes a single headphone motion sample (`pitch`/`yaw` in radians, `rotX`/`rotY` in rad/s, `accelMag` in g).
    mutating func processSample(
        timestamp: Date,
        pitch: Double,
        yaw: Double,
        rotX: Double,
        rotY: Double,
        userAccelMagnitude: Double,
        nodEnabled: Bool,
        nodDoubleRequired: Bool,
        nodSensitivity: GestureSensitivity,
        shakeEnabled: Bool,
        shakeSensitivity: GestureSensitivity,
        cooldownSeconds: TimeInterval
    ) -> DetectedGesture? {
        if pitchBaseline == nil {
            pitchBaseline = pitch
            yawBaseline = yaw
            return nil
        }

        // Slowly adapt orientation baseline (~1.2s at 40 Hz)
        let alpha = 0.025
        pitchBaseline = (1 - alpha) * (pitchBaseline ?? pitch) + alpha * pitch
        yawBaseline = wrapAngle((1 - alpha) * (yawBaseline ?? yaw) + alpha * yaw)

        // Track sustained vertical/stride acceleration so firm running bounce raises threshold dynamically
        runningAccelEMA = 0.90 * runningAccelEMA + 0.10 * userAccelMagnitude
        let isHighCadenceMotion = runningAccelEMA > 0.35

        guard timestamp.timeIntervalSince(lastTriggerTime) >= cooldownSeconds else {
            return nil
        }

        if nodEnabled {
            let deltaPitch = pitch - (pitchBaseline ?? pitch)
            let (angleThresh, rotThresh) = nodThresholds(
                sensitivity: nodSensitivity,
                highMotion: isHighCadenceMotion
            )

            if let peakTime = nodPeakTime {
                let elapsed = timestamp.timeIntervalSince(peakTime)
                if elapsed > 0.85 {
                    nodPeakTime = nil
                    nodPeakSigned = 0
                } else if elapsed >= 0.12 {
                    let returnedTowardNeutral = (nodPeakSigned < 0 && deltaPitch > -angleThresh * 0.25)
                        || (nodPeakSigned > 0 && deltaPitch < angleThresh * 0.25)
                    if returnedTowardNeutral {
                        nodPeakTime = nil
                        nodPeakSigned = 0

                        if nodDoubleRequired {
                            if let prevNod = lastCompletedSingleNodTime,
                               timestamp.timeIntervalSince(prevNod) <= 1.35 {
                                lastCompletedSingleNodTime = nil
                                lastTriggerTime = timestamp
                                return .nod
                            } else {
                                lastCompletedSingleNodTime = timestamp
                            }
                        } else {
                            lastTriggerTime = timestamp
                            return .nod
                        }
                    }
                }
            } else if abs(deltaPitch) >= angleThresh && abs(rotX) >= rotThresh {
                nodPeakTime = timestamp
                nodPeakSigned = deltaPitch
            }
        }

        if shakeEnabled {
            let deltaYaw = wrapAngle(yaw - (yawBaseline ?? yaw))
            let (yawThresh, rotYThresh) = shakeThresholds(
                sensitivity: shakeSensitivity,
                highMotion: isHighCadenceMotion
            )

            if abs(deltaYaw) >= yawThresh && abs(rotY) >= rotYThresh {
                let direction = deltaYaw >= 0 ? 1 : -1
                if let firstTime = shakeFirstPeakTime {
                    let elapsed = timestamp.timeIntervalSince(firstTime)
                    if elapsed > 0.95 {
                        shakeFirstPeakTime = timestamp
                        shakeFirstDirection = direction
                    } else if elapsed >= 0.12 && direction != shakeFirstDirection {
                        shakeFirstPeakTime = nil
                        shakeFirstDirection = 0
                        lastTriggerTime = timestamp
                        return .shake
                    }
                } else {
                    shakeFirstPeakTime = timestamp
                    shakeFirstDirection = direction
                }
            } else if let firstTime = shakeFirstPeakTime,
                      timestamp.timeIntervalSince(firstTime) > 0.95 {
                shakeFirstPeakTime = nil
                shakeFirstDirection = 0
            }
        }

        return nil
    }

    private func nodThresholds(sensitivity: GestureSensitivity, highMotion: Bool) -> (Double, Double) {
        let boost = highMotion ? 0.06 : 0.0
        let rotBoost = highMotion ? 0.35 : 0.0
        switch sensitivity {
        case .low: return (0.34 + boost, 1.55 + rotBoost)
        case .medium: return (0.26 + boost, 1.15 + rotBoost)
        case .high: return (0.19 + boost, 0.85 + rotBoost)
        }
    }

    private func shakeThresholds(sensitivity: GestureSensitivity, highMotion: Bool) -> (Double, Double) {
        let boost = highMotion ? 0.05 : 0.0
        let rotBoost = highMotion ? 0.30 : 0.0
        switch sensitivity {
        case .low: return (0.38 + boost, 1.80 + rotBoost)
        case .medium: return (0.28 + boost, 1.35 + rotBoost)
        case .high: return (0.20 + boost, 0.95 + rotBoost)
        }
    }

    private func wrapAngle(_ angle: Double) -> Double {
        var wrapped = angle
        while wrapped > .pi { wrapped -= 2 * .pi }
        while wrapped < -.pi { wrapped += 2 * .pi }
        return wrapped
    }
}

/// Nonisolated CoreMotion bridge isolating CMHeadphoneMotionManager & its delegate completely off @MainActor.
/// Prevents Swift 6 runtime executor trap assertions when CoreMotion delivers callbacks from internal queues.
private final class HeadMotionBridge: NSObject, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
    private let motionManager = CMHeadphoneMotionManager()
    private var onConnectionChange: (@Sendable (Bool, Bool) -> Void)?
    private var isUpdating = false

    func configure(onConnectionChange: @escaping @Sendable (Bool, Bool) -> Void) -> (supported: Bool, connected: Bool) {
        self.onConnectionChange = onConnectionChange
        motionManager.delegate = self
        return (motionManager.isDeviceMotionAvailable, motionManager.isConnectionStatusActive)
    }

    func startUpdates(
        onSample: @escaping @Sendable (Double, Double, Double, Double, Double, Date) -> Void
    ) -> Bool {
        let auth = CMHeadphoneMotionManager.authorizationStatus()
        guard auth != .denied && auth != .restricted else { return false }
        guard motionManager.isDeviceMotionAvailable else { return false }
        guard !isUpdating else { return true }

        isUpdating = true
        motionManager.startDeviceMotionUpdates(to: .main) { @Sendable [weak self] motion, error in
            guard let self, self.isUpdating, error == nil, let motion else { return }
            let pitch = motion.attitude.pitch
            let yaw = motion.attitude.yaw
            let rotX = motion.rotationRate.x
            let rotY = motion.rotationRate.y
            let accel = motion.userAcceleration
            let accelMag = sqrt(accel.x * accel.x + accel.y * accel.y + accel.z * accel.z)
            onSample(pitch, yaw, rotX, rotY, accelMag, Date())
        }
        return true
    }

    func stopUpdates() {
        guard isUpdating else { return }
        isUpdating = false
        motionManager.stopDeviceMotionUpdates()
    }

    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        let available = manager.isDeviceMotionAvailable
        onConnectionChange?(true, available)
    }

    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        onConnectionChange?(false, manager.isDeviceMotionAvailable)
    }
}

/// Observable MainActor facade managing AirPods head gesture detection for Activity Mode.
@Observable
@MainActor
final class HeadMotionDetector {
    private(set) var isSupported: Bool = false
    private(set) var isConnected: Bool = false
    private(set) var isMonitoring: Bool = false
    private(set) var lastGestureLabel: String?

    private let bridge = HeadMotionBridge()
    private var processor = HeadGestureProcessor()
    private var currentConfig = TriggerConfiguration()
    private var onGesture: ((HeadGestureProcessor.DetectedGesture) -> Void)?
    private var sessionActive = false

    init() {
        let status = bridge.configure { @Sendable [weak self] connected, supported in
            Task { @MainActor [weak self] in
                self?.isConnected = connected
                self?.isSupported = supported
            }
        }
        isSupported = status.supported
        isConnected = status.connected
    }

    func updateConfiguration(_ config: TriggerConfiguration) {
        currentConfig = config
        guard sessionActive else { return }
        if config.headNodEnabled || config.headShakeEnabled {
            beginMotionStreamIfNeeded()
        } else {
            endMotionStream()
        }
    }

    func start(config: TriggerConfiguration, onGesture: @escaping (HeadGestureProcessor.DetectedGesture) -> Void) {
        self.currentConfig = config
        self.onGesture = onGesture
        self.sessionActive = true

        guard config.headNodEnabled || config.headShakeEnabled else {
            endMotionStream()
            return
        }
        beginMotionStreamIfNeeded()
    }

    func stop() {
        sessionActive = false
        endMotionStream()
        onGesture = nil
    }

    private func beginMotionStreamIfNeeded() {
        guard !isMonitoring else { return }
        processor.reset()

        let started = bridge.startUpdates { @Sendable [weak self] pitch, yaw, rotX, rotY, accelMag, timestamp in
            Task { @MainActor [weak self] in
                self?.handleMotionSample(
                    pitch: pitch,
                    yaw: yaw,
                    rotX: rotX,
                    rotY: rotY,
                    accelMag: accelMag,
                    timestamp: timestamp
                )
            }
        }
        isMonitoring = started
    }

    private func endMotionStream() {
        guard isMonitoring else { return }
        isMonitoring = false
        bridge.stopUpdates()
    }

    private func handleMotionSample(
        pitch: Double,
        yaw: Double,
        rotX: Double,
        rotY: Double,
        accelMag: Double,
        timestamp: Date
    ) {
        guard isMonitoring else { return }
        let cfg = currentConfig
        guard cfg.headNodEnabled || cfg.headShakeEnabled else { return }

        if let detected = processor.processSample(
            timestamp: timestamp,
            pitch: pitch,
            yaw: yaw,
            rotX: rotX,
            rotY: rotY,
            userAccelMagnitude: accelMag,
            nodEnabled: cfg.headNodEnabled,
            nodDoubleRequired: cfg.headNodDoubleRequired,
            nodSensitivity: cfg.headNodSensitivity,
            shakeEnabled: cfg.headShakeEnabled,
            shakeSensitivity: cfg.headShakeSensitivity,
            cooldownSeconds: cfg.gestureCooldownSeconds
        ) {
            lastGestureLabel = detected == .nod ? "Head Nod" : "Head Shake"
            onGesture?(detected)
        }
    }
}
