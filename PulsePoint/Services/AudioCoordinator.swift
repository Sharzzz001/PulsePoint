@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

private final class NotificationTokenBag: @unchecked Sendable {
    var tokens: [NSObjectProtocol] = []

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

/// Pure-Swift guard distinguishing user volume adjustments from post-sleep / route-change max-volume spikes.
struct SystemVolumeGuard: Sendable {
    var rememberedVolume: Float?
    private(set) var lastWakeOrRouteEventAt: Date = .distantPast

    mutating func markWakeOrRouteTransition(at timestamp: Date) {
        lastWakeOrRouteEventAt = timestamp
    }

    /// Evaluates a newly observed outputVolume; returns a volume to restore if a post-sleep max-volume spike occurred.
    mutating func processObservedVolume(
        _ newVolume: Float,
        at timestamp: Date,
        rememberEnabled: Bool,
        isProgrammaticRestore: Bool
    ) -> Float? {
        if isProgrammaticRestore {
            return nil
        }

        let nearWakeOrRouteEvent = timestamp.timeIntervalSince(lastWakeOrRouteEventAt) <= 3.0
        if rememberEnabled,
           nearWakeOrRouteEvent,
           newVolume >= 0.95,
           let saved = rememberedVolume,
           saved <= 0.88 {
            return saved
        }

        rememberedVolume = newVolume
        return nil
    }

    /// Checks current system volume directly on wake/foreground/speech and returns remembered volume if spiked to max.
    func volumeToRestoreOnCheck(currentVolume: Float, rememberEnabled: Bool) -> Float? {
        guard rememberEnabled,
              currentVolume >= 0.95,
              let saved = rememberedVolume,
              saved <= 0.88 else {
            return nil
        }
        return saved
    }
}

/// Manages speech callouts with just-in-time audio ducking, media coexistence, call handoff, and sleep volume memory.
/// Intentionally avoids MPRemoteCommandCenter so Spotify, Apple Music, and Runna keep Lock Screen & stem controls.
@Observable
@MainActor
final class AudioCoordinator: NSObject {
    private(set) var isAirPodsOrHeadphonesConnected: Bool = false
    private(set) var activeOutputRouteName: String = "iPhone Speaker"
    private(set) var isInterruptedByCallOrSystem: Bool = false
    private(set) var isKeepaliveActive: Bool = false
    private(set) var isRestoringSystemVolume: Bool = false

    private let settings: SettingsStore
    private let synthesizer = AVSpeechSynthesizer()
    private let audioSession = AVAudioSession.sharedInstance()
    private let volumeBridge = VolumeKVOBridge()
    private var volumeGuard = SystemVolumeGuard()
    private weak var volumeSlider: UISlider?
    private var keepalivePlayer: AVAudioPlayer?
    private var shouldRunKeepalive: Bool = false
    private var restoreClearTask: Task<Void, Never>?
    private let tokenBag = NotificationTokenBag()

    init(settings: SettingsStore = .shared) {
        self.settings = settings
        super.init()
        synthesizer.delegate = self
        volumeGuard.rememberedVolume = settings.savedSystemVolume
        refreshAudioRoute()
        registerNotifications()
        startObservingSystemVolume()
    }

    func attachVolumeView(_ volumeView: MPVolumeView) {
        volumeSlider = Self.findSlider(in: volumeView)
        restoreVolumeIfSpiked()
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let found = findSlider(in: subview) { return found }
        }
        return nil
    }

    func saveCurrentSystemVolumeExplicitly() {
        let vol = audioSession.outputVolume
        volumeGuard.rememberedVolume = vol
        settings.savedSystemVolume = vol
    }

    func clearRememberedSystemVolume() {
        volumeGuard.rememberedVolume = nil
        settings.savedSystemVolume = nil
    }

    func updateKeepalive(needed: Bool) {
        shouldRunKeepalive = needed
        if needed && !isInterruptedByCallOrSystem {
            startSilentKeepaliveIfNeeded()
        } else {
            stopSilentKeepalive()
        }
    }

    func speak(_ text: String, rate: Float = 0.50, volume: Float = 0.85) {
        guard !isInterruptedByCallOrSystem else { return }

        restoreVolumeIfSpiked()

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        configureSessionForSpeech()

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.volume = min(max(volume, 0.1), 1.0)
        synthesizer.speak(utterance)
    }

    func stopAllAudio() {
        shouldRunKeepalive = false
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        stopSilentKeepalive()
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func refreshAudioRoute() {
        let outputs = audioSession.currentRoute.outputs
        if let preferred = outputs.first {
            activeOutputRouteName = preferred.portName
        } else {
            activeOutputRouteName = "iPhone Speaker"
        }

        isAirPodsOrHeadphonesConnected = outputs.contains { output in
            switch output.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .airPlay:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - Private Audio Session Configuration (Consistent .default mode prevents .voicePrompt max-volume jump)

    private func configureSessionForSpeech() {
        do {
            try audioSession.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers, .duckOthers]
            )
            try audioSession.setActive(true)
        } catch {
            // Best-effort; avoid crashing if an active call holds priority
        }
    }

    private func restoreSessionAfterSpeech() {
        if shouldRunKeepalive && !isInterruptedByCallOrSystem {
            do {
                try audioSession.setCategory(
                    .playback,
                    mode: .default,
                    options: [.mixWithOthers]
                )
                try audioSession.setActive(true)
            } catch {
                // Ignore transient errors
            }
        } else {
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func startSilentKeepaliveIfNeeded() {
        guard keepalivePlayer == nil || keepalivePlayer?.isPlaying == false else { return }
        do {
            try audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try audioSession.setActive(true)
            restoreVolumeIfSpiked()

            if keepalivePlayer == nil {
                let wavData = Self.makeSilentWavData(durationSeconds: 1.0, sampleRate: 8000)
                let player = try AVAudioPlayer(data: wavData)
                player.numberOfLoops = -1
                player.volume = 0.0001
                player.prepareToPlay()
                keepalivePlayer = player
            }
            keepalivePlayer?.play()
            isKeepaliveActive = keepalivePlayer?.isPlaying ?? false
        } catch {
            isKeepaliveActive = false
        }
    }

    private func stopSilentKeepalive() {
        keepalivePlayer?.stop()
        keepalivePlayer = nil
        isKeepaliveActive = false
    }

    private func startObservingSystemVolume() {
        if volumeGuard.rememberedVolume == nil {
            let initial = audioSession.outputVolume
            if initial < 0.95 {
                volumeGuard.rememberedVolume = initial
                settings.savedSystemVolume = initial
            }
        }

        volumeBridge.startObserving { @Sendable [weak self] newVolume, timestamp in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let restoreTarget = self.volumeGuard.processObservedVolume(
                    newVolume,
                    at: timestamp,
                    rememberEnabled: self.settings.triggers.rememberVolumeAfterSleep,
                    isProgrammaticRestore: self.isRestoringSystemVolume
                ) {
                    self.applySystemVolume(restoreTarget)
                } else if !self.isRestoringSystemVolume, self.settings.triggers.rememberVolumeAfterSleep {
                    self.settings.savedSystemVolume = self.volumeGuard.rememberedVolume
                }
            }
        }
    }

    private func restoreVolumeIfSpiked() {
        if let target = volumeGuard.volumeToRestoreOnCheck(
            currentVolume: audioSession.outputVolume,
            rememberEnabled: settings.triggers.rememberVolumeAfterSleep
        ) {
            applySystemVolume(target)
        }
    }

    private func applySystemVolume(_ target: Float) {
        guard let slider = volumeSlider else { return }
        let clamped = min(max(target, 0.0), 1.0)
        isRestoringSystemVolume = true
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
        restoreClearTask?.cancel()
        restoreClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            self?.isRestoringSystemVolume = false
        }
    }

    private func registerNotifications() {
        let center = NotificationCenter.default

        let interruptObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: .main
        ) { @Sendable [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }

        let routeObs = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: audioSession,
            queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.volumeGuard.markWakeOrRouteTransition(at: Date())
                self.refreshAudioRoute()
                self.restoreVolumeIfSpiked()
            }
        }

        let wakeObs = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.volumeGuard.markWakeOrRouteTransition(at: Date())
                self.restoreVolumeIfSpiked()
            }
        }

        let activeObs = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.volumeGuard.markWakeOrRouteTransition(at: Date())
                self.restoreVolumeIfSpiked()
            }
        }

        tokenBag.tokens = [interruptObs, routeObs, wakeObs, activeObs]
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            isInterruptedByCallOrSystem = true
            if synthesizer.isSpeaking {
                synthesizer.stopSpeaking(at: .immediate)
            }
            stopSilentKeepalive()
        case .ended:
            isInterruptedByCallOrSystem = false
            volumeGuard.markWakeOrRouteTransition(at: Date())
            restoreVolumeIfSpiked()
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if shouldRunKeepalive && (options.contains(.shouldResume) || optionsRaw == nil) {
                startSilentKeepaliveIfNeeded()
            }
        @unknown default:
            break
        }
    }

    /// Generates an in-memory 16-bit mono PCM silent WAV buffer (no external asset needed).
    private static func makeSilentWavData(durationSeconds: Double, sampleRate: Int) -> Data {
        let numSamples = max(1, Int(Double(sampleRate) * durationSeconds))
        let dataSize = UInt32(numSamples * 2)
        let chunkSize = UInt32(36) + dataSize
        var data = Data()

        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))        // PCM header size
        appendLE(UInt16(1))         // PCM format
        appendLE(UInt16(1))         // Mono
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))         // Block align
        appendLE(UInt16(16))        // Bits per sample
        appendASCII("data")
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

extension AudioCoordinator: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !synthesizer.isSpeaking else { return }
            self.restoreSessionAfterSpeech()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !synthesizer.isSpeaking else { return }
            self.restoreSessionAfterSpeech()
        }
    }
}
