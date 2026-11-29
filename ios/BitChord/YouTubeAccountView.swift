import AuthenticationServices
import SwiftUI

struct YouTubeAccountView: View {
    @Environment(\.webAuthenticationSession) private var browser
    @State private var token: String?
    @State private var playlists: [YouTubeAccountAPI.Playlist] = []
    @State private var nextPage: String?
    @State private var isWorking = false
    @State private var status: String?
    let stopLocalPlayer: () -> Void

    private let oauth = GoogleOAuth()

    var body: some View {
        List {
            Section {
                if token == nil {
                    Button("Sign in with Google", systemImage: "person.crop.circle", action: signIn)
                        .disabled(!oauth.isConfigured || isWorking)
                } else {
                    Button("Sign out and revoke access", role: .destructive, action: signOut)
                        .disabled(isWorking)
                }
                if isWorking { ProgressView() }
                if !oauth.isConfigured { Text("This build needs a Google iOS OAuth client ID.").foregroundStyle(.secondary) }
                if let status { Text(status).foregroundStyle(.secondary) }
            } footer: {
                Text("BitChord requests read-only access to your YouTube playlists. Your session and playlist data are kept in memory until you leave this screen.")
            }
            if let token {
                Section("Your YouTube playlists") {
                    if playlists.isEmpty, !isWorking { Text("No playlists found.").foregroundStyle(.secondary) }
                    ForEach(playlists) { playlist in
                        NavigationLink(playlist.snippet.title) {
                            YouTubePlaylistView(playlist: playlist, api: YouTubeAccountAPI(token: token),
                                                stopLocalPlayer: stopLocalPlayer)
                        }
                    }
                    if let nextPage {
                        Button("More playlists") { loadMore(token: token, page: nextPage) }
                            .disabled(isWorking)
                    }
                }
            }
            Link("Manage BitChord access in your Google Account",
                 destination: URL(string: "https://myaccount.google.com/connections")!)
        }
        .navigationTitle("YouTube playlists")
    }

    private func signIn() {
        isWorking = true
        status = nil
        Task {
            defer { isWorking = false }
            do {
                let attempt = try oauth.begin()
                let callback = try await browser.authenticate(using: attempt.url, callbackURLScheme: oauth.callbackScheme,
                                                               preferredBrowserSession: .ephemeral)
                let session = try await oauth.complete(callback, attempt: attempt)
                token = session.accessToken
                let page = try await YouTubeAccountAPI(token: session.accessToken).playlists()
                playlists = page.items
                nextPage = page.nextPageToken
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                return
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func loadMore(token: String, page: String) {
        isWorking = true
        status = nil
        Task {
            defer { isWorking = false }
            do {
                let batch = try await YouTubeAccountAPI(token: token).playlists(after: page)
                let existing = Set(playlists.map(\.id))
                playlists += batch.items.filter { !existing.contains($0.id) }
                nextPage = batch.nextPageToken
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func signOut() {
        guard let token else { return }
        self.token = nil
        playlists = []
        nextPage = nil
        isWorking = true
        status = nil
        Task {
            defer { isWorking = false }
            do {
                try await oauth.revoke(token)
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

private struct YouTubePlaylistView: View {
    let playlist: YouTubeAccountAPI.Playlist
    let api: YouTubeAccountAPI
    let stopLocalPlayer: () -> Void
    @State private var entries: [YouTubeAccountAPI.PlaylistItem] = []
    @State private var nextPage: String?
    @State private var status: String?
    @State private var isLoading = false
    @State private var selected: YouTubeVideo?

    var body: some View {
        List {
            if isLoading { ProgressView() }
            if let status { Text(status).foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                if let video = entry.video {
                    Button { selected = video } label: {
                        VStack(alignment: .leading) {
                            Text(video.title)
                            if let channel = video.channel {
                                Text(channel).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            if let nextPage {
                Button("More videos") { Task { await load(after: nextPage) } }
                    .disabled(isLoading)
            } else if entries.isEmpty, !isLoading, status == nil {
                Text("No videos found.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(playlist.snippet.title)
        .task { if entries.isEmpty { await load(after: nil) } }
        .sheet(item: $selected) { video in
            YouTubePlayerView(video: video).onAppear(perform: stopLocalPlayer)
        }
    }

    private func load(after page: String?) async {
        guard !isLoading else { return }
        isLoading = true
        status = nil
        defer { isLoading = false }
        do {
            let batch = try await api.items(in: playlist.id, after: page)
            let existing = Set(entries.map(\.id))
            entries += batch.items.filter { !existing.contains($0.id) }
            nextPage = batch.nextPageToken
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }
}
