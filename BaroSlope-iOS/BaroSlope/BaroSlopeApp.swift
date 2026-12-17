import SwiftUI

@main
struct BaroSlopeApp: App {
    @StateObject private var engine = ElevationLearningEngine()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}
