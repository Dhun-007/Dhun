import Foundation

struct Track: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let fileName: String
    let title: String
    let artist: String?
    let album: String?
    var titleFromMetadata: Bool? = nil

    var subtitle: String {
        [artist, album].compactMap { $0 }.joined(separator: " · ")
    }
}
