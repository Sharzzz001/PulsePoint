import MediaPlayer
import SwiftData
import SwiftUI

private struct SystemVolumeAnchorView: UIViewRepresentable {
    @Environment(TrackingCoordinator.self) private var coordinator

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 10, height: 10))
        view.showsVolumeSlider = true
        view.alpha = 0.01
        let audio = coordinator.audioCoordinator
        Task { @MainActor in
            audio.attachVolumeView(view)
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

enum RootTab: Int, Hashable {
    case home = 0
    case track = 1
    case events = 2
}

@main
struct PulsePointApp: App {
    let modelContainer: ModelContainer
    @State private var selectedTab: RootTab = .home
    @State private var showZoneWizard: Bool = false

    init() {
        do {
            let schema = Schema([
                PulseSession.self,
                HRSamplePoint.self,
                CueEvent.self
            ])
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            self.modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }
    }

    @MainActor
    private var coordinator: TrackingCoordinator {
        TrackingCoordinator.shared
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                HomeView(selectedTab: $selectedTab, showZoneWizard: $showZoneWizard)
                    .tabItem {
                        Label("Home", systemImage: "house.fill")
                    }
                    .tag(RootTab.home)

                TrackView()
                    .tabItem {
                        Label("Track", systemImage: "waveform.path.ecg")
                    }
                    .tag(RootTab.track)

                EventsView()
                    .tabItem {
                        Label("Events", systemImage: "list.bullet.rectangle.portrait")
                    }
                    .tag(RootTab.events)
            }
            .overlay(alignment: .topLeading) {
                SystemVolumeAnchorView()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
            .environment(coordinator)
            .sheet(isPresented: $showZoneWizard) {
                ZoneWizardView(isOnboarding: !coordinator.settings.hasCompletedZoneSetup)
                    .environment(coordinator)
            }
            .onAppear {
                coordinator.attachModelContext(modelContainer.mainContext)
                if !coordinator.settings.hasCompletedZoneSetup {
                    showZoneWizard = true
                }
            }
        }
        .modelContainer(modelContainer)
    }
}
