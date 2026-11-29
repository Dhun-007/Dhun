import Foundation

struct BitChordSource: Sendable {
    struct Manifest: Decodable {
        let name: String?
        let resources: [String]?
        let bitchordAuth: Flag?
        let checkValidLossless: Flag?
        let allowDownloads: Flag?
        let settings: [Setting]?
        var downloadsAllowed: Bool { allowDownloads?.enabled ?? true }

        struct Setting: Decodable {
            let key: String
            let `default`: Flag?
            let options: [Option]?

            struct Option: Decodable {
                let value: Flag
                let label: Flag?
            }
        }

        var qualities: [Quality] {
            var seen = Set<String>()
            return (settings?.first { $0.key == "quality" }?.options ?? []).compactMap { option in
                let value = option.value.value
                guard !value.isEmpty, seen.insert(value).inserted else { return nil }
                return Quality(id: value, title: option.label?.value ?? value)
            }
        }
    }

    struct Quality: Identifiable, Equatable {
        let id: String
        let title: String
    }

    struct Flag: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let item = try decoder.singleValueContainer()
            if let string = try? item.decode(String.self) { value = string }
            else if let bool = try? item.decode(Bool.self) { value = bool ? "true" : "false" }
            else if let number = try? item.decode(Double.self) { value = String(number) }
            else { value = "" }
        }

        var enabled: Bool {
            switch value.lowercased() {
            case "", "false", "0", "0.0", "no", "off": false
            default: true
            }
        }
    }

    struct Song: Decodable, Identifiable, Sendable {
        let id: String
        let title: String
        let artist: String?
        let album: String?
        let artworkURL: String?
        let albumArtworkURL: String?
        let streamURL: String?
        let canvasURL: String?
        let motionArtworkURL: String?

        var artwork: URL? {
            [artworkURL, albumArtworkURL].compactMap { $0 }.compactMap(StreamQuality.audioURL).first
        }

        var canvas: URL? {
            [canvasURL, motionArtworkURL].compactMap { $0 }.compactMap(StreamQuality.audioURL).first
        }

        var subtitle: String {
            [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    private struct SearchResponse: Decodable { let tracks: [Song]? }

    private struct Stream: Decodable {
        let url: String?
        let manifest: String?
        let mediaType: String?
        let format: String?
        let container: String?
        let mimeType: String?
        let encrypted: Flag?
    }

    let baseURL: URL
    private let transport: URLSession?

    init?(_ address: String, transport: URLSession? = nil) {
        guard let input = StreamQuality.audioURL(address),
              var components = URLComponents(url: input, resolvingAgainstBaseURL: false),
              components.fragment == nil, components.query == nil else { return nil }
        if components.path.hasSuffix("/manifest.json") {
            components.path.removeLast("/manifest.json".count)
        }
        guard let url = components.url else { return nil }
        baseURL = url
        self.transport = transport
    }

    func connect() async throws -> Manifest {
        let manifest: Manifest = try await fetch(endpoint("manifest.json"))
        guard manifest.bitchordAuth?.enabled != true else { throw SourceError.authentication }
        guard manifest.checkValidLossless?.enabled != true else { throw SourceError.outputRequired }
        if let resources = manifest.resources, !resources.isEmpty,
           !resources.contains(where: { $0.lowercased() == "search" }) {
            throw SourceError.searchUnavailable
        }
        return manifest
    }

    func search(_ term: String, manifest: Manifest, quality: String? = nil) async throws -> [Song] {
        let response: SearchResponse = try await fetch(endpoint("search", query: term, manifest: manifest, quality: quality))
        var seen: Set<String> = []
        return (response.tracks ?? []).filter {
            !$0.id.isEmpty && !$0.title.isEmpty && seen.insert($0.id).inserted
        }
    }

    func stream(_ song: Song, manifest: Manifest, quality: String? = nil, forDownload: Bool = false) async throws -> URL {
        guard !forDownload || manifest.downloadsAllowed else { throw SourceError.downloadDenied }
        if let value = song.streamURL, let direct = StreamQuality.audioURL(value) {
            try validateMedia(direct, manifestFormats: [], forDownload: forDownload)
            return direct
        }
        guard song.id != ".", song.id != "..",
              var components = URLComponents(url: baseURL.appendingPathComponent("stream"), resolvingAgainstBaseURL: false),
              let escaped = song.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~:")))
        else { throw SourceError.unsupported }
        components.percentEncodedPath += "/" + escaped
        components.queryItems = queryItems(for: manifest, quality: quality)
        guard let url = components.url else { throw SourceError.unsupported }
        let stream: Stream = try await fetch(url)
        let formats = [stream.manifest, stream.mediaType, stream.format, stream.container, stream.mimeType]
            .compactMap { $0?.lowercased() }
        guard stream.encrypted?.enabled != true,
              let raw = stream.url, let playable = StreamQuality.audioURL(raw) else { throw SourceError.unsupported }
        try validateMedia(playable, manifestFormats: formats, forDownload: forDownload)
        return playable
    }

    private func validateMedia(_ url: URL, manifestFormats: [String], forDownload: Bool) throws {
        let ext = url.pathExtension.lowercased()
        guard ext != "mpd", !manifestFormats.contains(where: { $0 == "dash" || $0.contains("dash+xml") })
        else { throw SourceError.unsupported }
        if forDownload && (ext == "m3u8" || manifestFormats.contains(where: { $0 == "hls" || $0.contains("mpegurl") })) {
            throw SourceError.downloadUnsupported
        }
    }

    private func endpoint(_ path: String, query: String? = nil, manifest: Manifest? = nil, quality: String? = nil) -> URL {
        let url = baseURL.appendingPathComponent(path)
        guard let query, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
            + (manifest.flatMap { queryItems(for: $0, quality: quality) } ?? [])
        return components.url ?? url
    }

    private func queryItems(for manifest: Manifest, quality: String?) -> [URLQueryItem]? {
        let chosen = manifest.qualities.first { $0.id == quality }?.id
        let defaults = (manifest.settings ?? []).compactMap { setting -> URLQueryItem? in
            let value = setting.key == "quality" ? chosen ?? setting.default?.value : setting.default?.value
            guard !setting.key.isEmpty, setting.key != "q", let value else { return nil }
            return URLQueryItem(name: setting.key, value: value)
        }
        return defaults.isEmpty ? nil : defaults
    }

    private func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = transport ?? URLSession(configuration: .ephemeral)
        defer { if transport == nil { session.finishTasksAndInvalidate() } }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme?.lowercased() == "https" else {
            throw SourceError.unavailable
        }
        if http.statusCode == 401 || http.statusCode == 403 { throw SourceError.authentication }
        guard (200..<300).contains(http.statusCode), response.expectedContentLength <= 2_000_000 else {
            throw SourceError.unavailable
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw SourceError.unavailable }
            data.append(byte)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    enum SourceError: LocalizedError {
        case unavailable, authentication, outputRequired, searchUnavailable, unsupported, downloadDenied, downloadUnsupported

        var errorDescription: String? {
            switch self {
            case .unavailable: "The add-on couldn’t complete this request."
            case .authentication: "This add-on requires authorization that Dhun doesn’t have."
            case .outputRequired: "This add-on requires a verified lossless output route."
            case .searchUnavailable: "This add-on doesn’t offer catalog search."
            case .unsupported: "This track has no compatible HTTPS audio or HLS stream."
            case .downloadDenied: "This add-on disables downloads."
            case .downloadUnsupported: "This track is available as an HLS stream. Saving requires a direct audio file."
            }
        }
    }
}
