import Foundation
@preconcurrency import HealthKit

/// Events emitted by HeartRateProviding implementations.
enum HeartRateProviderEvent: Sendable {
    case reading(HeartRateReading)
    case statusChanged(HeartRateProviderState)
}

/// Live ingestion state surfaced cleanly to the UI.
enum HeartRateProviderState: Equatable, Sendable {
    case idle
    case probingExternalWorkout(secondsRemaining: Int)
    case active(engine: ResolvedHeartRateEngine)
    case entitlementUnavailable(message: String)
    case permissionDenied
    case failed(message: String)
}

/// Pure-Swift decision helper deciding whether Auto-Detect should stay in Companion Mode or escalate.
enum AutoDetectProbeEvaluator: Sendable {
    static func shouldStayCompanion(
        recentSampleCount: Int,
        receivedLiveSampleDuringProbe: Bool
    ) -> Bool {
        recentSampleCount > 0 || receivedLiveSampleDuringProbe
    }
}

@MainActor
protocol HeartRateProviding: AnyObject {
    func start(
        mode: TrackingMode,
        preference: ActivityEnginePreference,
        probeSeconds: TimeInterval,
        discardWorkoutOnStop: Bool
    ) -> AsyncStream<HeartRateProviderEvent>

    func stop() async
}

// MARK: - Simulated Heart Rate Provider (Simulator & Free-ID Sideload Testing)

@MainActor
final class SimulatedHeartRateProvider: HeartRateProviding {
    private var streamTask: Task<Void, Never>?

    func start(
        mode: TrackingMode,
        preference: ActivityEnginePreference,
        probeSeconds: TimeInterval,
        discardWorkoutOnStop: Bool
    ) -> AsyncStream<HeartRateProviderEvent> {
        stopSync()

        return AsyncStream { continuation in
            continuation.yield(.statusChanged(.active(engine: .simulated)))

            self.streamTask = Task { [weak self] in
                let start = Date()
                var step = 0
                while !Task.isCancelled {
                    let elapsed = Date().timeIntervalSince(start)
                    let bpm = Self.syntheticBPM(mode: mode, elapsed: elapsed, step: step)
                    let reading = HeartRateReading(
                        timestamp: Date(),
                        bpm: bpm,
                        sourceName: "Simulated AirPods Pro 3",
                        isSimulated: true
                    )
                    continuation.yield(.reading(reading))
                    step += 1
                    try? await Task.sleep(for: .seconds(2))
                }
                _ = self
                continuation.finish()
            }
        }
    }

    func stop() async {
        stopSync()
    }

    private func stopSync() {
        streamTask?.cancel()
        streamTask = nil
    }

    private static func syntheticBPM(mode: TrackingMode, elapsed: TimeInterval, step: Int) -> Double {
        let jitter = Double((step * 7) % 5) - 2.0
        switch mode {
        case .activity:
            // Realistic warmup -> Zone 3/4 waves -> recovery oscillation
            let warmup = min(1.0, elapsed / 45.0)
            let wave = sin(elapsed / 25.0) * 16.0
            let base = 112.0 + warmup * 42.0 + wave + jitter
            return min(max(base, 85.0), 186.0)
        case .rest:
            // Gradual settling from mild elevation down toward 56-60 BPM
            let settle = exp(-elapsed / 90.0) * 18.0
            let driftWave = sin(elapsed / 40.0) * 2.0
            return max(50.0, 57.0 + settle + driftWave + jitter * 0.5)
        }
    }
}

// MARK: - HealthKit Heart Rate Provider (Safe Auto-Detect + Companion + Standalone)

@MainActor
final class HealthKitHeartRateProvider: NSObject, HeartRateProviding {
    private let healthStore = HKHealthStore()
    private let heartRateType = HKQuantityType(.heartRate)
    private let bpmUnit = HKUnit.count().unitDivided(by: .minute())

    private var continuation: AsyncStream<HeartRateProviderEvent>.Continuation?
    private var observerQuery: HKObserverQuery?
    private var anchoredQuery: HKAnchoredObjectQuery?
    private var anchor: HKQueryAnchor?
    private var probeTask: Task<Void, Never>?

    private var receivedLiveSample = false
    private var ownsWorkoutSession = false
    private var discardWorkoutOnStop = true
    private var currentMode: TrackingMode = .activity

    #if os(iOS)
    private var workoutSessionStorage: AnyObject?
    private var workoutBuilderStorage: AnyObject?
    #endif

    static var isHealthKitCapableBuild: Bool {
        #if SIDELOAD_NO_HEALTHKIT
        return false
        #else
        return HKHealthStore.isHealthDataAvailable()
        #endif
    }

    func start(
        mode: TrackingMode,
        preference: ActivityEnginePreference,
        probeSeconds: TimeInterval,
        discardWorkoutOnStop: Bool
    ) -> AsyncStream<HeartRateProviderEvent> {
        cleanupImmediate()
        self.currentMode = mode
        self.discardWorkoutOnStop = discardWorkoutOnStop
        self.receivedLiveSample = false

        return AsyncStream { continuation in
            self.continuation = continuation

            guard Self.isHealthKitCapableBuild else {
                continuation.yield(.statusChanged(.entitlementUnavailable(
                    message: "This sideload build omits restricted HealthKit entitlements for Free Apple IDs. Enable Simulated HR Mode in Settings or sign the HealthKit build with Xcode / Paid Developer cert."
                )))
                continuation.finish()
                return
            }

            Task { @MainActor [weak self] in
                await self?.bootstrapHealthKit(
                    mode: mode,
                    preference: preference,
                    probeSeconds: probeSeconds
                )
            }
        }
    }

    func stop() async {
        probeTask?.cancel()
        probeTask = nil

        if let observerQuery {
            healthStore.stop(observerQuery)
            self.observerQuery = nil
        }
        if let anchoredQuery {
            healthStore.stop(anchoredQuery)
            self.anchoredQuery = nil
        }

        await stopWorkoutSessionIfOwned()

        continuation?.finish()
        continuation = nil
    }

    func fetchLatestAppleRestingHeartRate() async -> Double? {
        guard Self.isHealthKitCapableBuild else { return nil }
        let restingType = HKQuantityType(.restingHeartRate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: restingType,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let unit = HKUnit.count().unitDivided(by: .minute())
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                cont.resume(returning: value)
            }
            healthStore.execute(query)
        }
    }

    // MARK: - Private Setup & Safe Probe

    private func bootstrapHealthKit(
        mode: TrackingMode,
        preference: ActivityEnginePreference,
        probeSeconds: TimeInterval
    ) async {
        do {
            let authorized = try await requestAuthorization()
            guard authorized else {
                continuation?.yield(.statusChanged(.permissionDenied))
                continuation?.finish()
                return
            }
        } catch {
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("entitlement") {
                continuation?.yield(.statusChanged(.entitlementUnavailable(
                    message: "HealthKit entitlement missing on the current signing profile. Use Simulated HR Mode for Free Apple ID sideloading."
                )))
            } else {
                continuation?.yield(.statusChanged(.failed(message: message)))
            }
            continuation?.finish()
            return
        }

        // Rest Mode requires an indoor non-GPS HKWorkoutSession to keep AirPods Pro 3 PPG streaming continuously.
        if mode == .rest {
            startStandaloneWorkoutIfSupported(mode: .rest)
            return
        }

        switch preference {
        case .companionOnly:
            continuation?.yield(.statusChanged(.active(engine: .companionListener)))
            startLiveHealthKitQueries(lookbackSeconds: 15)

        case .standaloneOnly:
            startStandaloneWorkoutIfSupported(mode: .activity)

        case .autoDetect:
            await runNonDestructiveProbeAndStart(probeSeconds: probeSeconds)
        }
    }

    private func requestAuthorization() async throws -> Bool {
        let shareTypes: Set<HKSampleType> = [HKWorkoutType.workoutType()]

        let readTypes: Set<HKObjectType> = [
            heartRateType,
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKWorkoutType.workoutType()
        ]

        return try await withCheckedThrowingContinuation { cont in
            healthStore.requestAuthorization(toShare: shareTypes, read: readTypes) { success, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: success)
                }
            }
        }
    }

    /// Checks for existing/incoming HealthKit HR samples before ever touching HKWorkoutSession.
    private func runNonDestructiveProbeAndStart(probeSeconds: TimeInterval) async {
        let recentCount = await queryRecentHeartRateCount(withinSeconds: 15)
        startLiveHealthKitQueries(lookbackSeconds: 15)

        if AutoDetectProbeEvaluator.shouldStayCompanion(
            recentSampleCount: recentCount,
            receivedLiveSampleDuringProbe: receivedLiveSample
        ) {
            continuation?.yield(.statusChanged(.active(engine: .companionListener)))
            return
        }

        let totalSeconds = max(3, Int(probeSeconds.rounded()))
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: totalSeconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                if self.receivedLiveSample {
                    self.continuation?.yield(.statusChanged(.active(engine: .companionListener)))
                    return
                }
                self.continuation?.yield(.statusChanged(.probingExternalWorkout(secondsRemaining: remaining)))
                try? await Task.sleep(for: .seconds(1))
            }

            if Task.isCancelled { return }
            if self.receivedLiveSample {
                self.continuation?.yield(.statusChanged(.active(engine: .companionListener)))
            } else {
                // No external HealthKit workout detected; safely escalate to Standalone HKWorkoutSession
                self.startStandaloneWorkoutIfSupported(mode: .activity)
            }
        }
    }

    private func queryRecentHeartRateCount(withinSeconds seconds: TimeInterval) async -> Int {
        let start = Date().addingTimeInterval(-seconds)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date(), options: .strictStartDate)
        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: heartRateType,
                predicate: predicate,
                limit: 5,
                sortDescriptors: nil
            ) { _, samples, _ in
                cont.resume(returning: samples?.count ?? 0)
            }
            healthStore.execute(query)
        }
    }

    private func startLiveHealthKitQueries(lookbackSeconds: TimeInterval) {
        let queryStart = Date().addingTimeInterval(-lookbackSeconds)
        let predicate = HKQuery.predicateForSamples(withStart: queryStart, end: nil, options: .strictStartDate)
        anchor = nil

        let anchored = HKAnchoredObjectQuery(
            type: heartRateType,
            predicate: predicate,
            anchor: nil,
            limit: HKObjectQueryNoLimit
        ) { [weak self] _, samples, _, newAnchor, _ in
            let parsed = Self.extractReadings(from: samples)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.anchor = newAnchor
                self.emitReadings(parsed)
            }
        }

        anchored.updateHandler = { [weak self] _, samples, _, newAnchor, _ in
            let parsed = Self.extractReadings(from: samples)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.anchor = newAnchor
                self.emitReadings(parsed)
            }
        }

        anchoredQuery = anchored
        healthStore.execute(anchored)

        let observer = HKObserverQuery(sampleType: heartRateType, predicate: predicate) { [weak self] _, completionHandler, _ in
            completionHandler()
            Task { @MainActor [weak self] in
                self?.refreshAnchoredDelta()
            }
        }
        observerQuery = observer
        healthStore.execute(observer)
    }

    private func refreshAnchoredDelta() {
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-30), end: nil, options: .strictStartDate)
        let oneShot = HKAnchoredObjectQuery(
            type: heartRateType,
            predicate: predicate,
            anchor: anchor,
            limit: HKObjectQueryNoLimit
        ) { [weak self] _, samples, _, newAnchor, _ in
            let parsed = Self.extractReadings(from: samples)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let newAnchor { self.anchor = newAnchor }
                self.emitReadings(parsed)
            }
        }
        healthStore.execute(oneShot)
    }

    private func emitReadings(_ readings: [HeartRateReading]) {
        guard !readings.isEmpty else { return }
        receivedLiveSample = true
        for reading in readings {
            continuation?.yield(.reading(reading))
        }
    }

    private nonisolated static func extractReadings(from samples: [HKSample]?) -> [HeartRateReading] {
        guard let quantitySamples = samples as? [HKQuantitySample] else { return [] }
        let unit = HKUnit.count().unitDivided(by: .minute())
        return quantitySamples.sorted { $0.endDate < $1.endDate }.map { sample in
            HeartRateReading(
                timestamp: sample.endDate,
                bpm: sample.quantity.doubleValue(for: unit),
                sourceName: sample.sourceRevision.source.name,
                isSimulated: false
            )
        }
    }

    // MARK: - iOS 26 HKWorkoutSession Standalone / Rest Activation

    private func startStandaloneWorkoutIfSupported(mode: TrackingMode) {
        if #available(iOS 26.0, *) {
            do {
                let config = HKWorkoutConfiguration()
                config.activityType = mode == .rest ? .mindAndBody : .running
                config.locationType = .indoor // Avoids GPS prompt & blue location bar

                let session = try HKWorkoutSession(healthStore: healthStore, configuration: config)
                let builder = session.associatedWorkoutBuilder()
                builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)

                session.delegate = self
                builder.delegate = self

                self.workoutSessionStorage = session
                self.workoutBuilderStorage = builder
                self.ownsWorkoutSession = true

                let startDate = Date()
                session.startActivity(with: startDate)
                builder.beginCollection(withStart: startDate) { [weak self] success, error in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if success {
                            self.continuation?.yield(.statusChanged(.active(engine: .standaloneWorkout)))
                        } else if let error {
                            self.handleWorkoutConflictOrFailure(error)
                        }
                    }
                }
            } catch {
                handleWorkoutConflictOrFailure(error)
            }
        } else {
            // On iOS < 26, stay in passive HealthKit listener mode
            continuation?.yield(.statusChanged(.active(engine: .companionListener)))
            if anchoredQuery == nil {
                startLiveHealthKitQueries(lookbackSeconds: 15)
            }
        }
    }

    private func handleWorkoutConflictOrFailure(_ error: Error) {
        ownsWorkoutSession = false
        workoutSessionStorage = nil
        workoutBuilderStorage = nil

        if let hkError = error as? HKError, hkError.code == .errorAnotherWorkoutSessionStarted {
            // Another app (e.g. Runna) started or owns HKWorkoutSession; yield cleanly to Companion Mode!
            if anchoredQuery == nil {
                startLiveHealthKitQueries(lookbackSeconds: 15)
            }
            continuation?.yield(.statusChanged(.active(engine: .autoFallbackToCompanion)))
        } else {
            continuation?.yield(.statusChanged(.failed(message: error.localizedDescription)))
        }
    }

    private func stopWorkoutSessionIfOwned() async {
        guard ownsWorkoutSession else { return }
        ownsWorkoutSession = false

        if #available(iOS 26.0, *) {
            let session = workoutSessionStorage as? HKWorkoutSession
            let builder = workoutBuilderStorage as? HKLiveWorkoutBuilder
            workoutSessionStorage = nil
            workoutBuilderStorage = nil

            let endDate = Date()
            if let builder {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    builder.endCollection(withEnd: endDate) { [discard = discardWorkoutOnStop, mode = currentMode] _, _ in
                        if mode == .rest || discard {
                            builder.discardWorkout()
                            cont.resume()
                        } else {
                            builder.finishWorkout { _, _ in
                                cont.resume()
                            }
                        }
                    }
                }
            }
            session?.end()
        }
    }

    private func cleanupImmediate() {
        probeTask?.cancel()
        probeTask = nil
        if let observerQuery {
            healthStore.stop(observerQuery)
            self.observerQuery = nil
        }
        if let anchoredQuery {
            healthStore.stop(anchoredQuery)
            self.anchoredQuery = nil
        }
        continuation?.finish()
        continuation = nil
    }
}

@available(iOS 26.0, *)
extension HealthKitHeartRateProvider: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        // Handled through builder & fail delegates
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.handleWorkoutConflictOrFailure(error)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType),
              let stats = workoutBuilder.statistics(for: hrType),
              let quantity = stats.mostRecentQuantity() else {
            return
        }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let bpm = quantity.doubleValue(for: unit)
        let timestamp = stats.mostRecentQuantityDateInterval()?.end ?? Date()

        Task { @MainActor [weak self] in
            guard let self, self.ownsWorkoutSession else { return }
            self.emitReadings([
                HeartRateReading(
                    timestamp: timestamp,
                    bpm: bpm,
                    sourceName: "AirPods / Workout Builder",
                    isSimulated: false
                )
            ])
        }
    }
}
