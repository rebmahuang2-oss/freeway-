import SwiftUI

@main
struct FreeWayApp: App {
    @StateObject private var deepLink = DeepLinkHandler()
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(deepLink)
                .environmentObject(appState)
                .onOpenURL { deepLink.handle($0) }
                .onAppear {
                    deepLink.onPhantomCode = { code in
                        appState.handlePhantomCode(code)
                    }
                    deepLink.onRouteCode = { code in
                        appState.handleRouteCode(code)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        appState.checkClipboardOnForeground()
                    }
                }
        }
    }
}
