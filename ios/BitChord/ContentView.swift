import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    @ObservedObject var catalog: CatalogPlayer
    @State private var showImporter = false
    @State private var showPlayer = false
    @State private var showCatalogPlayer = false
    @State private var isImporting = false
    @State private var libraryQuery = ""
    @State private var importMessage: String?

    private var visibleTracks: [Track] {
        guard !libraryQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return library.tracks
        }
        return library.tracks.filter {
            $0.title.localizedStandardContains(libraryQuery) ||
            $0.subtitle.localizedStandardContains(libraryQuery)
        }
    }

    var body: some View {
        TabView {
            NavigationStack {
                CatalogView(catalog: catalog, stopLocal: player.stop, localPlayer: player)
                    .safeAreaInset(edge: .bottom, spacing: 0) { activeMiniPlayer }
            }
            .tabItem { Label("Home", systemImage: "house") }

            NavigationStack {
                CatalogSearchView(catalog: catalog, stopLocal: player.stop)
                    .safeAreaInset(edge: .bottom, spacing: 0) { activeMiniPlayer }
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }

            NavigationStack {
                libraryView
                    .navigationTitle("Library")
                    .searchable(text: $libraryQuery, prompt: "Tracks, artists, albums")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Import audio", systemImage: "plus") { showImporter = true }
                                .disabled(isImporting || library.loadError != nil)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                DownloadView()
                            } label: {
                                Label("Download audio", systemImage: "arrow.down.circle")
                            }
                            .disabled(library.loadError != nil)
                        }
                        ToolbarItem(placement: .topBarLeading) {
                            NavigationLink {
                                Form {
                                    NavigationLink("Playback") { PlaybackOptionsView(player: player) }
                                    NavigationLink("Replay") { ReplayView(replay: player.replay) }
                                    NavigationLink("Android backup") {
                                        AndroidBackupView(library: library, player: player)
                                    }
                                    NavigationLink("Android store files") {
                                        AndroidStoreView(library: library, player: player)
                                    }
                                    NavigationLink("ListenBrainz") {
                                        ListenBrainzView(service: player.listenBrainz)
                                    }
                                    NavigationLink("Last.fm") {
                                        LastFMView(service: player.lastFM)
                                    }
                                    NavigationLink("Spotify") {
                                        SpotifyView(stopLocalPlayer: stopPlayback)
                                    }
                                    NavigationLink("Discord") {
                                        DiscordPresenceView(service: player.discordPresence, player: player)
                                    }
                                }
                                .navigationTitle("Library settings")
                            } label: {
                                Label("Library settings", systemImage: "gearshape")
                            }
                        }
                        ToolbarItem(placement: .topBarLeading) {
                            NavigationLink {
                                CollectionsView(library: library, player: player)
                            } label: {
                                Label("Collections", systemImage: "music.note.list")
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { activeMiniPlayer }
            }
            .tabItem { Label("Library", systemImage: "music.note.list") }

            NavigationStack {
                RadioView(library: library, player: player, catalog: catalog, stopPlayback: stopPlayback)
                    .safeAreaInset(edge: .bottom, spacing: 0) { activeMiniPlayer }
            }
            .tabItem { Label("Radio", systemImage: "dot.radiowaves.left.and.right") }

            NavigationStack {
                YouTubeView(pauseLocalPlayer: stopPlayback)
                    .safeAreaInset(edge: .bottom, spacing: 0) { activeMiniPlayer }
            }
            .tabItem { Label("YouTube", systemImage: "play.rectangle") }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio],
                      allowsMultipleSelection: true, onCompletion: importFiles)
        .sheet(isPresented: $showPlayer) {
            NavigationStack {
                NowPlayingView(player: player, library: library)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showPlayer = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showCatalogPlayer) {
            CatalogNowPlaying(catalog: catalog, state: catalog.player.state, queue: catalog.player.queue)
        }
        .alert("Dhun", isPresented: Binding(
            get: { importMessage != nil || player.errorMessage != nil || catalog.errorMessage != nil },
            set: {
                if !$0 {
                    importMessage = nil
                    player.errorMessage = nil
                    catalog.errorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? player.errorMessage ?? catalog.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var activeMiniPlayer: some View {
        if catalog.hasQueue {
            CatalogMiniPlayer(catalog: catalog, state: catalog.player.state, queue: catalog.player.queue) {
                showCatalogPlayer = true
            }
        } else if let track = player.current {
            miniPlayer(track)
        }
    }

    private func stopPlayback() {
        catalog.stop()
        player.stop()
    }

    @ViewBuilder
    private var libraryView: some View {
        if let error = library.loadError {
            ContentUnavailableView("Library unavailable", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if isImporting && library.tracks.isEmpty {
            ProgressView("Importing audio…")
        } else if library.tracks.isEmpty {
            ContentUnavailableView {
                Label("No tracks yet", systemImage: "music.note")
            } description: {
                Text("Import music from Files to listen offline.")
            } actions: {
                Button("Import audio") { showImporter = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if visibleTracks.isEmpty {
            ContentUnavailableView.search(text: libraryQuery)
        } else {
            List {
                if isImporting { ProgressView("Importing audio…") }
                ForEach(visibleTracks) { track in
                    Button {
                        player.start(track, in: library)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: player.current?.id == track.id ? "waveform" : "music.note")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 32, height: 32)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityHidden(true)
                            TrackLabel(track: track)
                        }
                        .foregroundStyle(.primary)
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            do {
                                try library.remove(track)
                                player.remove(track)
                            } catch {
                                if !library.tracks.contains(track) { player.remove(track) }
                                importMessage = error.localizedDescription
                            }
                        }
                    }
                    .contextMenu {
                        Button("Play next", systemImage: "text.insert") { player.enqueue(track, from: library, next: true) }
                        Button("Add to queue", systemImage: "text.append") { player.enqueue(track, from: library, next: false) }
                        Button(library.isFavorite(track) ? "Unlike" : "Like", systemImage: library.isFavorite(track) ? "heart.slash" : "heart") {
                            do { try library.toggleFavorite(track) }
                            catch { importMessage = error.localizedDescription }
                        }
                        if !library.collections.playlists.isEmpty {
                            Menu("Add to playlist", systemImage: "music.note.list") {
                                ForEach(library.collections.playlists) { playlist in
                                    Button(playlist.title) {
                                        do { try library.addToPlaylist([track.id], id: playlist.id) }
                                        catch { importMessage = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func miniPlayer(_ track: Track) -> some View {
        HStack(spacing: 16) {
            Button { showPlayer = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    TrackLabel(track: track)
                    Spacer()
                }
                .contentShape(Rectangle())
                .foregroundStyle(.primary)
            }
            Button(player.isPlaying ? "Pause" : "Play",
                   systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                player.toggle()
            }
            .labelStyle(.iconOnly)
            .font(.title3)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            isImporting = true
            Task {
                defer { isImporting = false }
                var failures: [String] = []
                for url in urls {
                    do {
                        try await library.importTrack(from: url)
                    } catch {
                        failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                if !failures.isEmpty { importMessage = failures.joined(separator: "\n") }
            }
        case .failure(let error):
            importMessage = error.localizedDescription
        }
    }
}

private struct TrackLabel: View {
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).font(.headline).lineLimit(1)
            if !track.subtitle.isEmpty {
                Text(track.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct NowPlayingView: View {
    @ObservedObject var player: LocalPlayer
    @ObservedObject var library: MusicLibrary
    @State private var scrubPosition: Double?
    @State private var queueEditMode = EditMode.inactive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animatedArtwork") private var animatedArtwork = true
    @AppStorage("onlineAnimatedArtwork") private var onlineAnimatedArtwork = false
    @State private var canvasTrack: Track?
    @State private var showCanvasImport = false
    @State private var isSavingCanvas = false
    @State private var canvasRevision = UUID()
    @State private var canvasError: String?

    var body: some View {
        ScrollView {
            if let track = player.current {
                VStack(alignment: .leading, spacing: 22) {
                    Group {
                        if let artwork = player.artwork {
                            Image(uiImage: artwork).resizable().scaledToFill()
                        } else {
                            LinearGradient(colors: [.pink.opacity(0.65), .purple.opacity(0.28)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                                .overlay {
                                    Image(systemName: "music.note")
                                        .font(.system(size: 76, weight: .light))
                                }
                        }
                    }
                    .frame(width: 230, height: 230)
                    .overlay {
                        if animatedArtwork, !reduceMotion,
                           let motion = library.canvas(for: track) ?? (onlineAnimatedArtwork ? player.canvasURL : nil) {
                            MotionArtwork(url: motion, playing: player.isPlaying)
                                .id(canvasRevision)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 28))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                    HStack {
                        TrackLabel(track: track)
                        Spacer()
                        if !player.isStreaming {
                            Button(library.isFavorite(track) ? "Unlike" : "Like",
                                   systemImage: library.isFavorite(track) ? "heart.fill" : "heart") {
                                do { try library.toggleFavorite(track) }
                                catch { player.errorMessage = error.localizedDescription }
                            }
                            .labelStyle(.iconOnly)
                        }
                    }
                    if let bestPart = player.replay.bestPart(for: track), bestPart < player.duration {
                        Button("Best part on this device", systemImage: "sparkles") { player.seek(to: bestPart) }
                            .font(.subheadline)
                    }
                    Slider(value: Binding(
                        get: { min(scrubPosition ?? player.elapsed, max(1, player.duration)) },
                        set: { scrubPosition = $0 }
                    ), in: 0...max(1, player.duration)) { editing in
                        if !editing, let position = scrubPosition {
                            player.seek(to: position)
                            scrubPosition = nil
                        }
                    }
                    .accessibilityLabel("Playback position")
                    .disabled(player.duration <= 0)
                    HStack {
                        Text(time(scrubPosition ?? player.elapsed))
                        Spacer()
                        Text(time(player.duration))
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    HStack(spacing: 40) {
                        Button("Previous track", systemImage: "backward.fill") { player.previous() }
                            .disabled(!player.canGoBack)
                        Button(player.isPlaying ? "Pause" : "Play",
                               systemImage: player.isPlaying ? "pause.circle.fill" : "play.circle.fill") {
                            player.toggle()
                        }
                        .font(.system(size: 56))
                        Button("Next track", systemImage: "forward.fill") { player.next() }
                            .disabled(!player.canAdvance)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.title)
                    .frame(maxWidth: .infinity)
                    if !player.isStreaming {
                        NavigationLink {
                            LyricsView(player: player, library: library)
                        } label: {
                            Label("Lyrics", systemImage: "quote.bubble")
                        }
                        Menu("Motion artwork", systemImage: "photo.on.rectangle.angled") {
                            Button("Choose MP4 from Files", systemImage: "folder") {
                                canvasTrack = track
                                showCanvasImport = true
                            }
                            .disabled(isSavingCanvas)
                            if library.canvas(for: track) != nil {
                                Button("Remove motion artwork", role: .destructive) {
                                    do {
                                        try library.removeCanvas(for: track)
                                        canvasRevision = UUID()
                                    } catch { canvasError = error.localizedDescription }
                                }
                                .disabled(isSavingCanvas)
                            }
                        }
                        if isSavingCanvas { ProgressView("Importing motion artwork…") }
                        if let canvasError { Text(canvasError).font(.footnote).foregroundStyle(.secondary) }
                    }
                    NavigationLink {
                        PlaybackOptionsView(player: player)
                    } label: {
                        Label("Playback controls and stats", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        UpcomingQueueView(player: player)
                            .environment(\.editMode, $queueEditMode)
                    } label: {
                        Label("Up Next", systemImage: "list.bullet")
                    }
                }
                .padding(24)
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note")
            }
        }
        .navigationTitle("Now Playing")
        .fileImporter(isPresented: $showCanvasImport, allowedContentTypes: [.mpeg4Movie]) { result in
            guard let track = canvasTrack else { return }
            canvasTrack = nil
            canvasError = nil
            isSavingCanvas = true
            Task {
                defer { isSavingCanvas = false }
                do {
                    try await library.saveCanvas(from: result.get(), for: track)
                    canvasRevision = UUID()
                } catch { canvasError = error.localizedDescription }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .background {
            LinearGradient(colors: [player.artworkColor.opacity(0.35), Color(uiColor: .systemBackground)],
                           startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.6), value: player.artworkColor)
        }
        .onChange(of: player.current?.id) { _, _ in
            scrubPosition = nil
            canvasError = nil
            canvasRevision = UUID()
        }
    }

    private func time(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
