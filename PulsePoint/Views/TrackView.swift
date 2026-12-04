import Charts
import SwiftUI

struct TrackView: View {
    @Environment(TrackingCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var bindableCoordinator = coordinator
        @Bindable var settings = coordinator.settings

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    modeSwitcher(selectedMode: $bindableCoordinator.selectedMode)

                    if coordinator.selectedMode == .activity {
                        activityGuidanceBanner
                    } else {
                        restBatteryNoticeBanner
                    }

                    if let warning = coordinator.entitlementWarningMessage {
                        warningBanner(text: warning, tint: .orange, icon: "exclamationmark.triangle.fill")
                    }

                    if coordinator.audioCoordinator.isInterruptedByCallOrSystem {
                        warningBanner(
                            text: "Call or system audio active — voice cues yielded cleanly.",
                            tint: .blue,
                            icon: "phone.fill"
                        )
                    }

                    liveTelemetryCard

                    startStopButton

                    if coordinator.selectedMode == .activity {
                        activityConfigurationSection(settings: settings)
                    } else {
                        restMetricsLiveSection(settings: settings)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Track")
        }
    }

    // MARK: - Mode Picker & Notices

    private func modeSwitcher(selectedMode: Binding<TrackingMode>) -> some View {
        VStack(spacing: 6) {
            Picker("Tracking Mode", selection: selectedMode) {
                ForEach(TrackingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(coordinator.isSessionRunning)

            if coordinator.isSessionRunning {
                Text("Stop the active session to switch between Activity and Rest Mode.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var activityGuidanceBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Start Your Running App First")
                    .font(.caption.weight(.semibold))
                Text("Start your running app first, then tap Start here. Auto-Detect checks HealthKit for 8s so active workouts are never interrupted, and music & calls keep working normally.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private var restBatteryNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "battery.50percent")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("AirPods Battery Notice")
                    .font(.caption.weight(.semibold))
                Text("Rest Mode keeps AirPods Pro 3 optical heart rate sensors active continuously in the background, which drains AirPods battery faster than normal listening. Media playback and phone calls continue working normally.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func warningBanner(text: String, tint: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(12)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Live Telemetry

    private var liveTelemetryCard: some View {
        VStack(spacing: 12) {
            HStack {
                if let status = coordinator.statusBannerMessage {
                    Text(status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Manual Start Only — Ready")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(DurationFormatter.clockString(coordinator.elapsedSeconds))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }

            HStack(alignment: .lastTextBaseline, spacing: 12) {
                if let bpm = coordinator.currentBPM {
                    Text("\(Int(bpm.rounded()))")
                        .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(coordinator.currentZone?.color ?? .primary)
                } else {
                    Text("--")
                        .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text("BPM")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let zone = coordinator.currentZone {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(zone.shortLabel)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(zone.color)
                        Text(zone.name)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(zone.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            if coordinator.liveChartSamples.count >= 2 {
                Chart(coordinator.liveChartSamples) { point in
                    LineMark(
                        x: .value("Time", point.timestamp),
                        y: .value("BPM", point.bpm)
                    )
                    .foregroundStyle(coordinator.selectedMode == .activity ? Color.accentColor : Color.teal)
                    .interpolationMethod(.catmullRom)
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 90)
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(.tertiarySystemGroupedBackground))
                    .frame(height: 90)
                    .overlay {
                        Text(coordinator.isSessionRunning ? "Waiting for live heart rate samples…" : "Start tracking to view live HR graph")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var startStopButton: some View {
        Button {
            if coordinator.isSessionRunning {
                Task { await coordinator.stopSession() }
            } else {
                coordinator.startCurrentMode()
            }
        } label: {
            HStack {
                Image(systemName: coordinator.isSessionRunning ? "stop.fill" : "play.fill")
                Text(coordinator.isSessionRunning ? "Stop \(coordinator.selectedMode.displayName) Mode" : "Start \(coordinator.selectedMode.displayName) Mode")
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(.white)
            .background(
                coordinator.isSessionRunning
                    ? Color.red.gradient
                    : (coordinator.selectedMode == .activity ? Color.accentColor.gradient : Color.teal.gradient),
                in: RoundedRectangle(cornerRadius: 14)
            )
        }
    }

    // MARK: - Activity Configuration & Triggers

    private func activityConfigurationSection(settings: SettingsStore) -> some View {
        @Bindable var s = settings
        return VStack(spacing: 12) {
            // Test Cue & Recent Cue Feed
            HStack {
                Button {
                    coordinator.speakCurrentHeartRate(source: .manualTest)
                } label: {
                    Label("Test Audio Cue", systemImage: "speaker.wave.2.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            // Engine Mode Card
            VStack(alignment: .leading, spacing: 10) {
                Text("Running App Coexistence Engine")
                    .font(.subheadline.weight(.semibold))

                Picker("Engine", selection: $s.triggers.activityEnginePreference) {
                    ForEach(ActivityEnginePreference.allCases) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .pickerStyle(.menu)
                .disabled(coordinator.isSessionRunning)

                Text(s.triggers.activityEnginePreference.description)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Toggle("Discard Apple Health workout on stop (avoid duplicate workouts)", isOn: $s.triggers.discardHealthWorkoutOnStop)
                    .font(.caption)
                    .disabled(coordinator.isSessionRunning)
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            // 1. Timed Interval Cues
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Timed Interval Callouts", isOn: $s.triggers.intervalEnabled)
                    .font(.subheadline.weight(.semibold))
                    .onChange(of: s.triggers.intervalEnabled) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }

                if s.triggers.intervalEnabled {
                    HStack {
                        Stepper(
                            "Every \(s.triggers.intervalValue) \(s.triggers.intervalUnit.shortUnit)",
                            value: $s.triggers.intervalValue,
                            in: s.triggers.intervalUnit == .seconds ? 5...180 : 1...30,
                            step: s.triggers.intervalUnit == .seconds ? 5 : 1
                        )
                        .onChange(of: s.triggers.intervalValue) { _, _ in
                            coordinator.refreshLiveTriggerSettings()
                        }

                        Picker("Unit", selection: $s.triggers.intervalUnit) {
                            Text("Sec").tag(IntervalCadenceUnit.seconds)
                            Text("Min").tag(IntervalCadenceUnit.minutes)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 110)
                        .onChange(of: s.triggers.intervalUnit) { _, newUnit in
                            if newUnit == .minutes && s.triggers.intervalValue > 30 {
                                s.triggers.intervalValue = 1
                            } else if newUnit == .seconds && s.triggers.intervalValue < 5 {
                                s.triggers.intervalValue = 30
                            }
                            coordinator.refreshLiveTriggerSettings()
                        }
                    }

                    Picker("Callout Phrase", selection: $s.triggers.speechFormat) {
                        ForEach(SpeechFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            // 2. Zero-Touch Zone Alerts
            VStack(alignment: .leading, spacing: 10) {
                Text("Zero-Touch Pocket Alerts")
                    .font(.subheadline.weight(.semibold))

                Toggle("Callout on Zone Change (5s hold)", isOn: $s.triggers.zoneChangeAlertsEnabled)
                    .font(.subheadline)

                Toggle("Target Zone Ceiling Alert", isOn: $s.triggers.targetCeilingEnabled)
                    .font(.subheadline)

                if s.triggers.targetCeilingEnabled {
                    Picker("Alert above Zone", selection: $s.triggers.targetCeilingZone) {
                        ForEach(1...4, id: \.self) { z in
                            Text("Zone \(z)").tag(z)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            // 3. AirPods Head Nod & Shake Triggers
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("AirPods Head Gestures")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(coordinator.headMotionDetector.isConnected ? "Motion Ready" : "Connect AirPods")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(coordinator.headMotionDetector.isConnected ? .green : .secondary)
                }

                Toggle("Head Nod to Callout HR", isOn: $s.triggers.headNodEnabled)
                    .onChange(of: s.triggers.headNodEnabled) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }

                if s.triggers.headNodEnabled {
                    Toggle("Require Double Nod (extra stride protection)", isOn: $s.triggers.headNodDoubleRequired)
                        .font(.caption)
                        .onChange(of: s.triggers.headNodDoubleRequired) { _, _ in
                            coordinator.refreshLiveTriggerSettings()
                        }

                    Picker("Nod Sensitivity", selection: $s.triggers.headNodSensitivity) {
                        ForEach(GestureSensitivity.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: s.triggers.headNodSensitivity) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }
                }

                Divider()

                Toggle("Head Shake (Left-Right) to Callout HR", isOn: $s.triggers.headShakeEnabled)
                    .onChange(of: s.triggers.headShakeEnabled) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }

                if s.triggers.headShakeEnabled {
                    Picker("Shake Sensitivity", selection: $s.triggers.headShakeSensitivity) {
                        ForEach(GestureSensitivity.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: s.triggers.headShakeSensitivity) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }
                }

                if let lastGesture = coordinator.headMotionDetector.lastGestureLabel {
                    Text("Last detected gesture: \(lastGesture)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            // 4. Volume Double-Press + Siri / Action Button
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Volume Button Double-Press", isOn: $s.triggers.volumeDoublePressEnabled)
                    .font(.subheadline.weight(.semibold))
                    .onChange(of: s.triggers.volumeDoublePressEnabled) { _, _ in
                        coordinator.refreshLiveTriggerSettings()
                    }

                Text("Works in pocket during active audio, nudges volume 1–2 ticks, and cannot trigger at 0% or 100%.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if s.triggers.volumeDoublePressEnabled && coordinator.volumeDetector.isAtVolumeBoundary {
                    Text("Volume is currently near 0% or 100% — keep mid-range so presses register.")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }

                Divider()

                Label("Siri / Action Button: Say \"Check heart rate in PulsePoint\" or bind \"Speak Current Heart Rate\" to your Action Button.", systemImage: "mic.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            if !coordinator.recentCues.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent Callouts")
                        .font(.subheadline.weight(.semibold))
                    ForEach(coordinator.recentCues.prefix(5)) { cue in
                        HStack {
                            Text(cue.source.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                            Text(cue.text)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(cue.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    // MARK: - Rest Mode Live Metrics

    private func restMetricsLiveSection(settings: SettingsStore) -> some View {
        @Bindable var s = settings
        let analysis = coordinator.liveRestAnalysis

        return VStack(spacing: 12) {
            HStack {
                Label(
                    coordinator.stationaryTracker.statusDescription,
                    systemImage: coordinator.stationaryTracker.isStationary ? "figure.stand" : "figure.walk"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(coordinator.stationaryTracker.isStationary ? .teal : .orange)
                Spacer()
                if let ratio = analysis?.stationaryRatio {
                    Text("\(Int((ratio * 100).rounded()))% Stationary")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                RestMetricTile(
                    title: "Session Resting HR",
                    value: analysis.map { "\(Int($0.sessionRestingHR.rounded())) BPM" } ?? "--",
                    subtitle: "Lowest sustained stationary",
                    tint: .teal
                )
                RestMetricTile(
                    title: "Min / Avg / Max",
                    value: analysis.map { "\(Int($0.minBPM.rounded())) / \(Int($0.avgBPM.rounded())) / \(Int($0.maxBPM.rounded()))" } ?? "--",
                    subtitle: "Overall session BPM",
                    tint: .primary
                )
                RestMetricTile(
                    title: "HR Drift",
                    value: analysis.map {
                        let sign = $0.hrDriftBPM >= 0 ? "+" : ""
                        return "\(sign)\(String(format: "%.1f", $0.hrDriftBPM)) BPM"
                    } ?? "--",
                    subtitle: "Late vs early stationary",
                    tint: .blue
                )
                RestMetricTile(
                    title: "Sample Stability",
                    value: analysis.map { String(format: "%.0f ms", $0.sampleVariabilityIndex) } ?? "--",
                    subtitle: "Sample-interval index",
                    tint: .purple
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Elevated Stationary HR Alert", isOn: $s.triggers.restHighHRAlertEnabled)
                    .font(.subheadline.weight(.semibold))

                if s.triggers.restHighHRAlertEnabled {
                    Stepper(
                        "Alert at \(s.triggers.restHighHRThresholdBPM) BPM while stationary",
                        value: $s.triggers.restHighHRThresholdBPM,
                        in: 75...150,
                        step: 5
                    )
                    .font(.caption)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct RestMetricTile: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
