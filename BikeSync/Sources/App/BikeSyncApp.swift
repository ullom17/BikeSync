import SwiftUI

@main
struct BikeSyncApp: App {
    var body: some Scene {
        WindowGroup {
            MainDashboardView()
                .preferredColorScheme(.dark) // Dark mode looks great on bike mounts and saves battery
        }
    }
}
