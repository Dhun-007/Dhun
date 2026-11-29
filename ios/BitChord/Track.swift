import Foundation

struct CatalogTrackMetadata: Codable, Sendable {
    let title: String
    let artist: String?
    let album: String?
}

struct Track: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let fileName: String
    let title: String
    let artist: String?
    let album: String?
    var titleFromMetadata: Bool? = nil
    var trackNumber: Int? = nil
    var discNumber: Int? = nil
    var albumArtist: String? = nil

    var subtitle: String {
        [artist, album].compactMap { $0 }.joined(separator: " · ")
    }
}
