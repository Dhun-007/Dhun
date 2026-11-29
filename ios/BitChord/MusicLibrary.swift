import AVFoundation
import Combine
import Foundation

@MainActor
final class MusicLibrary: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var loadError: String?
    @Published private(set) var androidHistory: [AndroidBackup.Month] = []
    @Published private(set) var androidPlaylists: [AndroidStoreImport.Playlist] = []
    @Published private(set) var androidMedia: [AndroidMediaEntry] = []
    @Published private(set) var collections = DhunCollectionIndex()

    private let files = FileManager.default
    private var unreadableCollections = false
    private var directory: URL?
    private var indexURL: URL? { directory?.appendingPathComponent("library.json") }
    private var collectionURL: URL? { directory?.appendingPathComponent("collections.json") }
    private var androidHistoryURL: URL? { directory?.appendingPathComponent("android-history.json") }
    private var androidPlaylistsURL: URL? { directory?.appendingPathComponent("android-playlists.json") }
    private var androidMediaURL: URL? { directory?.appendingPathComponent("android-media.json") }

    init() {
        do {
            let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("BitChord", isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            if let indexURL, files.fileExists(atPath: indexURL.path) {
                tracks = try JSONDecoder().decode([Track].self, from: Data(contentsOf: indexURL))
            }
            if let collectionURL, files.fileExists(atPath: collectionURL.path) {
                do {
                    collections = try JSONDecoder().decode(DhunCollectionIndex.self, from: Data(contentsOf: collectionURL))
                } catch {
                    unreadableCollections = true
                }
            }
            if let androidHistoryURL, let data = try? Data(contentsOf: androidHistoryURL),
               let history = try? JSONDecoder().decode([AndroidBackup.Month].self, from: data) {
                androidHistory = history
            }
            if let androidPlaylistsURL, let data = try? Data(contentsOf: androidPlaylistsURL),
               let playlists = try? JSONDecoder().decode([AndroidStoreImport.Playlist].self, from: data) {
                androidPlaylists = playlists
            }
            if let androidMediaURL, let data = try? Data(contentsOf: androidMediaURL),
               let media = try? JSONDecoder().decode([AndroidMediaEntry].self, from: data) {
                androidMedia = media
            }
        } catch {
            loadError = "The music library could not be opened. " + error.localizedDescription
        }
    }

    func file(for track: Track) -> URL? {
        directory?.appendingPathComponent(track.fileName)
    }

    func canvas(for track: Track) -> URL? {
        guard let url = canvasPath(for: track), files.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func saveCanvas(from source: URL, for track: Track) async throws {
        guard let directory, let destination = canvasPath(for: track), loadError == nil,
              tracks.contains(where: { $0.id == track.id }) else { throw LibraryError.unavailable }
        let staged = directory.appendingPathComponent("\(UUID()).mp4")
        defer { try? files.removeItem(at: staged) }
        try await Self.copySelectedFile(from: source, to: staged)
        let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...40_000_000).contains(size) else { throw LibraryError.invalidCanvas }
        let asset = AVURLAsset(url: staged)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, (0.5...30).contains(duration),
              try await asset.load(.isPlayable),
              !(try await asset.loadTracks(withMediaType: .video)).isEmpty
        else { throw LibraryError.invalidCanvas }
        guard tracks.contains(where: { $0.id == track.id }) else { throw LibraryError.unavailable }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staged)
        } else {
            try files.moveItem(at: staged, to: destination)
        }
    }

    func removeCanvas(for track: Track) throws {
        if let url = canvas(for: track) { try files.removeItem(at: url) }
    }

    private func canvasPath(for track: Track) -> URL? {
        directory?.appendingPathComponent("\(track.id.uuidString)-canvas.mp4")
    }

    func isFavorite(_ track: Track) -> Bool { collections.favorites.contains(track.id) }

    func toggleFavorite(_ track: Track) throws {
        var updated = collections
        if !updated.favorites.insert(track.id).inserted { updated.favorites.remove(track.id) }
        try saveCollections(updated)
    }

    func createPlaylist(named name: String) throws {
        var updated = collections
        updated.playlists.append(DhunPlaylist(id: UUID(), title: try playlistTitle(name)))
        try saveCollections(updated)
    }

    func renamePlaylist(_ id: UUID, to name: String) throws {
        guard let index = collections.playlists.firstIndex(where: { $0.id == id }) else { return }
        var updated = collections
        updated.playlists[index].title = try playlistTitle(name)
        try saveCollections(updated)
    }

    func deletePlaylist(_ id: UUID) throws {
        var updated = collections
        updated.playlists.removeAll { $0.id == id }
        try saveCollections(updated)
    }

    func setPlaylistTracks(_ ids: [UUID], for id: UUID) throws {
        guard let index = collections.playlists.firstIndex(where: { $0.id == id }) else { return }
        var updated = collections
        let available = Set(tracks.map(\.id))
        var seen: Set<UUID> = []
        updated.playlists[index].tracks = ids.filter { available.contains($0) && seen.insert($0).inserted }
        try saveCollections(updated)
    }

    func addToPlaylist(_ ids: [UUID], id: UUID) throws {
        guard let playlist = collections.playlists.first(where: { $0.id == id }) else { return }
        try setPlaylistTracks(playlist.tracks + ids, for: id)
    }

    private func saveCollections(_ updated: DhunCollectionIndex) throws {
        guard let collectionURL, loadError == nil else { throw LibraryError.unavailable }
        guard !unreadableCollections else { throw LibraryError.collectionUnavailable }
        try JSONEncoder().encode(updated).write(to: collectionURL, options: .atomic)
        collections = updated
    }

    private func playlistTitle(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LibraryError.emptyPlaylistName }
        return String(name.prefix(100))
    }

    func saveAndroidHistory(_ history: [AndroidBackup.Month]) throws {
        guard let androidHistoryURL, loadError == nil else { throw LibraryError.unavailable }
        let ordered = history.sorted { $0.month > $1.month }
        try JSONEncoder().encode(ordered).write(to: androidHistoryURL, options: .atomic)
        androidHistory = ordered
    }

    func saveAndroidPlaylists(_ incoming: [AndroidStoreImport.Playlist]) throws {
        guard let androidPlaylistsURL, loadError == nil else { throw LibraryError.unavailable }
        let ids = Set(incoming.map(\.id))
        let updated = incoming + androidPlaylists.filter { !ids.contains($0.id) }
        try JSONEncoder().encode(updated).write(to: androidPlaylistsURL, options: .atomic)
        androidPlaylists = updated
    }

    func saveAndroidMedia(_ entries: [AndroidMediaEntry]) throws {
        guard let androidMediaURL, loadError == nil else { throw LibraryError.unavailable }
        try JSONEncoder().encode(entries).write(to: androidMediaURL, options: .atomic)
        androidMedia = entries
    }

    func importTrack(from source: URL, originalName: String? = nil, existingID: UUID? = nil,
                     catalogMetadata: CatalogTrackMetadata? = nil) async throws {
        guard let directory, loadError == nil else { throw LibraryError.unavailable }
        let id = existingID ?? UUID()
        if existingID != nil, let existing = tracks.first(where: { $0.id == id }),
           let url = file(for: existing), files.fileExists(atPath: url.path) { return }
        let displayURL = originalName.map { URL(fileURLWithPath: $0) } ?? source
        let ext = displayURL.pathExtension.lowercased()
        let fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let destination = directory.appendingPathComponent(fileName)
        do {
            if existingID != nil, files.fileExists(atPath: destination.path) {
                try files.removeItem(at: destination)
            }
            try await Self.copySelectedFile(from: source, to: destination)
            let asset = AVURLAsset(url: destination)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            let playable = try await asset.load(.isPlayable)
            guard playable, !audio.isEmpty, video.isEmpty else { throw LibraryError.unsupported }
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            let title = await Self.text(.commonIdentifierTitle, from: metadata) ?? catalogMetadata?.title
            let artist = await Self.text(.commonIdentifierArtist, from: metadata) ?? catalogMetadata?.artist
            let album = await Self.text(.commonIdentifierAlbumName, from: metadata) ?? catalogMetadata?.album
            let fallback = displayURL.deletingPathExtension().lastPathComponent
            let rawMetadata = (try? await asset.load(.metadata)) ?? []
            let albumArtist = await Self.metadataText(rawMetadata, suffixes: ["/TPE2", "/aART"])
            let trackNumber = await Self.ordinal(rawMetadata, suffixes: ["/TRCK", "/TRK", "/trkn"])
            let discNumber = await Self.ordinal(rawMetadata, suffixes: ["/TPOS", "/TPA", "/disk"])
            let track = Track(id: id, fileName: fileName, title: title ?? fallback,
                              artist: artist, album: album, titleFromMetadata: title != nil,
                              trackNumber: trackNumber, discNumber: discNumber, albumArtist: albumArtist)
            try Task.checkCancellation()
            try save(tracks.filter { $0.id != id } + [track])
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    private static func ordinal(_ metadata: [AVMetadataItem], suffixes: [String]) async -> Int? {
        for item in metadata {
            guard let identifier = item.identifier?.rawValue,
                  suffixes.contains(where: { identifier.hasSuffix($0) }) else { continue }
            if let value = try? await item.load(.stringValue),
               let first = value.split(separator: "/").first,
               let number = Int(first.trimmingCharacters(in: .whitespaces)), number > 0 {
                return number
            }
            if let value = try? await item.load(.dataValue), value.count == 6 || value.count == 8 {
                let bytes = Array(value)
                let number = (Int(bytes[2]) << 8) | Int(bytes[3])
                if number > 0 { return number }
            }
        }
        return nil
    }

    private static func metadataText(_ metadata: [AVMetadataItem], suffixes: [String]) async -> String? {
        for item in metadata {
            if let identifier = item.identifier?.rawValue, suffixes.contains(where: { identifier.hasSuffix($0) }),
               let raw = try? await item.load(.stringValue) {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    func remove(_ track: Track) throws {
        try save(tracks.filter { $0.id != track.id })
        if let url = file(for: track), files.fileExists(atPath: url.path) {
            try files.removeItem(at: url)
            try? files.removeItem(at: SongLyrics.sidecar(for: url))
        }
        try? removeCanvas(for: track)
    }

    private func save(_ updated: [Track]) throws {
        guard let indexURL, loadError == nil else { throw LibraryError.unavailable }
        try JSONEncoder().encode(updated).write(to: indexURL, options: .atomic)
        tracks = updated
    }

    private nonisolated static func copySelectedFile(from source: URL, to destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let hasAccess = source.startAccessingSecurityScopedResource()
            defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [],
                                           error: &coordinationError) { readableURL in
                do {
                    try FileManager.default.copyItem(at: readableURL, to: destination)
                } catch {
                    copyError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
        }.value
    }

    private static func text(_ identifier: AVMetadataIdentifier, from metadata: [AVMetadataItem]) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
              let value = try? await item.load(.stringValue),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    enum LibraryError: LocalizedError, Equatable {
        case unavailable
        case unsupported
        case emptyPlaylistName
        case collectionUnavailable
        case invalidCanvas

        var errorDescription: String? {
            switch self {
            case .unavailable: return "The music library is unavailable."
            case .unsupported: return "This file is not playable audio."
            case .emptyPlaylistName: return "Enter a playlist name."
            case .collectionUnavailable: return "The saved collections could not be read."
            case .invalidCanvas: return "Choose a playable MP4 between half a second and 30 seconds, up to 40 MB."
            }
        }
    }
}
