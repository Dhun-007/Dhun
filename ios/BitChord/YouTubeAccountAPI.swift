import Foundation

struct YouTubeAccountAPI {
    struct Playlist: Decodable, Identifiable {
        struct Snippet: Decodable { let title: String }
        let id: String
        let snippet: Snippet
    }

    struct PlaylistItem: Decodable, Identifiable {
        struct Snippet: Decodable {
            struct ResourceID: Decodable { let videoId: String? }
            let title: String
            let resourceId: ResourceID
            let videoOwnerChannelTitle: String?
        }

        let id: String
        let snippet: Snippet
        var video: YouTubeVideo? {
            guard let videoID = snippet.resourceId.videoId, YouTubeVideo.isVideoID(videoID) else { return nil }
            return YouTubeVideo(id: videoID, title: snippet.title, channel: snippet.videoOwnerChannelTitle, thumbnail: nil)
        }
    }

    struct Page<Item: Decodable>: Decodable {
        let items: [Item]
        let nextPageToken: String?
    }

    let token: String

    func playlists(after page: String? = nil) async throws -> Page<Playlist> {
        try await fetch("playlists", selectors: [URLQueryItem(name: "mine", value: "true")], page: page)
    }

    func items(in playlist: String, after page: String? = nil) async throws -> Page<PlaylistItem> {
        try await fetch("playlistItems", selectors: [URLQueryItem(name: "playlistId", value: playlist)], page: page)
    }

    private func fetch<Item: Decodable>(_ resource: String, selectors: [URLQueryItem],
                                        page: String?) async throws -> Page<Item> {
        var url = URLComponents(string: "https://www.googleapis.com/youtube/v3/\(resource)")!
        url.queryItems = [URLQueryItem(name: "part", value: "snippet"),
                          URLQueryItem(name: "maxResults", value: "50")] + selectors
        if let page { url.queryItems?.append(URLQueryItem(name: "pageToken", value: page)) }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401 { throw APIError.expired }
        guard status == 200 else { throw APIError.unavailable }
        return try JSONDecoder().decode(Page<Item>.self, from: data)
    }

    private enum APIError: LocalizedError {
        case expired, unavailable

        var errorDescription: String? {
            switch self {
            case .expired: return "Your Google session expired. Sign out and sign in again."
            case .unavailable: return "YouTube playlists could not be loaded. Check API access and quota."
            }
        }
    }
}
