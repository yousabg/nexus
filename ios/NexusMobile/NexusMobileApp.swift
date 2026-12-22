import SwiftUI

@main
struct NexusMobileApp: App {
    @StateObject private var client = NexusClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            // iOS suspends the app in the background and drops the socket; silently
            // reconnect when we come back so the user isn't kicked to the login screen.
            if phase == .active { client.reconnectIfNeeded() }
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var client: NexusClient

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if client.status == .connected {
                SessionListView()
            } else {
                ConnectView()
            }
        }
    }
}
