import MusicKit
import SwiftUI

struct CatalogArtwork: View {
    let artwork: Artwork?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Group {
            if let artwork {
                ArtworkImage(artwork, width: width, height: height)
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

struct CatalogView: View {
    let catalog: CatalogPlayer
    let stopLocal: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var authorization = MusicAuthorization.currentStatus
    @State private var isConnecting = false
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var showDirectStream = false
    @State private var status: String?
    @State private var charts: MusicCatalogChartsResponse?
    @State private var recommendations: [MusicPersonalRecommendation] = []
    @State private var recent: [Song] = []
    @AppStorage("homeShowRecent") private var showRecent = true
    @AppStorage("homeShowRecommendations") private var showRecommendations = true
    let localPlayer: LocalPlayer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if authorization != .authorized {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: "music.note.house.fill").font(.largeTitle).foregroundStyle(.tint)
                        Text("Your music, ready to play").font(.title.bold())
                        Text("Connect Apple Music to stream songs and discover albums, playlists, and stations based on your listening.")
                            .foregroundStyle(.secondary)
                        Button(action: connect) {
                            Label(authorization == .notDetermined ? "Connect Apple Music" : "Open Settings",
                                  systemImage: authorization == .notDetermined ? "music.note" : "gearshape")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isConnecting)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(.regularMaterial, in: .rect(cornerRadius: 20))
                    .padding(.horizontal)
                } else {
                    if isLoading && !hasLoaded { ProgressView("Loading music…").padding(.horizontal) }
                    if let status {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(status).foregroundStyle(.secondary)
                            Button("Retry") { Task { await load(force: true) } }
                                .disabled(isLoading)
                        }.padding(.horizontal)
                    }
                    if showRecent {
                        shelf("Recently played", items: recent, artwork: \.artwork, title: \.title, subtitle: \.artistName) { song, card in
                            Button { catalog.play(recent, startingAt: song, stopLocal: stopLocal) } label: { card }
                                .buttonStyle(.plain)
                        }
                    }
                    ForEach(showRecommendations ? recommendations : []) { recommendation in
                        let title = recommendation.title ?? "Made for you"
                        albumShelf(title, albums: Array(recommendation.albums))
                        playlistShelf(recommendation.albums.isEmpty ? title : "Recommended playlists",
                                      playlists: Array(recommendation.playlists))
                        shelf("Recommended stations", items: Array(recommendation.stations),
                              artwork: \.artwork, title: \.name, subtitle: { _ in "Station" }) { station, card in
                            Button { catalog.play([station], stopLocal: stopLocal) } label: { card }
                                .buttonStyle(.plain)
                        }
                    }
                    if let charts {
                        ForEach(Array(charts.songCharts.enumerated()), id: \.offset) { _, chart in
                            let songs = Array(chart.items)
                            shelf(chart.title, items: songs, artwork: \.artwork, title: \.title, subtitle: \.artistName) { song, card in
                                Button { catalog.play(songs, startingAt: song, stopLocal: stopLocal) } label: { card }
                                    .buttonStyle(.plain)
                            }
                        }
                        ForEach(Array(charts.albumCharts.enumerated()), id: \.offset) { _, chart in
                            albumShelf(chart.title, albums: Array(chart.items))
                        }
                        ForEach(Array(charts.playlistCharts.enumerated()), id: \.offset) { _, chart in
                            playlistShelf(chart.title, playlists: Array(chart.items))
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 18) {
                    Text("Music services").font(.title3.bold())
                    providerLink("YouTube Music", image: "play.rectangle", address: "https://music.youtube.com/")
                    providerLink("JioSaavn", image: "music.note.list", address: "https://www.jiosaavn.com/")
                    Button("Play an audio link", systemImage: "link") { showDirectStream = true }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
            }
            .padding(.vertical, 16)
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Home settings", systemImage: "ellipsis.circle") {
                    Toggle("Show recently played", isOn: $showRecent)
                    Toggle("Show recommendations", isOn: $showRecommendations)
                }
            }
        }
        .sheet(isPresented: $showDirectStream) { DirectStreamView(player: localPlayer) }
        .refreshable { await load(force: true) }
        .task(id: authorization) { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { authorization = MusicAuthorization.currentStatus }
        }
        .onChange(of: authorization) { _, value in
            guard value != .authorized else { return }
            hasLoaded = false
            charts = nil
            recent = []
            recommendations = []
        }
    }

    private func connect() {
        guard authorization == .notDetermined else {
            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            return
        }
        isConnecting = true
        Task {
            authorization = await MusicAuthorization.request()
            isConnecting = false
        }
    }

    private func load(force: Bool = false) async {
        guard authorization == .authorized, !isLoading, force || !hasLoaded else { return }
        isLoading = true
        status = nil
        defer { isLoading = false }
        async let chartsRequest = Self.loadCharts()
        async let personalRequest = Self.loadRecommendations()
        async let recentRequest = Self.loadRecent()
        let (chartResponse, personalResponse, recentResponse) = await (chartsRequest, personalRequest, recentRequest)
        guard !Task.isCancelled, MusicAuthorization.currentStatus == .authorized else { return }
        charts = chartResponse
        recommendations = personalResponse ?? []
        recent = recentResponse ?? []
        hasLoaded = chartResponse != nil || personalResponse != nil || recentResponse != nil
        if !hasLoaded { status = "Apple Music couldn’t load. Check your connection and MusicKit configuration." }
    }

    private static func loadCharts() async -> MusicCatalogChartsResponse? {
        var request = MusicCatalogChartsRequest(types: [Song.self, Album.self, Playlist.self])
        request.limit = 16
        return try? await request.response()
    }

    private static func loadRecommendations() async -> [MusicPersonalRecommendation]? {
        var request = MusicPersonalRecommendationsRequest()
        request.limit = 8
        return try? await Array(request.response().recommendations)
    }

    private static func loadRecent() async -> [Song]? {
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = 14
        return try? await Array(request.response().items)
    }

    private func albumShelf(_ title: String, albums: [Album]) -> some View {
        shelf(title, items: albums, artwork: \.artwork, title: \.title, subtitle: \.artistName) { album, card in
            NavigationLink { CatalogCollectionView(album: album, catalog: catalog, stopLocal: stopLocal) } label: { card }
                .buttonStyle(.plain)
        }
    }

    private func playlistShelf(_ title: String, playlists: [Playlist]) -> some View {
        shelf(title, items: playlists, artwork: \.artwork, title: \.name, subtitle: { $0.curatorName ?? "Playlist" }) { playlist, card in
            NavigationLink { CatalogCollectionView(playlist: playlist, catalog: catalog, stopLocal: stopLocal) } label: { card }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(
        _ name: String, items: [Item], artwork: @escaping (Item) -> Artwork?, title: @escaping (Item) -> String,
        subtitle: @escaping (Item) -> String, @ViewBuilder content: @escaping (Item, CatalogCard) -> Card
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(name).font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            content(item, CatalogCard(title: title(item), subtitle: subtitle(item), artwork: artwork(item)))
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func providerLink(_ title: String, image: String, address: String) -> some View {
        Link(destination: URL(string: address)!) {
            HStack {
                Label(title, systemImage: image)
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote)
            }
        }
    }
}

private struct DirectStreamView: View {
    let player: LocalPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var title = ""
    @State private var status: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Direct HTTPS audio link", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Title (optional)", text: $title)
                    Button("Play audio", systemImage: "play.fill", action: play)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let status { Text(status).foregroundStyle(.secondary) }
                } footer: {
                    Text("Use a direct audio or HLS link from a provider you have access to.")
                }
            }
            .navigationTitle("Play an audio link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }

    private func play() {
        guard let url = StreamQuality.audioURL(address) else {
            status = "Enter a valid HTTPS audio URL."
            return
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        player.startStream(url, title: name.isEmpty ? url.host ?? "Audio stream" : name)
        dismiss()
    }
}

private struct CatalogCard: View {
    let title: String
    let subtitle: String
    let artwork: Artwork?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CatalogArtwork(artwork: artwork, width: 152, height: 152)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 152, alignment: .leading)
    }
}

struct CatalogRow: View {
    let title: String
    let subtitle: String
    let artwork: Artwork?

    var body: some View {
        HStack(spacing: 12) {
            CatalogArtwork(artwork: artwork, width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
