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

    mutating func syncBaselineVolume(_ volume: Float) {
        lastVolume = volume
        lastPressTime = nil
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

/// Nonisolated KVO bridge preventing Swift 6 @MainActor executor traps when AVAudioSession notifies off-main.
final class VolumeKVOBridge: NSObject, @unchecked Sendable {
    private var observation: NSKeyValueObservation?

    func startObserving(onVolumeChanged: @escaping @Sendable (Float, Date) -> Void) {
        stopObserving()
        let session = AVAudioSession.sharedInstance()
        observation = session.observe(\.outputVolume, options: [.new]) { @Sendable _, change in
            guard let newVolume = change.newValue else { return }
            onVolumeChanged(newVolume, Date())
        }
    }

    func stopObserving() {
        observation?.invalidate()
        observation = nil
    }

    deinit {
        stopObserving()
    }
}

/// Observes AVAudioSession.outputVolume via nonisolated KVO while active playback keeps background session alive.
@Observable
@MainActor
final class VolumeDoublePressDetector {
    private(set) var isObserving: Bool = false
    private(set) var currentVolume: Float = AVAudioSession.sharedInstance().outputVolume

    var isAtVolumeBoundary: Bool {
        currentVolume <= 0.02 || currentVolume >= 0.98
    }

    private let bridge = VolumeKVOBridge()
    private var tracker = VolumePressTracker()
    private var config = TriggerConfiguration()
    private var onDoublePress: (() -> Void)?
    private var shouldIgnoreProgrammaticChange: (() -> Bool)?

    func attachIgnorePredicate(_ predicate: @escaping () -> Bool) {
        self.shouldIgnoreProgrammaticChange = predicate
    }

    func updateConfiguration(_ config: TriggerConfiguration) {
        self.config = config
    }

    func start(config: TriggerConfiguration, onDoublePress: @escaping () -> Void) {
        self.config = config
        self.onDoublePress = onDoublePress
        guard !isObserving else { return }

        currentVolume = AVAudioSession.sharedInstance().outputVolume
        tracker.reset(initialVolume: currentVolume)
        isObserving = true

        bridge.startObserving { @Sendable [weak self] newVolume, now in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.currentVolume = newVolume
                if self.shouldIgnoreProgrammaticChange?() == true {
                    self.tracker.syncBaselineVolume(newVolume)
                    return
                }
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
        bridge.stopObserving()
        onDoublePress = nil
    }
}
