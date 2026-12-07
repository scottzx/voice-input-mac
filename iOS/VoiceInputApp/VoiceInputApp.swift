import SwiftUI

@main
struct VoiceInputApp: App {
    @StateObject private var controller = IOSVoiceController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(controller)
                .onOpenURL { url in
                    controller.handleIncomingURL(url)
                }
                .onAppear {
                    controller.onAppear()
                }
        }
        .onChange(of: scenePhase) { phase in
            controller.handleScenePhase(phase)
        }
    }
}
