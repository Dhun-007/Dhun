import SwiftUI

struct RadioView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    let stopPlayback: () -> Void
    @AppStorage("youtubeTermsAccepted") private var termsAccepted = false

    private var artistStations: [(name: String, tracks: [Track])] {
        Dictionary(grouping: library.tracks) { $0.artist ?? "" }
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
            .map { (name: $0.key, tracks: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            Section("From your library") {
                if library.tracks.isEmpty {
                    Text("Import audio to start a station.").foregroundStyle(.secondary)
                } else {
                    station("All tracks", icon: "shuffle", tracks: library.tracks)
                    let liked = library.tracks.filter { library.isFavorite($0) }
                    if !liked.isEmpty { station("Liked Songs", icon: "heart", tracks: liked) }
                }
            }
            let artists = artistStations
            if !artists.isEmpty {
                Section("Artist stations") {
                    ForEach(artists, id: \.name) { artist in
                        station(artist.name, icon: "music.mic", tracks: artist.tracks)
                    }
                }
            }
            Section("YouTube Music") {
                Link(destination: URL(string: "https://music.youtube.com/explore")!) {
                    Label("Open YouTube Music", systemImage: "arrow.up.right.square")
                }
                if termsAccepted {
                    NavigationLink {
                        YouTubeDiscoverView(stopLocalPlayer: stopPlayback)
                    } label: {
                        Label("Browse YouTube music", systemImage: "play.rectangle")
                    }
                }
            }
        }
        .navigationTitle("Radio")
    }

    private func station(_ title: String, icon: String, tracks: [Track]) -> some View {
        Button {
            let queue = tracks.shuffled()
            if let first = queue.first { player.start(first, in: library, context: queue) }
        } label: {
            Label(title, systemImage: icon)
        }
    }
}
