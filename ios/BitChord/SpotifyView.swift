import AuthenticationServices
import SwiftUI

struct SpotifyView: View {
    let stopLocalPlayer: () -> Void
    @Environment(\.webAuthenticationSession) private var browser
    @State private var token: String?
    @State private var playlists: [SpotifyAPI.Playlist] = []
    @State private var next: Int?
    @State private var working = false
    @State private var status: String?
    private let api = SpotifyAPI()

    var body: some View {
        List {
            Section {
                if let token {
                    NavigationLink {
                        SpotifySongsView(playlist: nil, token: token, stopLocalPlayer: stopLocalPlayer)
                    } label: {
                        Label("Liked Songs", systemImage: "heart")
                    }
                    Button("Disconnect", role: .destructive) {
                        self.token = nil
                        playlists = []
                        next = nil
                        status = nil
                    }
                    .disabled(working)
                } else {
                    Button("Connect Spotify", systemImage: "person.crop.circle", action: connect)
                        .disabled(!api.isConfigured || working)
                }
                if working { ProgressView() }
                if let status { Text(status).foregroundStyle(.secondary) }
                if !api.isConfigured { Text("Set a Spotify client ID in the Xcode configuration to connect.") }
            } footer: {
                Text("BitChord reads your Spotify library. Playback is handled by Spotify on one of your devices.")
            }
            if let token {
                Section("Playlists") {
                    ForEach(playlists) { playlist in
                        NavigationLink(playlist.name) {
                            SpotifySongsView(playlist: playlist, token: token, stopLocalPlayer: stopLocalPlayer)
                        }
                    }
                    if let next {
                        Button("More playlists") { Task { await load(token: token, offset: next) } }
                            .disabled(working)
                    }
                }
            }
            Link("Manage access in Spotify", destination: URL(string: "https://www.spotify.com/account/apps/")!)
        }
        .navigationTitle("Spotify")
    }

    private func connect() {
        working = true
        status = nil
        Task {
            do {
                let attempt = try api.begin()
                let callback: URL
                if let host = api.callbackHost {
                    guard #available(iOS 18.0, *) else {
                        working = false
                        status = "This Spotify callback configuration requires iOS 18 or later."
                        return
                    }
                    callback = try await browser.authenticate(using: attempt.url,
                                                              callback: .https(host: host, path: api.callbackPath),
                                                              preferredBrowserSession: .ephemeral,
                                                              additionalHeaderFields: [:])
                } else {
                    callback = try await browser.authenticate(using: attempt.url, callbackURLScheme: api.callbackScheme,
                                                               preferredBrowserSession: .ephemeral)
                }
                let session = try await api.complete(callback, attempt: attempt)
                token = session
                await load(token: session, offset: 0)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                working = false
            } catch {
                status = error.localizedDescription
                working = false
            }
        }
    }

    private func load(token: String, offset: Int) async {
        working = true
        status = nil
        defer { working = false }
        do {
            let page = try await api.playlists(token: token, offset: offset)
            var existing = Set(playlists.map(\.id))
            playlists += page.items.compactMap { $0 }.filter { existing.insert($0.id).inserted }
            next = page.next != nil && !page.items.isEmpty ? offset + page.items.count : nil
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct SpotifySongsView: View {
    let playlist: SpotifyAPI.Playlist?
    let token: String
    let stopLocalPlayer: () -> Void
    @State private var songs: [SpotifyAPI.Song] = []
    @State private var next: Int?
    @State private var status: String?
    @State private var loading = false
    @State private var sending = false
    private let api = SpotifyAPI()

    var body: some View {
        List {
            if let link = playlist?.url { Link("Open playlist in Spotify", destination: link) }
            if loading { ProgressView() }
            if let status { Text(status).foregroundStyle(.secondary) }
            ForEach(songs.indices, id: \.self) { index in
                let song = songs[index]
                if let url = song.url {
                    Menu {
                        Button("Play on active Spotify device", systemImage: "play.fill") { play(song) }
                            .disabled(sending)
                        Link("Open in Spotify", destination: url)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(song.name ?? "Spotify track").foregroundStyle(.primary)
                            if let artists = song.artists, !artists.isEmpty {
                                Text(artists.map(\.name).joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let next {
                Button("More tracks") { Task { await load(offset: next) } }.disabled(loading)
            }
        }
        .navigationTitle(playlist?.name ?? "Liked Songs")
        .task { if songs.isEmpty { await load(offset: 0) } }
    }

    private func load(offset: Int) async {
        guard !loading else { return }
        loading = true
        status = nil
        defer { loading = false }
        do {
            let page = try await api.songs(playlist: playlist, token: token, offset: offset)
            try Task.checkCancellation()
            songs += page.items.compactMap { $0?.song }
            next = page.next != nil && !page.items.isEmpty ? offset + page.items.count : nil
            if songs.isEmpty && next == nil { status = "No available tracks found." }
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    private func play(_ song: SpotifyAPI.Song) {
        sending = true
        status = nil
        Task {
            defer { sending = false }
            do {
                try await api.play(song, token: token)
                stopLocalPlayer()
                status = "Sent to your active Spotify device."
            } catch { status = error.localizedDescription }
        }
    }
}
