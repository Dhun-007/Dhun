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

    private let files = FileManager.default
    private var directory: URL?
    private var indexURL: URL? { directory?.appendingPathComponent("library.json") }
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

    func importTrack(from source: URL, originalName: String? = nil) async throws {
        guard let directory, loadError == nil else { throw LibraryError.unavailable }
        let id = UUID()
        let displayURL = originalName.map { URL(fileURLWithPath: $0) } ?? source
        let ext = displayURL.pathExtension.lowercased()
        let fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let destination = directory.appendingPathComponent(fileName)
        do {
            try await Self.copySelectedFile(from: source, to: destination)
            let asset = AVURLAsset(url: destination)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            let playable = try await asset.load(.isPlayable)
            guard playable, !audio.isEmpty, video.isEmpty else { throw LibraryError.unsupported }
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            let title = await Self.text(.commonIdentifierTitle, from: metadata)
            let artist = await Self.text(.commonIdentifierArtist, from: metadata)
            let album = await Self.text(.commonIdentifierAlbumName, from: metadata)
            let fallback = displayURL.deletingPathExtension().lastPathComponent
            let track = Track(id: id, fileName: fileName, title: title ?? fallback,
                              artist: artist, album: album, titleFromMetadata: title != nil)
            try Task.checkCancellation()
            try save(tracks + [track])
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    func remove(_ track: Track) throws {
        try save(tracks.filter { $0.id != track.id })
        if let url = file(for: track), files.fileExists(atPath: url.path) {
            try files.removeItem(at: url)
            try? files.removeItem(at: SongLyrics.sidecar(for: url))
        }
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

    private enum LibraryError: LocalizedError {
        case unavailable
        case unsupported

        var errorDescription: String? {
            switch self {
            case .unavailable: return "The music library is unavailable."
            case .unsupported: return "This file is not playable audio."
            }
        }
    }
}
