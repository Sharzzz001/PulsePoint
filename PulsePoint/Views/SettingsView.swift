import SwiftUI

struct SettingsView: View {
    @Environment(TrackingCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Binding var showZoneWizard: Bool

    var body: some View {
        @Bindable var settings = coordinator.settings

        NavigationStack {
            Form {
                Section("Heart Rate Zones") {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            showZoneWizard = true
                        }
                    } label: {
                        HStack {
                            Label("Run HR Zone Setup Wizard", systemImage: "slider.horizontal.3")
                            Spacer()
                            Text(settings.zoneInputs.formula.displayName)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Audio Speech") {
                    Picker("Callout Format", selection: $settings.triggers.speechFormat) {
                        ForEach(SpeechFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }

                    VStack(alignment: .leading) {
                        Text("Speech Rate: \(String(format: "%.2f", settings.triggers.speechRate))")
                            .font(.subheadline)
                        Slider(value: $settings.triggers.speechRate, in: 0.35...0.65, step: 0.02)
                    }

                    VStack(alignment: .leading) {
                        Text("Cue Speech Level: \(Int((settings.triggers.cueSpeechVolume * 100).rounded()))%")
                            .font(.subheadline)
                        Slider(value: $settings.triggers.cueSpeechVolume, in: 0.20...1.00, step: 0.05)
                    }

                    Toggle("Remember & Restore Volume After Sleep", isOn: $settings.triggers.rememberVolumeAfterSleep)

                    if let savedVol = settings.savedSystemVolume {
                        HStack {
                            Text("Remembered Device Volume: \(Int((savedVol * 100).rounded()))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Use Current") {
                                coordinator.audioCoordinator.saveCurrentSystemVolumeExplicitly()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }

                    Button("Speak Audio Test") {
                        coordinator.speakCurrentHeartRate(source: .manualTest)
                    }
                }

                Section("HealthKit & Sideload Diagnostics") {
                    HStack {
                        Text("Build Type")
                        Spacer()
                        Text(HealthKitHeartRateProvider.isHealthKitCapableBuild ? "HealthKit-Enabled" : "Sideload (No HK Entitlement)")
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Use Simulated HR Stream", isOn: $settings.triggers.useSimulatedHeartRate)
                        .disabled(coordinator.isSessionRunning)

                    if !HealthKitHeartRateProvider.isHealthKitCapableBuild {
                        Text("This build was packaged without HealthKit entitlements for SideStore/LiveContainer compatibility on Free Apple IDs. Real AirPods Head Nod, Shake, Volume Double-Press, Audio Ducking, and AppIntents remain active.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Stepper(
                            "Auto-Detect Probe: \(Int(settings.triggers.autoProbeSeconds))s",
                            value: $settings.triggers.autoProbeSeconds,
                            in: 4...15,
                            step: 1
                        )
                        .disabled(coordinator.isSessionRunning)
                    }
                }

                Section("Siri & iPhone Action Button") {
                    Text("Open Apple Shortcuts and create a shortcut running \"Speak Current Heart Rate\" (enable \"Use In-App Voice\" if mapping to the Action Button so it ducks over music cleanly).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
