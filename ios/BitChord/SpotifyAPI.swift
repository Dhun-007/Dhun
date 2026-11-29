import CryptoKit
import Foundation
import Security

struct SpotifyAPI {
    struct Attempt {
        let url: URL
        let state: String
        let verifier: String
    }

    struct Page<Item: Decodable>: Decodable {
        let items: [Item?]
        let next: String?
    }

    struct Playlist: Decodable, Identifiable {
        let id: String
        let name: String
        var url: URL? { SpotifyAPI.open(kind: "playlist", id: id) }
    }

    struct Song: Decodable {
        struct Artist: Decodable { let name: String }
        let id: String?
        let name: String?
        let artists: [Artist]?
        let is_local: Bool?
        var url: URL? { id.flatMap { SpotifyAPI.open(kind: "track", id: $0) } }
    }

    struct Item: Decodable {
        let track: Song?
        let item: Song?
        var song: Song? {
            guard let value = item ?? track, value.is_local != true, value.url != nil else { return nil }
            return value
        }
    }

    let clientID = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? ""
    let callbackScheme = "bitchord-spotify"
    let callbackPath = "/spotify/callback"
    var callbackHost: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "SpotifyRedirectHost") as? String ?? ""
        guard value.range(of: #"^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil
        else { return nil }
        return value.lowercased()
    }
    private var redirect: String {
        callbackHost.map { "https://\($0)\(callbackPath)" } ?? "\(callbackScheme)://callback"
    }
    var isConfigured: Bool { clientID.range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil }

    func begin() throws -> Attempt {
        guard isConfigured else { throw APIError.unconfigured }
        let verifier = try random()
        let state = try random()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var url = URLComponents(string: "https://accounts.spotify.com/authorize")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: "playlist-read-private playlist-read-collaborative user-library-read user-modify-playback-state")
        ]
        return Attempt(url: url.url!, state: state, verifier: verifier)
    }

    func complete(_ callback: URL, attempt: Attempt) async throws -> String {
        guard let result = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              matchesCallback(result),
              result.queryItems?.first(where: { $0.name == "state" })?.value == attempt.state,
              let code = result.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw APIError.invalidCallback }

        let params = ["client_id": clientID, "redirect_uri": redirect,
                      "grant_type": "authorization_code", "code": code, "code_verifier": attempt.verifier]
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(params.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
        struct Token: Decodable { let access_token: String }
        let data = try await send(request)
        return try JSONDecoder().decode(Token.self, from: data).access_token
    }

    private func matchesCallback(_ result: URLComponents) -> Bool {
        if let callbackHost {
            return result.scheme == "https" && result.host?.lowercased() == callbackHost
                && result.path == callbackPath && result.port == nil && result.user == nil
        }
        return result.scheme == callbackScheme && result.host == "callback" && result.path.isEmpty
    }

    func playlists(token: String, offset: Int) async throws -> Page<Playlist> {
        try await page(path: "me/playlists", token: token, offset: offset)
    }

    func songs(playlist: Playlist?, token: String, offset: Int) async throws -> Page<Item> {
        if let playlist {
            guard playlist.url != nil else { throw APIError.unavailable }
            return try await page(path: "playlists/\(playlist.id)/items", token: token, offset: offset)
        }
        return try await page(path: "me/tracks", token: token, offset: offset)
    }

    func play(_ song: Song, token: String) async throws {
        guard let id = song.id, song.url != nil else { throw APIError.unavailable }
        var request = request(for: URL(string: "https://api.spotify.com/v1/me/player/play")!, token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["uris": ["spotify:track:\(id)"]])
        _ = try await send(request, playback: true)
    }

    private func page<T: Decodable>(path: String, token: String, offset: Int) async throws -> Page<T> {
        var endpoint = URLComponents(string: "https://api.spotify.com/v1/\(path)")!
        endpoint.queryItems = [URLQueryItem(name: "limit", value: "25"),
                               URLQueryItem(name: "offset", value: String(offset))]
        let data = try await send(request(for: endpoint.url!, token: token))
        return try JSONDecoder().decode(Page<T>.self, from: data)
    }

    private func request(for url: URL, token: String) -> URLRequest {
        var result = URLRequest(url: url)
        result.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return result
    }

    private func send(_ request: URLRequest, playback: Bool = false) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.unavailable }
        switch status {
        case 200..<300: return data
        case 401: throw APIError.expired
        case 403 where playback, 404 where playback: throw APIError.noPlayer
        case 403: throw APIError.access
        case 429: throw APIError.rateLimited
        default: throw APIError.unavailable
        }
    }

    private static func open(kind: String, id: String) -> URL? {
        guard id.range(of: #"^[a-zA-Z0-9]{1,40}$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://open.spotify.com/\(kind)/\(id)")
    }

    private func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard result == errSecSuccess else { throw APIError.unavailable }
        return base64URL(Data(bytes))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private enum APIError: LocalizedError {
        case unconfigured, invalidCallback, expired, access, noPlayer, rateLimited, unavailable

        var errorDescription: String? {
            switch self {
            case .unconfigured: return "This build needs a Spotify client ID."
            case .invalidCallback: return "Spotify did not return a valid sign-in result."
            case .expired: return "Your Spotify session expired. Sign out and connect again."
            case .access: return "Spotify denied access. Check the app’s allowed users and playlist permissions."
            case .noPlayer: return "Open Spotify on a playback device and try again. Remote playback requires Spotify Premium."
            case .rateLimited: return "Spotify is temporarily limiting requests. Try again shortly."
            case .unavailable: return "Spotify could not complete the request."
            }
        }
    }
}
