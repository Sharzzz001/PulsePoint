import SwiftData
import SwiftUI

struct ZoneWizardView: View {
    @Environment(TrackingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \PulseSession.startDate, order: .reverse) private var sessions: [PulseSession]

    let isOnboarding: Bool

    @State private var inputs: ZoneQuestionnaireInputs = ZoneQuestionnaireInputs()
    @State private var customZones: [HeartRateZoneDefinition] = []

    private var previewZones: [HeartRateZoneDefinition] {
        HeartRateZoneCalculator.calculateZones(from: inputs, existingCustom: customZones)
    }

    private var latestMeasuredRestHR: Int? {
        if let restVal = sessions.first(where: { $0.mode == .rest })?.calculatedRestingHR {
            return Int(restVal.rounded())
        }
        if let appleRest = coordinator.latestAppleRestingHR {
            return Int(appleRest.rounded())
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Zone Formula", selection: $inputs.formula) {
                        ForEach(ZoneFormulaType.allCases) { formula in
                            Text(formula.displayName).tag(formula)
                        }
                    }
                    .pickerStyle(.inline)

                    Text(inputs.formula.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("1. Choose HR Zone Formula")
                }

                if inputs.formula == .maxHeartRate || inputs.formula == .karvonenHRR {
                    Section("2. Maximum Heart Rate") {
                        Picker("Max HR Method", selection: $inputs.maxHRMethod) {
                            ForEach(MaxHREstimationMethod.allCases) { method in
                                Text(method.displayName).tag(method)
                            }
                        }

                        if inputs.maxHRMethod == .knownMax {
                            Stepper("Tested Max HR: \(inputs.knownMaxHR) BPM", value: $inputs.knownMaxHR, in: 120...230)
                        } else {
                            Stepper("Your Age: \(inputs.age) yrs", value: $inputs.age, in: 14...95)
                            Text("Estimated Max HR: \(inputs.resolvedMaxHR) BPM")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if inputs.formula == .karvonenHRR {
                    Section("3. Resting Heart Rate") {
                        Stepper("Resting HR: \(inputs.restingHR) BPM", value: $inputs.restingHR, in: 35...110)

                        if let measuredRHR = latestMeasuredRestHR {
                            Button("Use Latest Measured RHR (\(measuredRHR) BPM)") {
                                inputs.restingHR = measuredRHR
                            }
                            .font(.subheadline)
                        }
                    }
                }

                if inputs.formula == .lthrFriel {
                    Section("2. Lactate Threshold HR (LTHR)") {
                        Stepper("LTHR: \(inputs.lthr) BPM", value: $inputs.lthr, in: 100...210)
                        Text("Tip: Your average HR from the last 20 minutes of an all-out 30-minute run.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button("Estimate from Age (\(inputs.age))") {
                            let estMax = HeartRateZoneCalculator.estimateMaxHR(
                                method: .tanaka,
                                age: inputs.age,
                                knownMaxHR: inputs.knownMaxHR
                            )
                            inputs.lthr = HeartRateZoneCalculator.estimateLTHR(fromMaxHR: estMax)
                        }
                        .font(.subheadline)
                    }
                }

                if inputs.formula == .custom {
                    Section("2. Custom Zone Lower Bounds") {
                        ForEach(customZones.indices, id: \.self) { idx in
                            let zone = customZones[idx]
                            Stepper(
                                "\(zone.shortLabel) \(zone.name) Min: \(zone.minBPM) BPM",
                                value: Binding(
                                    get: { customZones[idx].minBPM },
                                    set: { newVal in
                                        customZones[idx].minBPM = newVal
                                        customZones = HeartRateZoneCalculator.validateAndNormalizeCustomZones(customZones)
                                    }
                                ),
                                in: 40...210
                            )
                        }
                    }
                }

                Section("Resulting 5-Zone Preview") {
                    ForEach(previewZones) { zone in
                        HStack {
                            Circle()
                                .fill(zone.color)
                                .frame(width: 10, height: 10)
                            Text("\(zone.shortLabel) — \(zone.name)")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(zone.rangeText)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("HR Zone Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isOnboarding ? "Skip" : "Cancel") {
                        if isOnboarding {
                            coordinator.settings.hasCompletedZoneSetup = true
                        }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save Zones") {
                        coordinator.settings.applyZoneQuestionnaire(
                            inputs,
                            customZones: inputs.formula == .custom ? customZones : nil
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                inputs = coordinator.settings.zoneInputs
                customZones = coordinator.settings.zones
            }
        }
    }
}
