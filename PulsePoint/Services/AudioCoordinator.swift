@preconcurrency import AVFoundation
import Foundation
import Observation

private final class NotificationTokenBag: @unchecked Sendable {
    var tokens: [NSObjectProtocol] = []

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

/// Manages speech callouts with just-in-time audio ducking, media coexistence, and phone call handoff.
/// Intentionally avoids MPRemoteCommandCenter so Spotify, Apple Music, and Runna keep Lock Screen & stem controls.
@Observable
@MainActor
final class AudioCoordinator: NSObject {
    private(set) var isAirPodsOrHeadphonesConnected: Bool = false
    private(set) var activeOutputRouteName: String = "iPhone Speaker"
    private(set) var isInterruptedByCallOrSystem: Bool = false
    private(set) var isKeepaliveActive: Bool = false

    private let synthesizer = AVSpeechSynthesizer()
    private let audioSession = AVAudioSession.sharedInstance()
    private var keepalivePlayer: AVAudioPlayer?
    private var shouldRunKeepalive: Bool = false
    private let tokenBag = NotificationTokenBag()

    override init() {
        super.init()
        synthesizer.delegate = self
        refreshAudioRoute()
        registerNotifications()
    }

    func updateKeepalive(needed: Bool) {
        shouldRunKeepalive = needed
        if needed && !isInterruptedByCallOrSystem {
            startSilentKeepaliveIfNeeded()
        } else {
            stopSilentKeepalive()
        }
    }

    func speak(_ text: String, rate: Float = 0.50) {
        guard !isInterruptedByCallOrSystem else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        configureSessionForSpeech()

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.volume = 1.0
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

    // MARK: - Private Audio Session Configuration

    private func configureSessionForSpeech() {
        do {
            try audioSession.setCategory(
                .playback,
                mode: .voicePrompt,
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

    private func registerNotifications() {
        let center = NotificationCenter.default
        let interruptObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] notification in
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
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAudioRoute()
            }
        }

        tokenBag.tokens = [interruptObs, routeObs]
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
