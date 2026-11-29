import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AndroidStoreImport: Sendable {
    struct Playlist: Codable, Identifiable, Sendable {
        struct Song: Codable, Sendable {
            let videoId: String?
            let title: String?
            let artist: String?

            var video: YouTubeVideo? {
                guard let videoId, YouTubeVideo.isVideoID(videoId) else { return nil }
                return YouTubeVideo(id: videoId, title: title ?? videoId, channel: artist, thumbnail: nil)
            }
        }

        let id: String
        let title: String
        let songs: [Song]
    }

    var playlists: [Playlist]?
    var month: AndroidBackup.Month?
    var crossfade: Int?
    var automix: Bool?
    var mediaEntries: [AndroidMediaEntry]?

    static func read(_ url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let prefix = try file.read(upToCount: 16) ?? Data()
        if prefix == Data("SQLite format 3\u{0}".utf8) {
            return Self(mediaEntries: try AndroidMediaStore.read(url))
        }
        try file.seek(toOffset: 0)
        let max = 30 * 1024 * 1024
        let data = try file.read(upToCount: max + 1) ?? Data()
        guard data.count <= max else { throw ImportError.tooLarge }

        if url.pathExtension.lowercased() == "xml" {
            guard let text = String(data: data, encoding: .utf8),
                  !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
                  !text.localizedCaseInsensitiveContains("<!ENTITY") else { throw ImportError.invalid }
            let parser = XMLParser(data: data)
            let map = PreferencesParser()
            parser.delegate = map
            parser.shouldResolveExternalEntities = false
            guard parser.parse(), map.validRoot else { throw ImportError.invalid }
            var result = Self()
            if let raw = map.playlists {
                result.playlists = try decodePlaylists(Data(raw.utf8))
            }
            result.crossfade = map.crossfade.flatMap { (0...12).contains($0) ? $0 : nil }
            result.automix = map.automix
            guard result.playlists != nil || result.crossfade != nil || result.automix != nil else {
                throw ImportError.invalid
            }
            return result
        }

        let decoder = JSONDecoder()
        if let month = try? decoder.decode(AndroidBackup.Month.self, from: data),
           month.month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
           month.tracks != nil {
            return Self(month: month)
        }
        return try Self(playlists: decodePlaylists(data))
    }

    private static func decodePlaylists(_ data: Data) throws -> [Playlist] {
        let decoder = JSONDecoder()
        guard let values = try? decoder.decode([Playlist].self, from: data) else { throw ImportError.invalid }
        var ids = Set<String>()
        return values.filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
    }

    private final class PreferencesParser: NSObject, XMLParserDelegate {
        var playlists: String?
        var crossfade: Int?
        var automix: Bool?
        var validRoot = false
        private var depth = 0
        private var playlistText: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            if depth == 1 { validRoot = name == "map" }
            guard validRoot, depth == 2 else { return }
            switch (name, attributes["name"]) {
            case ("string", "playlists_json"): playlistText = ""
            case ("int", "crossfade_seconds"): crossfade = attributes["value"].flatMap(Int.init)
            case ("boolean", "smart_fade_enabled"):
                switch attributes["value"] {
                case "true": automix = true
                case "false": automix = false
                default: break
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if depth == 2 { playlistText?.append(string) }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if depth == 2, let string = String(data: data, encoding: .utf8) { playlistText?.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if depth == 2, name == "string", let value = playlistText {
                playlists = value
                playlistText = nil
            }
            depth -= 1
        }
    }

    private enum ImportError: LocalizedError {
        case tooLarge, invalid

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "Choose a BitChord file under 30 MB."
            case .invalid: return "Choose a BitChord playlist store, playback preferences XML, or monthly listening JSON."
            }
        }
    }
}

struct AndroidStoreView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    @State private var chooseFile = false
    @State private var busy = false
    @State private var message: String?
    @State private var incoming: AndroidStoreImport?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                Button("Choose Android store file", systemImage: "square.and.arrow.down") { chooseFile = true }
                    .disabled(busy || library.loadError != nil)
                if busy { ProgressView("Reading…") }
                if let message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Import BitChord’s playlist, preferences or listening files, or browse an Android MediaStore audio database. Transfer audio files separately.")
            }
            if !library.androidMedia.isEmpty {
                NavigationLink("Android media archive") {
                    AndroidMediaArchive(entries: library.androidMedia)
                }
            }
            if !library.androidPlaylists.isEmpty {
                Section("Imported playlists") {
                    ForEach(library.androidPlaylists) { playlist in
                        NavigationLink(playlist.title) {
                            ImportedAndroidPlaylist(playlist: playlist, stopLocalPlayer: player.stop)
                        }
                    }
                }
            }
        }
        .navigationTitle("Android store files")
        .fileImporter(isPresented: $chooseFile,
                      allowedContentTypes: [.xml, .json, UTType(filenameExtension: "db"),
                                            UTType(filenameExtension: "sqlite"),
                                            UTType(filenameExtension: "sqlite3")].compactMap { $0 }) { result in
            busy = true
            message = nil
            Task {
                defer { busy = false }
                do {
                    let file = try result.get()
                    incoming = try await Task.detached(priority: .userInitiated) { try AndroidStoreImport.read(file) }.value
                    confirm = true
                } catch { message = error.localizedDescription }
            }
        }
        .confirmationDialog("Import Android data?", isPresented: $confirm, presenting: incoming) { data in
            Button("Import") {
                do {
                    if let playlists = data.playlists { try library.saveAndroidPlaylists(playlists) }
                    if let month = data.month {
                        try library.saveAndroidHistory(library.androidHistory.filter { $0.id != month.id } + [month])
                    }
                    if let media = data.mediaEntries { try library.saveAndroidMedia(media) }
                    if let crossfade = data.crossfade { player.setCrossfade(crossfade) }
                    if let automix = data.automix { player.setAutomix(automix) }
                    message = "Android data imported."
                } catch { message = error.localizedDescription }
                incoming = nil
            }
            Button("Cancel", role: .cancel) { incoming = nil }
        } message: { _ in
            Text("Importing updates matching playlist and listening records. A MediaStore import replaces the previous media archive.")
        }
    }
}

private struct AndroidMediaArchive: View {
    let entries: [AndroidMediaEntry]
    @State private var query = ""

    var body: some View {
        List(query.isEmpty ? entries : entries.filter {
            $0.title.localizedStandardContains(query) || $0.filename.localizedStandardContains(query)
                || ($0.artist?.localizedStandardContains(query) ?? false)
        }) { entry in
            VStack(alignment: .leading) {
                Text(entry.title)
                let details = [entry.artist, entry.album].compactMap { $0 }.joined(separator: " · ")
                if !details.isEmpty { Text(details).foregroundStyle(.secondary) }
                Text(entry.filename).font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Android media archive")
        .searchable(text: $query, prompt: "Title, artist, or filename")
    }
}

private struct ImportedAndroidPlaylist: View {
    let playlist: AndroidStoreImport.Playlist
    let stopLocalPlayer: () -> Void
    @AppStorage("youtubeTermsAccepted") private var termsAccepted = false
    @State private var selected: YouTubeVideo?

    var body: some View {
        List {
            ForEach(playlist.songs.indices, id: \.self) { index in
                let song = playlist.songs[index]
                if let video = song.video {
                    if termsAccepted {
                        Button(video.title) { selected = video }
                    } else {
                        Link(video.title, destination: video.watchURL)
                    }
                } else {
                    Text(song.title ?? "Unavailable track").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(playlist.title)
        .sheet(item: $selected) { video in YouTubePlayerView(video: video).onAppear(perform: stopLocalPlayer) }
    }
}
