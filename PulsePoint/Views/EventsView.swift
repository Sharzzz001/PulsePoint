import SwiftData
import SwiftUI

struct EventsView: View {
    @Environment(TrackingCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \PulseSession.startDate, order: .reverse) private var allSessions: [PulseSession]

    @State private var selectedSegment: TrackingMode = .activity

    private var filteredSessions: [PulseSession] {
        allSessions.filter { $0.mode == selectedSegment }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Event Category", selection: $selectedSegment) {
                    Text("Active").tag(TrackingMode.activity)
                    Text("Rest").tag(TrackingMode.rest)
                }
                .pickerStyle(.segmented)
                .padding()

                if filteredSessions.isEmpty {
                    ContentUnavailableView(
                        selectedSegment == .activity ? "No Active Events Yet" : "No Rest Events Yet",
                        systemImage: selectedSegment == .activity ? "figure.run" : "moon.zzz.fill",
                        description: Text(
                            selectedSegment == .activity
                                ? "Start Activity Mode on the Track tab to log HR callout runs."
                                : "Start Rest Mode on the Track tab to compute continuous resting HR insights."
                        )
                    )
                } else {
                    List {
                        ForEach(filteredSessions) { session in
                            NavigationLink {
                                EventDetailView(session: session)
                            } label: {
                                EventListCell(session: session, zones: coordinator.settings.zones)
                            }
                        }
                        .onDelete(perform: deleteSessions)
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Events")
        }
    }

    private func deleteSessions(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(filteredSessions[index])
        }
        try? modelContext.save()
    }
}

private struct EventListCell: View {
    let session: PulseSession
    let zones: [HeartRateZoneDefinition]

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(session.startDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.semibold))
                    Text(session.engine.shortBadge)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }

                if session.mode == .activity {
                    Text("\(DurationFormatter.shortLabel(session.durationSeconds)) • \(session.triggerCalloutCount) cues")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let stillPct = Int(((session.stationaryRatio ?? 1.0) * 100).rounded())
                    Text("\(DurationFormatter.shortLabel(session.durationSeconds)) • \(stillPct)% stationary")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                if session.mode == .rest, let rhr = session.calculatedRestingHR {
                    Text("\(Int(rhr.rounded())) RHR")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.teal)
                    Text("Min \(Int(session.minBPM.rounded()))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(session.avgBPM.rounded())) BPM")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    let domZone = zones.first(where: { $0.number == session.dominantZoneNumber })
                    Text("\(domZone?.shortLabel ?? "Z\(session.dominantZoneNumber)") • Max \(Int(session.maxBPM.rounded()))")
                        .font(.caption2)
                        .foregroundStyle(domZone?.color ?? .secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
