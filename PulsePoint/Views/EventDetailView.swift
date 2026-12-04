import Charts
import SwiftUI

struct EventDetailView: View {
    @Environment(TrackingCoordinator.self) private var coordinator
    let session: PulseSession

    private var samples: [HRSamplePoint] {
        session.sortedSamples()
    }

    private var cues: [CueEvent] {
        session.sortedCueEvents()
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                headerCard

                heartRateChartCard

                if session.mode == .activity {
                    zoneBreakdownCard
                    cueLogCard
                } else {
                    restAnalyticsCard
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(session.mode == .activity ? "Activity Detail" : "Rest Detail")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(
                    item: session.exportCSV(),
                    subject: Text("PulsePoint \(session.mode.displayName) Session")
                ) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session.startDate.formatted(date: .long, time: .shortened))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(session.engine.shortBadge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                DetailKPI(title: "Duration", value: DurationFormatter.clockString(session.durationSeconds))
                DetailKPI(title: "Avg BPM", value: "\(Int(session.avgBPM.rounded()))")
                DetailKPI(title: "Min / Max", value: "\(Int(session.minBPM.rounded())) / \(Int(session.maxBPM.rounded()))")
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var heartRateChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Heart Rate Timeline")
                .font(.headline)

            if samples.count >= 2 {
                Chart(samples) { point in
                    LineMark(
                        x: .value("Time", point.timestamp),
                        y: .value("BPM", point.bpm)
                    )
                    .foregroundStyle(session.mode == .activity ? Color.accentColor : Color.teal)
                    .interpolationMethod(.catmullRom)

                    if session.mode == .rest && !point.isStationary {
                        PointMark(
                            x: .value("Time", point.timestamp),
                            y: .value("BPM", point.bpm)
                        )
                        .foregroundStyle(.orange)
                        .symbolSize(24)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 190)

                if session.mode == .rest {
                    Text("Orange dots mark intervals where device motion indicated walking/movement (excluded from Resting HR when stationary points exist).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Not enough samples recorded to render chart.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var zoneBreakdownCard: some View {
        let totalSec = max(1, session.zoneSeconds.reduce(0, +))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Time in Heart Rate Zones")
                .font(.headline)

            ForEach(coordinator.settings.zones) { zone in
                let idx = zone.number - 1
                let sec = idx < session.zoneSeconds.count ? session.zoneSeconds[idx] : 0
                let pct = Double(sec) / Double(totalSec)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(zone.shortLabel) • \(zone.name)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(zone.color)
                        Spacer()
                        Text("\(DurationFormatter.shortLabel(TimeInterval(sec))) (\(Int((pct * 100).rounded()))%)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(.tertiarySystemGroupedBackground))
                            RoundedRectangle(cornerRadius: 4)
                                .fill(zone.color)
                                .frame(width: max(0, geo.size.width * pct))
                        }
                    }
                    .frame(height: 8)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var cueLogCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio Callout Log (\(cues.count))")
                .font(.headline)

            if cues.isEmpty {
                Text("No callouts were triggered during this session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(cues) { cue in
                    HStack {
                        Text(cue.triggerSource.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                        Text(cue.spokenText)
                            .font(.caption)
                        Spacer()
                        Text(cue.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var restAnalyticsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stationary & Recovery Metrics")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                RestMetricTile(
                    title: "Session Resting HR",
                    value: session.calculatedRestingHR.map { "\(Int($0.rounded())) BPM" } ?? "--",
                    subtitle: "Lowest sustained stationary",
                    tint: .teal
                )
                RestMetricTile(
                    title: "Stationary Ratio",
                    value: session.stationaryRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "--",
                    subtitle: "Still samples fraction",
                    tint: .primary
                )
                RestMetricTile(
                    title: "HR Drift",
                    value: session.hrDriftBPM.map {
                        let sign = $0 >= 0 ? "+" : ""
                        return "\(sign)\(String(format: "%.1f", $0)) BPM"
                    } ?? "--",
                    subtitle: "Late vs early stationary",
                    tint: .blue
                )
                RestMetricTile(
                    title: "Sample Stability",
                    value: session.sampleVariabilityIndex.map { String(format: "%.0f ms", $0) } ?? "--",
                    subtitle: "Sample-interval index",
                    tint: .purple
                )
            }

            if let appleRHR = coordinator.latestAppleRestingHR {
                HStack {
                    Image(systemName: "heart.text.square.fill")
                        .foregroundStyle(.red)
                    Text("Apple Health Baseline Resting HR: \(Int(appleRHR.rounded())) BPM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct DetailKPI: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
