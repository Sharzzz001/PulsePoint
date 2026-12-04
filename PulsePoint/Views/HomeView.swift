import SwiftData
import SwiftUI

enum DurationFormatter {
    static func clockString(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    static func shortLabel(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 {
            return secs > 0 ? "\(mins)m \(secs)s" : "\(mins)m"
        }
        return "\(mins / 60)h \(mins % 60)m"
    }
}

struct HomeView: View {
    @Environment(TrackingCoordinator.self) private var coordinator
    @Query(sort: \PulseSession.startDate, order: .reverse) private var sessions: [PulseSession]

    @Binding var selectedTab: RootTab
    @Binding var showZoneWizard: Bool
    @State private var showSettings = false

    private var activitySessions: [PulseSession] {
        sessions.filter { $0.mode == .activity }
    }

    private var restSessions: [PulseSession] {
        sessions.filter { $0.mode == .rest }
    }

    private var recentSessions: [PulseSession] {
        Array(sessions.prefix(6))
    }

    private var latestRestHR: Double? {
        restSessions.first?.calculatedRestingHR ?? coordinator.latestAppleRestingHR
    }

    private var weeklyActivitySessions: [PulseSession] {
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        return activitySessions.filter { $0.startDate >= cutoff }
    }

    private var weeklyZoneTotals: [Int] {
        var totals = [0, 0, 0, 0, 0]
        for session in weeklyActivitySessions {
            for idx in 0..<min(5, session.zoneSeconds.count) {
                totals[idx] += session.zoneSeconds[idx]
            }
        }
        return totals
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusBannerCard

                    if coordinator.isSessionRunning {
                        activeSessionBanner
                    }

                    insightsGrid

                    zonesOverviewCard

                    recentSessionsSection
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("PulsePoint")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(showZoneWizard: $showZoneWizard)
                    .environment(coordinator)
            }
        }
    }

    // MARK: - Cards

    private var statusBannerCard: some View {
        HStack(spacing: 12) {
            Image(systemName: coordinator.audioCoordinator.isAirPodsOrHeadphonesConnected ? "airpodspro" : "iphone.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(coordinator.audioCoordinator.isAirPodsOrHeadphonesConnected ? .green : .secondary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.audioCoordinator.activeOutputRouteName)
                    .font(.subheadline.weight(.semibold))
                Text(sensorModeSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if coordinator.settings.triggers.useSimulatedHeartRate || !HealthKitHeartRateProvider.isHealthKitCapableBuild {
                Text("Demo HR")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            } else {
                Text("HealthKit")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .foregroundStyle(.green)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var sensorModeSubtitle: String {
        if !HealthKitHeartRateProvider.isHealthKitCapableBuild {
            return "Sideload build: Real AirPods Motion + Simulated HR"
        }
        if coordinator.settings.triggers.useSimulatedHeartRate {
            return "Simulated HR active (switchable in Settings)"
        }
        return "Engine: \(coordinator.settings.triggers.activityEnginePreference.displayName)"
    }

    private var activeSessionBanner: some View {
        Button {
            selectedTab = .track
        } label: {
            HStack {
                Circle()
                    .fill(.red)
                    .frame(width: 10, height: 10)
                Text("\(coordinator.selectedMode.displayName) Mode Running")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let bpm = coordinator.currentBPM {
                    Text("\(Int(bpm.rounded())) BPM")
                        .font(.headline.monospacedDigit())
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
            }
            .padding()
            .foregroundStyle(.white)
            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var insightsGrid: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                // Resting HR Insight
                VStack(alignment: .leading, spacing: 6) {
                    Label("Resting HR", systemImage: "bed.double.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)

                    if let rhr = latestRestHR {
                        Text("\(Int(rhr.rounded())) BPM")
                            .font(.title2.weight(.bold).monospacedDigit())
                    } else {
                        Text("-- BPM")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let latestRest = restSessions.first, let drift = latestRest.hrDriftBPM {
                        let sign = drift >= 0 ? "+" : ""
                        Text("Drift \(sign)\(String(format: "%.1f", drift)) bpm • \(Int((latestRest.stationaryRatio ?? 1) * 100))% still")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Start Rest Mode to measure")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                // Weekly Active Insight
                VStack(alignment: .leading, spacing: 6) {
                    Label("7-Day Active", systemImage: "figure.run")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)

                    let totalSec = weeklyActivitySessions.reduce(0.0) { $0 + $1.durationSeconds }
                    Text(DurationFormatter.shortLabel(totalSec))
                        .font(.title2.weight(.bold).monospacedDigit())

                    Text("\(weeklyActivitySessions.count) session(s) • \(weeklyActivitySessions.reduce(0) { $0 + $1.triggerCalloutCount }) cues")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }

            // Quick Mode Launchers (switch tab without auto-starting)
            HStack(spacing: 12) {
                Button {
                    if !coordinator.isSessionRunning {
                        coordinator.selectedMode = .activity
                    }
                    selectedTab = .track
                } label: {
                    Label("Open Activity Mode", systemImage: "figure.run.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }

                Button {
                    if !coordinator.isSessionRunning {
                        coordinator.selectedMode = .rest
                    }
                    selectedTab = .track
                } label: {
                    Label("Open Rest Mode", systemImage: "moon.zzz.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.teal)
                }
            }
        }
    }

    private var zonesOverviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Heart Rate Zones")
                        .font(.headline)
                    Text("Formula: \(coordinator.settings.zoneInputs.formula.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Edit Zones") {
                    showZoneWizard = true
                }
                .font(.caption.weight(.semibold))
            }

            // Compact Z1..Z5 bar
            HStack(spacing: 6) {
                ForEach(coordinator.settings.zones) { zone in
                    VStack(spacing: 3) {
                        Text(zone.shortLabel)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(zone.color)
                        Text("\(zone.minBPM)–\(zone.maxBPM)")
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(zone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            let totalWeeklyZoneSec = weeklyZoneTotals.reduce(0, +)
            if totalWeeklyZoneSec > 0 {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(0..<5, id: \.self) { idx in
                            let sec = weeklyZoneTotals[idx]
                            if sec > 0 {
                                let ratio = CGFloat(sec) / CGFloat(totalWeeklyZoneSec)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(coordinator.settings.zones[idx].color)
                                    .frame(width: max(4, geo.size.width * ratio))
                            }
                        }
                    }
                }
                .frame(height: 8)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var recentSessionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent Activity & Rest")
                    .font(.headline)
                Spacer()
                Button("See All") {
                    selectedTab = .events
                }
                .font(.caption.weight(.semibold))
            }

            if recentSessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No sessions tracked yet")
                        .font(.subheadline.weight(.medium))
                    Text("Go to the Track tab to manually start Activity Mode or Rest Mode when wearing your AirPods.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            } else {
                VStack(spacing: 8) {
                    ForEach(recentSessions) { session in
                        NavigationLink {
                            EventDetailView(session: session)
                        } label: {
                            SessionRowCard(session: session, zones: coordinator.settings.zones)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct SessionRowCard: View {
    let session: PulseSession
    let zones: [HeartRateZoneDefinition]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.mode == .activity ? "figure.run" : "moon.zzz.fill")
                .font(.title3)
                .foregroundStyle(session.mode == .activity ? .orange : .teal)
                .frame(width: 40, height: 40)
                .background(
                    (session.mode == .activity ? Color.orange : Color.teal).opacity(0.15),
                    in: RoundedRectangle(cornerRadius: 10)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.mode == .activity ? "Activity Session" : "Rest Session")
                        .font(.subheadline.weight(.semibold))
                    if session.isSimulated {
                        Text("DEMO")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(session.startDate.formatted(date: .abbreviated, time: .shortened)) • \(DurationFormatter.shortLabel(session.durationSeconds))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                if session.mode == .rest, let rhr = session.calculatedRestingHR {
                    Text("\(Int(rhr.rounded())) RHR")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.teal)
                    Text("Avg \(Int(session.avgBPM.rounded()))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(session.avgBPM.rounded())) BPM")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    let domZone = zones.first(where: { $0.number == session.dominantZoneNumber })
                    Text(domZone?.shortLabel ?? "Z\(session.dominantZoneNumber)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(domZone?.color ?? .accentColor)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
