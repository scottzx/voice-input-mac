import SwiftUI
import UIKit

@main
struct VoiceInputApp: App {
    @StateObject private var controller = IOSVoiceController()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = YiJieTheme.canvasUI
        navAppearance.backgroundEffect = nil
        navAppearance.shadowColor = YiJieTheme.hairlineUI
        navAppearance.largeTitleTextAttributes = [.foregroundColor: YiJieTheme.textPrimaryUI]
        navAppearance.titleTextAttributes = [.foregroundColor: YiJieTheme.textPrimaryUI]

        let navScrollEdge = UINavigationBarAppearance()
        navScrollEdge.configureWithOpaqueBackground()
        navScrollEdge.backgroundColor = YiJieTheme.canvasUI
        navScrollEdge.backgroundEffect = nil
        navScrollEdge.shadowColor = .clear
        navScrollEdge.largeTitleTextAttributes = [.foregroundColor: YiJieTheme.textPrimaryUI]
        navScrollEdge.titleTextAttributes = [.foregroundColor: YiJieTheme.textPrimaryUI]

        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navScrollEdge
        UINavigationBar.appearance().tintColor = YiJieTheme.accentUI

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = YiJieTheme.surfaceUI
        tabAppearance.shadowColor = YiJieTheme.hairlineUI
        tabAppearance.stackedLayoutAppearance.selected.iconColor = YiJieTheme.accentUI
        tabAppearance.stackedLayoutAppearance.selected.titleTextAttributes = [.foregroundColor: YiJieTheme.accentUI]
        tabAppearance.stackedLayoutAppearance.normal.iconColor = YiJieTheme.textMutedUI
        tabAppearance.stackedLayoutAppearance.normal.titleTextAttributes = [.foregroundColor: YiJieTheme.textMutedUI]

        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
    }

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
