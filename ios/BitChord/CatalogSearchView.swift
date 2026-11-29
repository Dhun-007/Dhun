import MusicKit
import SwiftUI

struct CatalogSearchView: View {
    let catalog: CatalogPlayer
    let stopLocal: () -> Void
    @AppStorage("youtubeTermsAccepted") private var youtubeAccepted = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization = MusicAuthorization.currentStatus
    @State private var query = ""
    @State private var submitted = ""
    @State private var revision = 0
    @State private var results: MusicCatalogSearchResponse?
    @State private var videos: [YouTubeVideo] = []
    @State private var video: YouTubeVideo?
    @State private var musicError: String?
    @State private var videoError: String?
    @State private var isLoading = false
    private let youtube = YouTubeAPI()

    var body: some View {
        List {
            if authorization == .notDetermined {
                Button("Connect Apple Music", systemImage: "music.note") {
                    Task { authorization = await MusicAuthorization.request() }
                }
            }
            if isLoading { ProgressView("Searching music…") }
            if let musicError { Text(musicError).foregroundStyle(.secondary) }
            if let results {
                let songs = Array(results.songs)
                if !songs.isEmpty {
                    Section("Songs · Apple Music") {
                        ForEach(songs) { song in
                            Button { catalog.play(songs, startingAt: song, stopLocal: stopLocal) } label: {
                                CatalogRow(title: song.title, subtitle: song.artistName, artwork: song.artwork)
                            }.foregroundStyle(.primary)
                        }
                    }
                }
                if !results.albums.isEmpty {
                    Section("Albums") {
                        ForEach(results.albums) { album in
                            NavigationLink {
                                CatalogCollectionView(album: album, catalog: catalog, stopLocal: stopLocal)
                            } label: {
                                CatalogRow(title: album.title, subtitle: album.artistName, artwork: album.artwork)
                            }
                        }
                    }
                }
                if !results.artists.isEmpty {
                    Section("Artists") {
                        ForEach(results.artists) { artist in
                            NavigationLink {
                                CatalogArtistView(artist: artist, catalog: catalog, stopLocal: stopLocal)
                            } label: {
                                CatalogRow(title: artist.name, subtitle: "", artwork: artist.artwork)
                            }
                        }
                    }
                }
                if !results.playlists.isEmpty {
                    Section("Playlists") {
                        ForEach(results.playlists) { playlist in
                            NavigationLink {
                                CatalogCollectionView(playlist: playlist, catalog: catalog, stopLocal: stopLocal)
                            } label: {
                                CatalogRow(title: playlist.name, subtitle: playlist.curatorName ?? "", artwork: playlist.artwork)
                            }
                        }
                    }
                }
                if !results.stations.isEmpty {
                    Section("Stations") {
                        ForEach(results.stations) { station in
                            Button { catalog.play([station], stopLocal: stopLocal) } label: {
                                CatalogRow(title: station.name, subtitle: "", artwork: station.artwork)
                            }.foregroundStyle(.primary)
                        }
                    }
                }
            }
            if !videos.isEmpty || videoError != nil {
                Section("YouTube videos") {
                    if let videoError { Text(videoError).foregroundStyle(.secondary) }
                    ForEach(videos) { item in
                        Button { video = item } label: {
                            HStack(spacing: 12) {
                                YouTubeThumbnail(url: item.thumbnail)
                                VStack(alignment: .leading) {
                                    Text(item.title).lineLimit(2)
                                    if let channel = item.channel {
                                        Text(channel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }.foregroundStyle(.primary)
                    }
                }
            }
            if !submitted.isEmpty && !isLoading && !hasResults && musicError == nil && videoError == nil {
                if authorization == .authorized || (youtubeAccepted && youtube.isConfigured) {
                    ContentUnavailableView.search(text: submitted)
                } else {
                    Text("Connect Apple Music or set up YouTube search to look up music here.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Songs, albums, artists, playlists")
        .onSubmit(of: .search) {
            submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
            revision += 1
        }
        .task(id: SearchState(revision: revision, music: authorization == .authorized, youtube: youtubeAccepted)) {
            await search()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { authorization = MusicAuthorization.currentStatus }
        }
        .sheet(item: $video) { item in
            YouTubePlayerView(video: item).onAppear { catalog.stop(); stopLocal() }
        }
    }

    private var hasResults: Bool {
        if !videos.isEmpty { return true }
        guard let results else { return false }
        return !results.songs.isEmpty || !results.albums.isEmpty || !results.artists.isEmpty ||
            !results.playlists.isEmpty || !results.stations.isEmpty
    }

    private struct SearchState: Equatable {
        let revision: Int
        let music: Bool
        let youtube: Bool
    }

    private func search() async {
        let requested = revision
        let term = submitted
        results = nil
        videos = []
        musicError = nil
        videoError = nil
        guard !term.isEmpty else { isLoading = false; return }
        isLoading = true
        async let apple = searchAppleMusic(term)
        async let video = searchYouTube(term)
        let (musicResult, videosResult) = await (apple, video)
        guard !Task.isCancelled, requested == revision else { return }
        isLoading = false
        switch musicResult {
        case .success(let response): results = response
        case .failure(let error): musicError = error.localizedDescription
        }
        switch videosResult {
        case .success(let items): videos = items
        case .failure(let error): videoError = error.localizedDescription
        }
    }

    private func searchAppleMusic(_ term: String) async -> Result<MusicCatalogSearchResponse?, Error> {
        guard authorization == .authorized else { return .success(nil) }
        do {
            var request = MusicCatalogSearchRequest(term: term, types: [Song.self, Album.self, Artist.self, Playlist.self, Station.self])
            request.limit = 15
            return .success(try await request.response())
        } catch { return .failure(error) }
    }

    private func searchYouTube(_ term: String) async -> Result<[YouTubeVideo], Error> {
        guard youtubeAccepted, youtube.isConfigured else { return .success([]) }
        do { return .success(try await youtube.search(term)) }
        catch { return .failure(error) }
    }
}

struct CatalogCollectionView: View {
    private enum Collection {
        case album(Album)
        case playlist(Playlist)
    }

    private let collection: Collection
    let catalog: CatalogPlayer
    let stopLocal: () -> Void
    @State private var tracks: [MusicKit.Track]?
    @State private var lastPage: MusicItemCollection<MusicKit.Track>?
    @State private var isLoadingPage = false
    @State private var error: String?

    init(album: Album, catalog: CatalogPlayer, stopLocal: @escaping () -> Void) {
        collection = .album(album)
        self.catalog = catalog
        self.stopLocal = stopLocal
    }

    init(playlist: Playlist, catalog: CatalogPlayer, stopLocal: @escaping () -> Void) {
        collection = .playlist(playlist)
        self.catalog = catalog
        self.stopLocal = stopLocal
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 10) {
                CatalogArtwork(artwork: artwork, width: 230, height: 230).frame(maxWidth: .infinity)
                Text(title).font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary)
                Button("Play", systemImage: "play.fill", action: playAll)
                    .buttonStyle(.borderedProminent)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if let tracks {
                if tracks.isEmpty { Text("No tracks available in this storefront.").foregroundStyle(.secondary) }
                ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                    Button {
                        switch collection {
                        case .album(let album): catalog.play(album, startingAt: track, stopLocal: stopLocal)
                        case .playlist: catalog.play(tracks, startingAt: track, stopLocal: stopLocal)
                        }
                    } label: {
                        CatalogRow(title: track.title, subtitle: track.artistName, artwork: track.artwork ?? artwork)
                    }.foregroundStyle(.primary)
                }
                if lastPage?.hasNextBatch == true {
                    Button("Load more tracks") { Task { await loadNextPage() } }
                        .disabled(isLoadingPage)
                }
            } else if error == nil {
                ProgressView("Loading tracks…")
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle("Apple Music")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard tracks == nil else { return }
            do {
                switch collection {
                case .album(let album): lastPage = try await album.with([.tracks]).tracks
                case .playlist(let playlist): lastPage = try await playlist.with([.tracks]).tracks
                }
                tracks = lastPage.map(Array.init) ?? []
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var title: String {
        switch collection {
        case .album(let album): album.title
        case .playlist(let playlist): playlist.name
        }
    }

    private var subtitle: String {
        switch collection {
        case .album(let album): album.artistName
        case .playlist(let playlist): playlist.curatorName ?? "Playlist"
        }
    }

    private var artwork: Artwork? {
        switch collection {
        case .album(let album): album.artwork
        case .playlist(let playlist): playlist.artwork
        }
    }

    private func playAll() {
        switch collection {
        case .album(let album): catalog.play([album], stopLocal: stopLocal)
        case .playlist(let playlist): catalog.play([playlist], stopLocal: stopLocal)
        }
    }

    private func loadNextPage() async {
        guard let lastPage, !isLoadingPage else { return }
        isLoadingPage = true
        error = nil
        defer { isLoadingPage = false }
        do {
            if let next = try await lastPage.nextBatch() {
                tracks?.append(contentsOf: next)
                self.lastPage = next
            } else {
                self.lastPage = nil
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct CatalogArtistView: View {
    let artist: Artist
    let catalog: CatalogPlayer
    let stopLocal: () -> Void
    @State private var detail: Artist?
    @State private var status: String?

    var body: some View {
        List {
            CatalogArtwork(artwork: artist.artwork, width: 210, height: 210)
                .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            if let station = detail?.station {
                Button("Start artist radio", systemImage: "dot.radiowaves.left.and.right") {
                    catalog.play([station], stopLocal: stopLocal)
                }
            }
            if let songs = detail?.topSongs, !songs.isEmpty {
                Section("Top songs") {
                    ForEach(songs) { song in
                        Button { catalog.play(Array(songs), startingAt: song, stopLocal: stopLocal) } label: {
                            CatalogRow(title: song.title, subtitle: song.albumTitle ?? song.artistName, artwork: song.artwork)
                        }.foregroundStyle(.primary)
                    }
                }
            }
            if let albums = detail?.albums, !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums) { album in
                        NavigationLink {
                            CatalogCollectionView(album: album, catalog: catalog, stopLocal: stopLocal)
                        } label: {
                            CatalogRow(title: album.title, subtitle: album.artistName, artwork: album.artwork)
                        }
                    }
                }
            }
            if let status { Text(status).foregroundStyle(.secondary) }
            if detail == nil && status == nil { ProgressView("Loading artist…") }
        }
        .navigationTitle(artist.name)
        .task(id: artist.id) {
            do { detail = try await artist.with([.topSongs, .albums, .station]) }
            catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
