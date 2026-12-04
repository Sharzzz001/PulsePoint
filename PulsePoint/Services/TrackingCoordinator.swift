import Foundation
import Observation
import SwiftData

/// Pure-Swift cue phrasing & zone-hysteresis helper (easily unit-tested).
struct CueFormattingAndZoneState: Sendable {
    private var lastAnnouncedZone: Int?
    private var pendingZone: Int?
    private var pendingZoneSince: Date?
    private var aboveCeilingSince: Date?
    private var lastGuardrailAlertTime: Date = .distantPast

    mutating func reset() {
        lastAnnouncedZone = nil
        pendingZone = nil
        pendingZoneSince = nil
        aboveCeilingSince = nil
        lastGuardrailAlertTime = .distantPast
    }

    static func formatCueText(
        bpm: Double,
        zone: HeartRateZoneDefinition,
        elapsed: TimeInterval,
        format: SpeechFormat,
        prefix: String? = nil
    ) -> String {
        let roundedBPM = Int(bpm.rounded())
        let core: String
        switch format {
        case .bpmOnly:
            core = "\(roundedBPM) BPM"
        case .bpmAndZone:
            core = "\(roundedBPM), Zone \(zone.number)"
        case .bpmZoneAndElapsed:
            let mins = Int(elapsed) / 60
            let secs = Int(elapsed) % 60
            let timePhrase = mins > 0 ? "\(mins) minutes" : "\(secs) seconds"
            core = "\(roundedBPM), Zone \(zone.number), \(timePhrase)"
        }
        if let prefix, !prefix.isEmpty {
            return "\(prefix). \(core)"
        }
        return core
    }

    /// Evaluates whether a sustained zone change or target-ceiling alert should fire.
    mutating func evaluateZoneAlerts(
        zoneNumber: Int,
        timestamp: Date,
        config: TriggerConfiguration
    ) -> CueTriggerSource? {
        // Initialize first baseline zone silently
        if lastAnnouncedZone == nil {
            lastAnnouncedZone = zoneNumber
        }

        // 1. Target zone ceiling guardrail alert
        if config.targetCeilingEnabled && zoneNumber > config.targetCeilingZone {
            if let since = aboveCeilingSince {
                if timestamp.timeIntervalSince(since) >= config.targetCeilingHoldSeconds,
                   timestamp.timeIntervalSince(lastGuardrailAlertTime) >= 30.0 {
                    lastGuardrailAlertTime = timestamp
                    aboveCeilingSince = timestamp
                    lastAnnouncedZone = zoneNumber
                    return .zoneGuardrail
                }
            } else {
                aboveCeilingSince = timestamp
            }
        } else {
            aboveCeilingSince = nil
        }

        // 2. Zone transition alert with hysteresis dwell
        if config.zoneChangeAlertsEnabled, let currentBase = lastAnnouncedZone, zoneNumber != currentBase {
            if pendingZone == zoneNumber, let since = pendingZoneSince {
                if timestamp.timeIntervalSince(since) >= config.zoneChangeHysteresisSeconds {
                    lastAnnouncedZone = zoneNumber
                    pendingZone = nil
                    pendingZoneSince = nil
                    return .zoneChange
                }
            } else {
                pendingZone = zoneNumber
                pendingZoneSince = timestamp
            }
        } else {
            pendingZone = nil
            pendingZoneSince = nil
        }

        return nil
    }
}

struct LiveSamplePoint: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let bpm: Double
    let zoneNumber: Int
    let isStationary: Bool
}

struct LiveCueLogItem: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let source: CueTriggerSource
    let bpm: Double
    let zoneNumber: Int
    let text: String
}

enum SessionLifecycleState: Equatable, Sendable {
    case idle
    case probing(secondsRemaining: Int)
    case active
}

/// Central coordinator orchestrating tracking sessions, audio cues, triggers, Rest analytics, and SwiftData.
@Observable
@MainActor
final class TrackingCoordinator {
    static let shared = TrackingCoordinator()

    let settings: SettingsStore
    let audioCoordinator: AudioCoordinator
    let headMotionDetector = HeadMotionDetector()
    let volumeDetector = VolumeDoublePressDetector()
    let stationaryTracker = StationaryMotionTracker()

    private let healthKitProvider = HealthKitHeartRateProvider()
    private let simulatedProvider = SimulatedHeartRateProvider()
    private weak var activeProvider: (any HeartRateProviding)?

    private var modelContext: ModelContext?
    private var streamTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var intervalTask: Task<Void, Never>?

    private var sessionStartDate: Date?
    private var lastSampleTimestamp: Date?
    private var zoneSecondsAccumulated: [Int] = [0, 0, 0, 0, 0]
    private var recordedSamples: [LiveSamplePoint] = []
    private var recordedCues: [LiveCueLogItem] = []
    private var cueState = CueFormattingAndZoneState()
    private var lastRestHighAlertTime: Date = .distantPast

    // MARK: - Observable UI State

    var selectedMode: TrackingMode = .activity
    var lifecycleState: SessionLifecycleState = .idle
    var resolvedEngine: ResolvedHeartRateEngine?
    var currentBPM: Double?
    var currentZone: HeartRateZoneDefinition?
    var elapsedSeconds: TimeInterval = 0
    var liveChartSamples: [LiveSamplePoint] = []
    var recentCues: [LiveCueLogItem] = []
    var liveRestAnalysis: RestAnalysisResult?
    var statusBannerMessage: String?
    var entitlementWarningMessage: String?
    var latestAppleRestingHR: Double?

    var isSessionRunning: Bool {
        lifecycleState != .idle
    }

    init(settings: SettingsStore = .shared) {
        self.settings = settings
        let audio = AudioCoordinator(settings: settings)
        self.audioCoordinator = audio
        self.volumeDetector.attachIgnorePredicate { [weak audio] in
            audio?.isRestoringSystemVolume ?? false
        }
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
        Task {
            await refreshAppleRestingHR()
        }
    }

    func refreshAppleRestingHR() async {
        latestAppleRestingHR = await healthKitProvider.fetchLatestAppleRestingHeartRate()
    }

    // MARK: - Start / Stop Control (Strictly Manual)

    func startCurrentMode() {
        startSession(mode: selectedMode)
    }

    func startSession(mode: TrackingMode) {
        guard !isSessionRunning else { return }

        selectedMode = mode
        sessionStartDate = Date()
        lastSampleTimestamp = nil
        elapsedSeconds = 0
        zoneSecondsAccumulated = [0, 0, 0, 0, 0]
        recordedSamples.removeAll()
        recordedCues.removeAll()
        liveChartSamples.removeAll()
        recentCues.removeAll()
        currentBPM = nil
        currentZone = nil
        liveRestAnalysis = nil
        entitlementWarningMessage = nil
        statusBannerMessage = nil
        cueState.reset()

        let cfg = settings.triggers
        let useSimulation = cfg.useSimulatedHeartRate || !HealthKitHeartRateProvider.isHealthKitCapableBuild

        if !HealthKitHeartRateProvider.isHealthKitCapableBuild && !cfg.useSimulatedHeartRate {
            entitlementWarningMessage = "Sideload build detected (no HealthKit entitlement). Switched to Simulated HR Mode."
        }

        let provider: any HeartRateProviding = useSimulation ? simulatedProvider : healthKitProvider
        activeProvider = provider
        lifecycleState = .active

        // Keepalive is only needed when no HKWorkoutSession keeps background execution alive OR when Volume KVO runs in pocket.
        let needsKeepalive = useSimulation
            || (mode == .activity && (cfg.activityEnginePreference != .standaloneOnly || cfg.volumeDoublePressEnabled))
        audioCoordinator.updateKeepalive(needed: needsKeepalive)

        if mode == .activity {
            startActivityTriggers(config: cfg)
        } else {
            stationaryTracker.start()
        }

        startElapsedClock()

        let stream = provider.start(
            mode: mode,
            preference: cfg.activityEnginePreference,
            probeSeconds: cfg.autoProbeSeconds,
            discardWorkoutOnStop: cfg.discardHealthWorkoutOnStop
        )

        streamTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self else { break }
                self.handleProviderEvent(event)
            }
        }
    }

    func stopSession() async {
        guard isSessionRunning else { return }

        streamTask?.cancel()
        streamTask = nil
        tickTask?.cancel()
        tickTask = nil
        intervalTask?.cancel()
        intervalTask = nil

        headMotionDetector.stop()
        volumeDetector.stop()
        stationaryTracker.stop()
        audioCoordinator.stopAllAudio()

        if let provider = activeProvider {
            await provider.stop()
            activeProvider = nil
        }

        persistCurrentSessionIfValid()
        lifecycleState = .idle
        statusBannerMessage = nil
    }

    /// Triggers an immediate spoken heart rate cue (used by Test button, Nod, Shake, Volume, or AppIntents).
    @discardableResult
    func speakCurrentHeartRate(source: CueTriggerSource, speakAloud: Bool = true) -> String {
        let cfg = settings.triggers

        if let bpm = currentBPM {
            let zone = currentZone ?? settings.zone(for: bpm)
            let prefix: String? = switch source {
            case .zoneGuardrail: "Heart rate high"
            case .zoneChange: "Entering Zone \(zone.number)"
            default: nil
            }
            let phrase = CueFormattingAndZoneState.formatCueText(
                bpm: bpm,
                zone: zone,
                elapsed: elapsedSeconds,
                format: cfg.speechFormat,
                prefix: prefix
            )
            if speakAloud {
                audioCoordinator.speak(phrase, rate: cfg.speechRate, volume: cfg.cueSpeechVolume)
            }
            logCue(source: source, bpm: bpm, zoneNumber: zone.number, text: phrase)
            return phrase
        } else if source == .manualTest {
            let demoBPM = 138.0
            let zone = settings.zone(for: demoBPM)
            let phrase = CueFormattingAndZoneState.formatCueText(
                bpm: demoBPM,
                zone: zone,
                elapsed: elapsedSeconds,
                format: cfg.speechFormat,
                prefix: "Audio test"
            )
            if speakAloud {
                audioCoordinator.speak(phrase, rate: cfg.speechRate, volume: cfg.cueSpeechVolume)
            }
            return phrase
        } else {
            return "No active heart rate sample yet. Start Activity Mode in PulsePoint first."
        }
    }

    func refreshLiveTriggerSettings() {
        let cfg = settings.triggers
        headMotionDetector.updateConfiguration(cfg)
        volumeDetector.updateConfiguration(cfg)
        if isSessionRunning && selectedMode == .activity {
            restartIntervalTimerIfNeeded()
        }
    }

    // MARK: - Private Event Handling

    private func handleProviderEvent(_ event: HeartRateProviderEvent) {
        switch event {
        case .statusChanged(let state):
            switch state {
            case .idle:
                break
            case .probingExternalWorkout(let remaining):
                lifecycleState = .probing(secondsRemaining: remaining)
                statusBannerMessage = "Checking HealthKit for active running apps (\(remaining)s)…"
            case .active(let engine):
                lifecycleState = .active
                resolvedEngine = engine
                switch engine {
                case .companionListener:
                    statusBannerMessage = "Companion Mode active (listening alongside running app)."
                case .standaloneWorkout:
                    statusBannerMessage = selectedMode == .rest
                        ? "Rest Mode active via AirPods optical sensor."
                        : "Standalone Workout active (AirPods sensor enabled)."
                case .autoFallbackToCompanion:
                    statusBannerMessage = "External workout detected — handed off to Companion Mode."
                case .simulated:
                    statusBannerMessage = "Simulated HR Mode active (for UI & trigger testing)."
                }
            case .entitlementUnavailable(let message):
                entitlementWarningMessage = message
                statusBannerMessage = "HealthKit unavailable on current signing profile."
            case .permissionDenied:
                entitlementWarningMessage = "Apple Health permission denied. Grant Heart Rate access in Settings > Health."
            case .failed(let message):
                statusBannerMessage = "Sensor notice: \(message)"
            }

        case .reading(let reading):
            processIncomingReading(reading)
        }
    }

    private func processIncomingReading(_ reading: HeartRateReading) {
        let bpm = reading.bpm
        guard bpm >= 25 && bpm <= 240 else { return }

        let zone = settings.zone(for: bpm)
        currentBPM = bpm
        currentZone = zone

        // Accumulate seconds in zone based on delta since last sample
        if let lastTime = lastSampleTimestamp {
            let delta = min(10, max(1, Int(reading.timestamp.timeIntervalSince(lastTime).rounded())))
            let idx = min(max(zone.number - 1, 0), 4)
            zoneSecondsAccumulated[idx] += delta
        }
        lastSampleTimestamp = reading.timestamp

        let stationary = selectedMode == .rest ? stationaryTracker.isStationary : false
        let sample = LiveSamplePoint(
            timestamp: reading.timestamp,
            bpm: bpm,
            zoneNumber: zone.number,
            isStationary: stationary
        )
        recordedSamples.append(sample)
        liveChartSamples.append(sample)
        if liveChartSamples.count > 90 {
            liveChartSamples.removeFirst(liveChartSamples.count - 90)
        }

        if selectedMode == .activity {
            if let zoneAlert = cueState.evaluateZoneAlerts(
                zoneNumber: zone.number,
                timestamp: reading.timestamp,
                config: settings.triggers
            ) {
                speakCurrentHeartRate(source: zoneAlert)
            }
        } else {
            // Recompute Rest Mode stationary analytics live
            let restInputs = recordedSamples.map {
                RestSampleInput(timestamp: $0.timestamp, bpm: $0.bpm, isStationary: $0.isStationary)
            }
            liveRestAnalysis = RestMetricsAnalyzer.analyze(samples: restInputs)

            // Optional elevated stationary HR alert in Rest Mode
            let cfg = settings.triggers
            if cfg.restHighHRAlertEnabled && stationary && Int(bpm.rounded()) >= cfg.restHighHRThresholdBPM {
                if reading.timestamp.timeIntervalSince(lastRestHighAlertTime) >= 60.0 {
                    lastRestHighAlertTime = reading.timestamp
                    audioCoordinator.speak(
                        "Elevated resting heart rate, \(Int(bpm.rounded())) BPM",
                        rate: cfg.speechRate,
                        volume: cfg.cueSpeechVolume
                    )
                }
            }
        }
    }

    private func startActivityTriggers(config: TriggerConfiguration) {
        restartIntervalTimerIfNeeded()

        headMotionDetector.start(config: config) { [weak self] gesture in
            guard let self, self.isSessionRunning, self.selectedMode == .activity else { return }
            self.speakCurrentHeartRate(source: gesture == .nod ? .headNod : .headShake)
        }

        volumeDetector.start(config: config) { [weak self] in
            guard let self, self.isSessionRunning, self.selectedMode == .activity else { return }
            self.speakCurrentHeartRate(source: .volumeDoublePress)
        }
    }

    private func restartIntervalTimerIfNeeded() {
        intervalTask?.cancel()
        intervalTask = nil

        let cfg = settings.triggers
        guard cfg.intervalEnabled else { return }
        let interval = cfg.intervalDurationSeconds

        intervalTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isSessionRunning, self.selectedMode == .activity else { break }
                if self.settings.triggers.intervalEnabled && self.currentBPM != nil {
                    self.speakCurrentHeartRate(source: .interval)
                }
            }
        }
    }

    private func startElapsedClock() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let start = self.sessionStartDate else { break }
                self.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }
    }

    private func logCue(source: CueTriggerSource, bpm: Double, zoneNumber: Int, text: String) {
        let item = LiveCueLogItem(timestamp: Date(), source: source, bpm: bpm, zoneNumber: zoneNumber, text: text)
        recordedCues.insert(item, at: 0)
        recentCues = Array(recordedCues.prefix(15))
    }

    private func persistCurrentSessionIfValid() {
        guard let modelContext, let start = sessionStartDate else { return }
        let end = Date()
        guard !recordedSamples.isEmpty || end.timeIntervalSince(start) >= 3 else { return }

        let bpms = recordedSamples.map(\.bpm)
        let avg = bpms.isEmpty ? 0 : bpms.reduce(0, +) / Double(bpms.count)
        let minVal = bpms.min() ?? 0
        let maxVal = bpms.max() ?? 0
        let engine = resolvedEngine ?? .simulated

        let restAnalysis: RestAnalysisResult? = selectedMode == .rest
            ? RestMetricsAnalyzer.analyze(samples: recordedSamples.map {
                RestSampleInput(timestamp: $0.timestamp, bpm: $0.bpm, isStationary: $0.isStationary)
            })
            : nil

        let session = PulseSession(
            mode: selectedMode,
            engine: engine,
            startDate: start,
            endDate: end,
            avgBPM: avg,
            minBPM: minVal,
            maxBPM: maxVal,
            calculatedRestingHR: restAnalysis?.sessionRestingHR,
            hrDriftBPM: restAnalysis?.hrDriftBPM,
            sampleVariabilityIndex: restAnalysis?.sampleVariabilityIndex,
            stationaryRatio: restAnalysis?.stationaryRatio,
            zoneSeconds: zoneSecondsAccumulated,
            triggerCalloutCount: recordedCues.count,
            isSimulated: engine == .simulated
        )

        for sample in recordedSamples {
            let point = HRSamplePoint(
                timestamp: sample.timestamp,
                bpm: sample.bpm,
                zoneNumber: sample.zoneNumber,
                isStationary: sample.isStationary
            )
            point.session = session
            session.samples.append(point)
        }

        for cue in recordedCues {
            let event = CueEvent(
                timestamp: cue.timestamp,
                triggerSource: cue.source,
                bpm: cue.bpm,
                zoneNumber: cue.zoneNumber,
                spokenText: cue.text
            )
            event.session = session
            session.cueEvents.append(event)
        }

        modelContext.insert(session)
        try? modelContext.save()
    }
}
