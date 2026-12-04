# PulsePoint

iOS Heart Rate Audio Companion & Stationary Resting Monitor built for AirPods Pro 3 alongside apps like **Runna**, **Nike Run Club (NRC)**, and **C25K**.

## Key Features
- **Activity Mode (Safe Auto-Detect):** Start Runna/NRC/C25K first, then start PulsePoint. PulsePoint runs an 8-second non-destructive HealthKit check (`HKObserverQuery` + `HKAnchoredObjectQuery`) first so an active Runna session is never interrupted, and only invokes a local `HKWorkoutSession` (auto-discarded on stop) if no other app is driving the sensor.
- **Hands-Free / Pocket-Friendly Audio Cues:** Timed intervals (sec/min), zero-touch Zone Change & Target Guardrail alerts, AirPods Head Nod & Head Shake (`CMHeadphoneMotionManager` with running-stride filtering), Volume Double-Press (`outputVolume` KVO), and Siri / iPhone Action Button (`AppIntents`).
- **Media & Phone Call Coexistence:** Mixes silently with Spotify/Apple Music/Runna, ducks audio only while speaking a cue, preserves AirPods stem controls, and yields cleanly during phone calls.
- **Rest Mode:** Explicit manual background monitoring while stationary, computing Session Resting HR, Min/Avg/Max BPM, HR Drift, Sample-Interval Variability Index, and Stationary %, with a prominent AirPods battery notice.
- **3-Formula HR Zone Wizard:** Guided calculation via **% Max HR** (Fox/Tanaka or tested Max), **Karvonen (HRR)**, and **Lactate Threshold (LTHR / Joe Friel)**, plus manual override.
- **3-Tab UI:** **Home** (Insights & Recent), **Track** (Activity / Rest switch), **Events** (Active / Rest history & Swift Charts details).

## Building from Windows via GitHub Actions
1. Create a GitHub repository and push this folder (`main` branch).
2. GitHub Actions (`macos-26`) runs `xcodegen generate`, executes `PulsePointTests` on the iOS Simulator, and uploads two IPA artifacts:
   - `PulsePoint-Sideload-unsigned.ipa`: Built without restricted HealthKit entitlements so **SideStore / LiveContainer** can install it on a Free Apple ID (uses built-in Simulated HR Mode + real AirPods Head Nod/Shake, Volume triggers, audio ducking, and AppIntents).
   - `PulsePoint-HealthKit-unsigned.ipa`: Full HealthKit-entitled build for Xcode on macOS or signing via Paid Apple Developer secrets (`APPLE_CERTIFICATE_P12`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_PROVISIONING_PROFILE`).
