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
        guard isConfigured else { throw SearchError.unconfigured }
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "www.googleapis.com"
        endpoint.path = "/youtube/v3/search"
        endpoint.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoCategoryId", value: "10"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "maxResults", value: "20"),
            URLQueryItem(name: "q", value: query)
        ]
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

        let responseData = try JSONDecoder().decode(Response.self, from: data)
        var seen: Set<String> = []
        return responseData.items.compactMap { item in
            guard let id = item.id.videoId, YouTubeVideo.isVideoID(id), seen.insert(id).inserted else {
                return nil
            }
            return YouTubeVideo(id: id, title: decodeEntities(item.snippet.title),
                                channel: decodeEntities(item.snippet.channelTitle),
                                thumbnail: item.snippet.thumbnails?.medium?.url
                                    ?? item.snippet.thumbnails?.default?.url)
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

    private struct Response: Decodable {
        struct Item: Decodable {
            struct VideoID: Decodable { let videoId: String? }

            struct Snippet: Decodable {
                struct Thumbnails: Decodable {
                    struct Image: Decodable { let url: URL }
                    let medium: Image?
                    let `default`: Image?
                }

                let title: String
                let channelTitle: String
                let thumbnails: Thumbnails?
            }

            let id: VideoID
            let snippet: Snippet
        }

        let items: [Item]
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
