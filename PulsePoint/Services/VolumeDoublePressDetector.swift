@preconcurrency import AVFoundation
import Foundation
import Observation

/// Pure-Swift timing engine for hardware volume double-press detection.
struct VolumePressTracker: Sendable {
    private var lastPressTime: Date?
    private var lastTriggerTime: Date = .distantPast
    private var lastVolume: Float?

    mutating func reset(initialVolume: Float? = nil) {
        lastPressTime = nil
        lastTriggerTime = .distantPast
        lastVolume = initialVolume
    }

    mutating func registerVolumeChange(
        newVolume: Float,
        timestamp: Date,
        windowSeconds: TimeInterval,
        cooldownSeconds: TimeInterval
    ) -> Bool {
        if let prev = lastVolume, abs(newVolume - prev) < 0.001 {
            return false
        }
        lastVolume = newVolume

        guard timestamp.timeIntervalSince(lastTriggerTime) >= cooldownSeconds else {
            lastPressTime = nil
            return false
        }

        if let firstPress = lastPressTime,
           timestamp.timeIntervalSince(firstPress) <= windowSeconds {
            lastPressTime = nil
            lastTriggerTime = timestamp
            return true
        } else {
            lastPressTime = timestamp
            return false
        }
    }
}

/// Observes AVAudioSession.outputVolume via KVO while active playback keeps background session alive.
@Observable
@MainActor
final class VolumeDoublePressDetector: NSObject {
    private(set) var isObserving: Bool = false
    private(set) var currentVolume: Float = AVAudioSession.sharedInstance().outputVolume

    var isAtVolumeBoundary: Bool {
        currentVolume <= 0.02 || currentVolume >= 0.98
    }

    private var observation: NSKeyValueObservation?
    private var tracker = VolumePressTracker()
    private var config = TriggerConfiguration()
    private var onDoublePress: (() -> Void)?

    func updateConfiguration(_ config: TriggerConfiguration) {
        self.config = config
    }

    func start(config: TriggerConfiguration, onDoublePress: @escaping () -> Void) {
        self.config = config
        self.onDoublePress = onDoublePress
        guard !isObserving else { return }

        let session = AVAudioSession.sharedInstance()
        currentVolume = session.outputVolume
        tracker.reset(initialVolume: currentVolume)
        isObserving = true

        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newVolume = change.newValue else { return }
            let now = Date()
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.currentVolume = newVolume
                guard self.config.volumeDoublePressEnabled else { return }
                if self.tracker.registerVolumeChange(
                    newVolume: newVolume,
                    timestamp: now,
                    windowSeconds: self.config.volumeDoublePressWindowSeconds,
                    cooldownSeconds: self.config.volumeDoublePressCooldownSeconds
                ) {
                    self.onDoublePress?()
                }
            }
        }
    }

    func stop() {
        guard isObserving else { return }
        isObserving = false
        observation?.invalidate()
        observation = nil
        onDoublePress = nil
    }
}
