import SwiftData
import SwiftUI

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
