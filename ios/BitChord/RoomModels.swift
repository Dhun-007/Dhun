import Foundation

struct RoomTrack: Codable, Equatable, Sendable, Identifiable {
    let videoId: String
    let title: String
    let artist: String
    let durationMs: Int64?
    var id: String { videoId }

    var video: YouTubeVideo? {
        guard YouTubeVideo.isVideoID(videoId) else { return nil }
        return YouTubeVideo(id: videoId, title: title.isEmpty ? "YouTube video" : title,
                            channel: artist.isEmpty ? nil : artist, thumbnail: nil)
    }
}

struct RoomPlayback: Decodable, Equatable, Sendable {
    let seq: Int64
    let track: RoomTrack?
    let isPlaying: Bool
    let positionMs: Int64
    let anchorMs: Int64

    func position(at serverMilliseconds: Double) -> TimeInterval {
        let extra = isPlaying ? max(0, serverMilliseconds - Double(anchorMs)) : 0
        let seconds = (max(0, Double(positionMs)) + extra) / 1000
        guard let duration = track?.durationMs, duration > 0 else { return seconds }
        return min(seconds, Double(duration) / 1000)
    }
}

struct RoomQueue: Decodable {
    let seq: Int64
    let index: Int
    let items: [RoomTrack]?
}

struct RoomMember: Decodable, Identifiable {
    let memberId: String
    let displayName: String
    let isHost: Bool
    let connected: Bool
    var id: String { memberId }
}

struct RoomSnapshot: Decodable {
    let playback: RoomPlayback
    let queue: RoomQueue?
    let members: [RoomMember]?
    let hostOnlyControl: Bool?
}

struct RoomFrame: Decodable {
    let type: String
    let party: RoomSnapshot?
    let playback: RoomPlayback?
    let queue: RoomQueue?
    let members: [RoomMember]?
    let hostOnlyControl: Bool?
    let reason: String?
    let message: String?
    let clientMs: Int64?
    let serverMs: Int64?
}

struct RoomControl: Encodable {
    let type = "control"
    let action: String
    var positionMs: Int64?
    var track: RoomTrack?
    var tracks: [RoomTrack]?
    var isPlaying: Bool?
    var enabled: Bool?
}
