import Foundation

struct YouTubeVideo: Identifiable, Equatable {
    let id: String
    let title: String
    let channel: String?
    let thumbnail: URL?

    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
    var embedURL: URL { URL(string: "https://www.youtube.com/embed/\(id)?playsinline=1")! }

    static func id(from raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = value.contains("://") ? value : "https://\(value)"
        guard let url = URLComponents(string: input),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host?.lowercased() else { return nil }

        let path = url.path.split(separator: "/").map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be":
            candidate = path.count == 1 ? path.first : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if path == ["watch"] {
                candidate = url.queryItems?.first(where: { $0.name == "v" })?.value
            } else if path.count == 2, ["shorts", "live", "embed"].contains(path[0]) {
                candidate = path[1]
            } else {
                candidate = nil
            }
        default:
            candidate = nil
        }
        return candidate.flatMap { isVideoID($0) ? $0 : nil }
    }

    static func isVideoID(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }
}

struct YouTubeAPI {
    private let apiKey = (Bundle.main.object(forInfoDictionaryKey: "YouTubeAPIKey") as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    var isConfigured: Bool { !apiKey.isEmpty && !apiKey.hasPrefix("$(") }

    func search(_ query: String) async throws -> [YouTubeVideo] {
        let response: VideoPage<SearchItem> = try await fetch("search", with: [
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoCategoryId", value: "10"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "q", value: query)
        ])
        return videos(response.items.compactMap { item in
            item.id.videoId.map { ($0, item.snippet) }
        })
    }

    func trendingMusic(region: String = Locale.current.region?.identifier ?? "US") async throws -> [YouTubeVideo] {
        let response: VideoPage<ChartItem> = try await fetch("videos", parts: "snippet,status", with: [
            URLQueryItem(name: "chart", value: "mostPopular"),
            URLQueryItem(name: "regionCode", value: region),
            URLQueryItem(name: "videoCategoryId", value: "10")
        ])
        return videos(response.items.filter { $0.status.embeddable }.map { ($0.id, $0.snippet) })
    }

    private func fetch<T: Decodable>(_ resource: String, parts: String = "snippet",
                                     with arguments: [URLQueryItem]) async throws -> T {
        guard isConfigured else { throw SearchError.unconfigured }
        var endpoint = URLComponents(string: "https://www.googleapis.com/youtube/v3/\(resource)")!
        endpoint.queryItems = [URLQueryItem(name: "part", value: parts),
                               URLQueryItem(name: "maxResults", value: "20")] + arguments
        guard let url = endpoint.url else { throw SearchError.unavailable }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        if let bundleID = Bundle.main.bundleIdentifier {
            request.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SearchError.unavailable }
        switch http.statusCode {
        case 200..<300: break
        case 400, 401, 403: throw SearchError.configurationOrQuota
        case 429: throw SearchError.configurationOrQuota
        default: throw SearchError.unavailable
        }

        return try JSONDecoder().decode(T.self, from: data)
    }

    private func videos(_ items: [(String, Snippet)]) -> [YouTubeVideo] {
        var seen: Set<String> = []
        return items.compactMap { id, snippet in
            guard YouTubeVideo.isVideoID(id), seen.insert(id).inserted else { return nil }
            return YouTubeVideo(id: id, title: decodeEntities(snippet.title),
                                channel: decodeEntities(snippet.channelTitle),
                                thumbnail: snippet.thumbnails?.best)
        }
    }

    private func decodeEntities(_ value: String) -> String {
        let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " "]
        let pattern = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
        var result = value
        for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            guard let entity = Range(match.range(at: 1), in: value),
                  let range = Range(match.range, in: result) else { continue }
            let token = String(value[entity])
            if let namedValue = named[token] {
                result.replaceSubrange(range, with: namedValue)
            } else if token.hasPrefix("#") {
                let hex = token.hasPrefix("#x")
                if let number = UInt32(token.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                   let scalar = UnicodeScalar(number) {
                    result.replaceSubrange(range, with: String(scalar))
                }
            }
        }
        return result
    }

    private struct VideoPage<Item: Decodable>: Decodable { let items: [Item] }

    private struct SearchItem: Decodable {
        struct VideoID: Decodable { let videoId: String? }
        let id: VideoID
        let snippet: Snippet
    }

    private struct ChartItem: Decodable {
        struct Status: Decodable { let embeddable: Bool }
        let id: String
        let snippet: Snippet
        let status: Status
    }

    private struct Snippet: Decodable {
        struct Thumbnails: Decodable {
            struct Image: Decodable { let url: URL }
            let maxres: Image?
            let standard: Image?
            let high: Image?
            let medium: Image?
            let `default`: Image?

            var best: URL? {
                [maxres, standard, high, medium, `default`].compactMap { $0?.url }.first { $0.scheme == "https" }
            }
        }

        let title: String
        let channelTitle: String
        let thumbnails: Thumbnails?
    }

    private enum SearchError: LocalizedError {
        case unconfigured
        case configurationOrQuota
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unconfigured: return "YouTube search requires a configured API key."
            case .configurationOrQuota: return "YouTube rejected the request. Check the API key, API access, and quota."
            case .unavailable: return "YouTube search is unavailable. Try again shortly."
            }
        }
    }
}
