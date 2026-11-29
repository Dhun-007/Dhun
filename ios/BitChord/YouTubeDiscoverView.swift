import SwiftUI

struct YouTubeDiscoverView: View {
    let stopLocalPlayer: () -> Void
    @State private var selection = "Trending"
    @State private var videos: [YouTubeVideo] = []
    @State private var selected: YouTubeVideo?
    @State private var status: String?
    @State private var isLoading = false
    @State private var reload = 0

    private let categories = ["Trending", "Pop", "Hip-hop", "Indie", "Electronic", "Jazz", "Classical"]
    private let api = YouTubeAPI()

    var body: some View {
        List {
            Section {
                Link("Open YouTube Music recommendations", destination: URL(string: "https://music.youtube.com/")!)
            } footer: {
                Text("Your personalized feed uses your signed-in YouTube Music account.")
            }
            if api.isConfigured {
                Picker("Music", selection: $selection) {
                    ForEach(categories, id: \.self) { category in Text(category) }
                }
            }
            if isLoading { ProgressView("Loading music…") }
            if let status {
                Text(status).foregroundStyle(.secondary)
                Button("Retry") { reload += 1 }
            }
            Section(selection == "Trending" ? "Trending music in your region" : "\(selection) on YouTube") {
                ForEach(videos) { video in
                    Button { selected = video } label: {
                        HStack(spacing: 12) {
                            YouTubeThumbnail(url: video.thumbnail)
                            VStack(alignment: .leading) {
                                Text(video.title).lineLimit(2)
                                if let channel = video.channel { Text(channel).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationTitle("Discover music")
        .task(id: "\(selection):\(reload)") {
            guard api.isConfigured else { return }
            isLoading = true
            status = nil
            videos = []
            do {
                let results = selection == "Trending" ? try await api.trendingMusic()
                    : try await api.search("\(selection) music")
                try Task.checkCancellation()
                videos = results
                if results.isEmpty { status = "No playable videos found." }
                isLoading = false
            } catch {
                if !Task.isCancelled {
                    status = error.localizedDescription
                    isLoading = false
                }
            }
        }
        .sheet(item: $selected) { video in
            YouTubePlayerView(video: video).onAppear(perform: stopLocalPlayer)
        }
    }
}

struct YouTubeThumbnail: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "play.rectangle").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 64, height: 42)
        .clipShape(.rect(cornerRadius: 7))
        .accessibilityHidden(true)
    }
}
