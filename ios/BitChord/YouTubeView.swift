import SwiftUI
import UIKit
import WebKit

struct YouTubeView: View {
    let pauseLocalPlayer: () -> Void

    @AppStorage("youtubeTermsAccepted") private var termsAccepted = false
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var searchRequest = 0
    @State private var link = ""
    @State private var videos: [YouTubeVideo] = []
    @State private var selectedVideo: YouTubeVideo?
    @State private var searchError: String?
    @State private var linkError: String?
    @State private var isSearching = false

    private let api = YouTubeAPI()

    var body: some View {
        List {
            if termsAccepted {
                if api.isConfigured {
                    Section {
                        NavigationLink {
                            YouTubeDiscoverView(stopLocalPlayer: pauseLocalPlayer)
                        } label: {
                            Label("Discover music", systemImage: "sparkle.magnifyingglass")
                        }
                    }
                    Section("Search YouTube") {
                        TextField("Song, artist, or video", text: $query)
                            .submitLabel(.search)
                            .onSubmit(search)
                        Button("Search YouTube", systemImage: "magnifyingglass", action: search)
                            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if isSearching { ProgressView("Searching…") }
                        if let searchError { Text(searchError).foregroundStyle(.secondary) }
                    }
                }
                Section("Open a YouTube link") {
                    TextField("Paste a YouTube video link", text: $link)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(openLink)
                    Button("Open in YouTube player", systemImage: "play.rectangle", action: openLink)
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let linkError { Text(linkError).foregroundStyle(.secondary) }
                }
                Section {
                    NavigationLink {
                        YouTubeAccountView(stopLocalPlayer: pauseLocalPlayer)
                    } label: {
                        Label("Your YouTube playlists", systemImage: "person.crop.circle")
                    }
                    NavigationLink {
                        ListenTogetherView(stopLocalPlayer: pauseLocalPlayer)
                    } label: {
                        Label("Listen Together", systemImage: "person.2")
                    }
                }
                if !videos.isEmpty {
                    Section("YouTube results") {
                        ForEach(videos) { video in
                            Button { selectedVideo = video } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: video.thumbnail) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Image(systemName: "play.rectangle")
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            .background(.quaternary)
                                    }
                                    .frame(width: 88, height: 50)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(video.title).lineLimit(2)
                                        if let channel = video.channel {
                                            Text(channel).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            } else {
                Section {
                    Text("BitChord uses YouTube API Services. Opening a video connects to YouTube. If search is configured, search terms are sent to YouTube. Google handles this data under its Privacy Policy.")
                    Button("Agree and continue") { termsAccepted = true }
                }
            }
            Section {
                Link("YouTube Terms of Service", destination: URL(string: "https://www.youtube.com/t/terms")!)
                Link("Google Privacy Policy", destination: URL(string: "https://policies.google.com/privacy")!)
                NavigationLink("BitChord privacy information") {
                    Form {
                        Section("Local library") {
                            Text("BitChord copies the audio files you select into its private library. You can remove them in Library.")
                        }
                        Section("YouTube") {
                            Text("BitChord stores your consent preference on this device. YouTube search sends the terms you submit to YouTube, and playback connects to YouTube's player. If you sign in with Google, BitChord reads your YouTube playlists and keeps that data in memory while the account screen is open. You can revoke access on the account screen or in your Google Account. BitChord has no analytics.")
                            Link("Google Privacy Policy", destination: URL(string: "https://policies.google.com/privacy")!)
                        }
                    }
                    .navigationTitle("Privacy")
                }
                if termsAccepted {
                    Button("Reset YouTube consent", role: .destructive) {
                        termsAccepted = false
                        submittedQuery = ""
                        searchRequest += 1
                        videos = []
                        searchError = nil
                        query = ""
                        link = ""
                        linkError = nil
                    }
                }
            } footer: {
                Text("By using the YouTube features, you agree to the YouTube Terms of Service.")
            }
        }
        .navigationTitle("YouTube")
        .task(id: searchRequest) {
            guard !submittedQuery.isEmpty, termsAccepted else {
                isSearching = false
                return
            }
            isSearching = true
            videos = []
            searchError = nil
            do {
                let results = try await api.search(submittedQuery)
                try Task.checkCancellation()
                videos = results
                if results.isEmpty { searchError = "No playable YouTube videos found." }
                isSearching = false
            } catch {
                guard !Task.isCancelled else { return }
                searchError = error.localizedDescription
                isSearching = false
            }
        }
        .sheet(item: $selectedVideo) { video in
            YouTubePlayerView(video: video)
                .onAppear(perform: pauseLocalPlayer)
        }
    }

    private func search() {
        let request = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isSearching else { return }
        submittedQuery = request
        searchRequest += 1
    }

    private func openLink() {
        guard let id = YouTubeVideo.id(from: link) else {
            linkError = "Enter a direct link to a YouTube video."
            return
        }
        linkError = nil
        selectedVideo = YouTubeVideo(id: id, title: "YouTube video", channel: nil, thumbnail: nil)
    }
}

struct YouTubePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var playbackFailed = false
    let video: YouTubeVideo

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if scenePhase == .active {
                    YouTubeWebPlayer(video: video) { playbackFailed = true }
                        .frame(height: 200)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if playbackFailed {
                            Text("The player could not load. You can open the video in YouTube.")
                                .foregroundStyle(.secondary)
                        }
                        Text(video.title).font(.headline)
                        if let channel = video.channel { Text(channel).foregroundStyle(.secondary) }
                        Link("Watch on YouTube", destination: video.watchURL)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct YouTubeWebPlayer: UIViewRepresentable {
    let video: YouTubeVideo
    let onError: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onError: onError) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.scrollView.isScrollEnabled = false
        var request = URLRequest(url: video.embedURL)
        if let bundleID = Bundle.main.bundleIdentifier?.lowercased() {
            request.setValue("https://\(bundleID)/", forHTTPHeaderField: "Referer")
        }
        webView.load(request)
        return webView
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onError: () -> Void

        init(onError: @escaping () -> Void) { self.onError = onError }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onError() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onError() }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
               url.scheme == "https" {
                UIApplication.shared.open(url)
            }
            return nil
        }
    }
}
