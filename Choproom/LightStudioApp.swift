import SwiftUI

@main struct LightStudioApp: App {
    @StateObject private var studio = Studio()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Console(studio: studio)
                .preferredColorScheme(.dark)
                .task { await studio.open() }
                .onChange(of: phase) { next in
                    if next == .active { studio.midiActive=true }
                    if next == .background { studio.suspend() }
                }
        }
    }
}
