import SwiftUI

@main
@MainActor
struct BitChordApp: App {
    @UIApplicationDelegateAdaptor(DownloadAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = MusicLibrary()
    @StateObject private var player = LocalPlayer()

    var body: some Scene {
        WindowGroup {
            ContentView(library: library, player: player)
                .tint(Color(red: 1, green: 0.32, blue: 0.48))
                .onAppear { AudioDownload.shared.attach(to: library) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        player.retryScrobbles()
                        AudioDownload.shared.restore()
                    }
                    else { player.replay.flush() }
                }
        }
    }
}
