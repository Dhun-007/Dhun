import SwiftUI

@main
@MainActor
struct BitChordApp: App {
    @StateObject private var library = MusicLibrary()
    @StateObject private var player = LocalPlayer()

    var body: some Scene {
        WindowGroup {
            ContentView(library: library, player: player)
                .tint(Color(red: 1, green: 0.32, blue: 0.48))
        }
    }
}
