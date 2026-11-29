import AVFoundation
import Foundation

struct SongLyrics: Equatable {
    struct Word: Equatable {
        let start: Double?
        let text: String
    }

    struct Line: Identifiable, Equatable {
        let id: Int
        let start: Double?
        let words: [Word]

        var text: String { words.map(\.text).joined() }
    }

    let lines: [Line]
    var isTimed: Bool { lines.first?.start != nil }

    func activeLine(at seconds: Double) -> Int? {
        guard isTimed else { return nil }
        return lines.last(where: { ($0.start ?? .infinity) <= seconds })?.id
    }

    init?(text: String) {
        let source = text.components(separatedBy: .newlines)
        let offset = source.compactMap { line -> Double? in
            guard line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") else { return nil }
            return Double(line.dropFirst(8).dropLast())
        }.last ?? 0
        var timed: [(Double, [Word])] = []
        var plain: [[Word]] = []

        for raw in source {
            var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            var starts: [Double] = []
            while body.first == "[", let end = body.firstIndex(of: "]"),
                  let time = Self.seconds(body[body.index(after: body.startIndex)..<end]) {
                starts.append(time)
                body = body[body.index(after: end)...]
            }
            if !starts.isEmpty {
                for start in starts {
                    let words = Self.parseWords(body, start: start, offset: offset / 1000)
                    timed.append((max(0, start + offset / 1000), words))
                }
            } else if !body.isEmpty, !Self.isHeader(body) {
                plain.append([Word(start: nil, text: String(body))])
            }
        }

        if timed.contains(where: { $0.1.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) }) {
            let ordered = timed.enumerated().sorted {
                $0.element.0 == $1.element.0 ? $0.offset < $1.offset : $0.element.0 < $1.element.0
            }
            lines = ordered.enumerated().map {
                Line(id: $0.offset, start: $0.element.element.0, words: $0.element.element.1)
            }
        } else if !plain.isEmpty {
            lines = plain.enumerated().map { Line(id: $0.offset, start: nil, words: $0.element) }
        } else {
            return nil
        }
    }

    static func embedded(in asset: AVAsset) async -> SongLyrics? {
        if let url = (asset as? AVURLAsset)?.url, url.isFileURL,
           let data = try? readLocalLyrics(at: sidecar(for: url)),
           let lyrics = SongLyrics(text: data) {
            return lyrics
        }
        let metadata = (try? await asset.load(.metadata)) ?? []
        let candidates = metadata.filter { item in
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            return identifier.contains("lyrics") || identifier.hasSuffix("/uslt") || identifier.hasSuffix("lyr")
        }
        for candidate in candidates {
            if let text = try? await candidate.load(.stringValue), let lyrics = SongLyrics(text: text) {
                return lyrics
            }
        }
        return nil
    }

    static func sidecar(for audio: URL) -> URL {
        audio.appendingPathExtension("lyrics.lrc")
    }

    static func readLocalLyrics(at url: URL) throws -> String {
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        let limit = 512 * 1024
        let data = try stream.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LyricsError.invalidFile }
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding) else { throw LyricsError.invalidFile }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
    }

    static func lookup(for track: Track, duration: Double) async throws -> String {
        guard let artist = track.artist, !artist.isEmpty else { throw LyricsError.missingArtist }
        var url = URLComponents(string: "https://lrclib.net/api/get")!
        var arguments = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if let album = track.album { arguments.append(URLQueryItem(name: "album_name", value: album)) }
        if duration.isFinite, duration >= 1, duration <= 3600 {
            arguments.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        url.queryItems = arguments
        var request = URLRequest(url: url.url!)
        request.setValue("BitChord-iOS/0.2 (https://github.com/hgurjar-creater/BitChord)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw LyricsError.serviceUnavailable }
        if status == 404 { throw LyricsError.noLyrics }
        guard status == 200 else { throw LyricsError.serviceUnavailable }
        struct Result: Decodable { let syncedLyrics: String?; let plainLyrics: String? }
        let result = try JSONDecoder().decode(Result.self, from: data)
        for candidate in [result.syncedLyrics, result.plainLyrics].compactMap({ $0 }) {
            if SongLyrics(text: candidate) != nil { return candidate }
        }
        throw LyricsError.noLyrics
    }

    private static func parseWords(_ body: Substring, start: Double, offset: Double) -> [Word] {
        var words: [Word] = []
        var position = body.startIndex
        var startTime: Double = start
        var buffer = ""

        while position < body.endIndex {
            if body[position] == "<", let end = body[position...].firstIndex(of: ">"),
               let time = seconds(body[body.index(after: position)..<end]) {
                if !buffer.isEmpty { words.append(Word(start: max(0, startTime + offset), text: buffer)) }
                buffer = ""
                startTime = time
                position = body.index(after: end)
            } else {
                buffer.append(body[position])
                position = body.index(after: position)
            }
        }
        if !buffer.isEmpty { words.append(Word(start: max(0, startTime + offset), text: buffer)) }
        return words
    }

    private static func seconds(_ stamp: Substring) -> Double? {
        let fields = stamp.split(separator: ":", maxSplits: 1)
        guard fields.count == 2, let minutes = Double(fields[0]), minutes >= 0, minutes < 1000,
              let seconds = Double(fields[1].replacingOccurrences(of: ",", with: ".")),
              seconds >= 0, seconds < 60 else { return nil }
        return minutes * 60 + seconds
    }

    private static func isHeader(_ line: Substring) -> Bool {
        line.range(of: #"^\[[A-Za-z]+:.*\]$"#, options: .regularExpression) != nil
    }
}

enum LyricsError: LocalizedError {
    case invalidFile, missingArtist, noLyrics, serviceUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "Choose a UTF-8 or UTF-16 lyrics file under 512 KB."
        case .missingArtist: return "Online lyrics lookup requires artist metadata."
        case .noLyrics: return "No lyrics matched this track."
        case .serviceUnavailable: return "LRCLIB is unavailable right now."
        }
    }
}
