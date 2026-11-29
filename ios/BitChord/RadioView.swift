import MusicKit
import SwiftUI

struct RadioView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    let catalog: CatalogPlayer
    let stopPlayback: () -> Void
    @AppStorage("youtubeTermsAccepted") private var termsAccepted = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization = MusicAuthorization.currentStatus
    @State private var stations: [Station] = []
    @State private var stationStatus: String?
    @State private var reloadStations = 0

    private var artistStations: [(name: String, tracks: [Track])] {
        Dictionary(grouping: library.tracks) { $0.artist ?? "" }
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
            .map { (name: $0.key, tracks: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if authorization == .authorized {
                Section("Apple Music stations") {
                    ForEach(stations) { station in
                        Button {
                            catalog.play([station], stopLocal: player.stop)
                        } label: {
                            CatalogRow(title: station.name, subtitle: "", artwork: station.artwork)
                        }
                        .foregroundStyle(.primary)
                    }
                    if let stationStatus {
                        Text(stationStatus).foregroundStyle(.secondary)
                        Button("Reload stations") { reloadStations += 1 }
                    } else if stations.isEmpty {
                        ProgressView("Loading stations…")
                    }
                }
            }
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
        .task(id: "\(authorization == .authorized):\(reloadStations)") {
            await loadStations()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { authorization = MusicAuthorization.currentStatus }
        }
    }

    private func loadStations() async {
        guard authorization == .authorized else {
            stations = []
            stationStatus = nil
            return
        }
        stationStatus = nil
        async let personal = recommendedStations()
        do {
            var request = MusicCatalogSearchRequest(term: "Apple Music", types: [Station.self])
            request.limit = 12
            let publicStations = try await request.response().stations
            let subs = await personal
            guard !Task.isCancelled else { return }
            var seen: Set<MusicItemID> = []
            stations = (subs + Array(publicStations)).filter { seen.insert($0.id).inserted }
            if stations.isEmpty { stationStatus = "No stations were returned for your storefront." }
        } catch {
            let subs = await personal
            guard !Task.isCancelled else { return }
            var seen: Set<MusicItemID> = []
            stations = subs.filter { seen.insert($0.id).inserted }
            if stations.isEmpty { stationStatus = error.localizedDescription }
        }
    }

    private func recommendedStations() async -> [Station] {
        var request = MusicPersonalRecommendationsRequest()
        request.limit = 10
        return (try? await request.response().recommendations.flatMap(\.stations)) ?? []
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
