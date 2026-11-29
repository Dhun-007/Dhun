import Foundation
import SQLite3
import AVFoundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

let enhanced = """
[ar: Test Artist]
[offset:250]
[00:01.00]<00:01.00>First <00:01.50>word
[00:02.50][00:04.00]Repeated
[00:06.00]
"""
let lyrics = SongLyrics(text: enhanced)!
require(lyrics.lines.map(\.text) == ["First word", "Repeated", "Repeated", ""], "Unexpected enhanced LRC text")
require(lyrics.activeLine(at: 1.24) == nil, "A lyric appeared before its timestamp")
require(lyrics.activeLine(at: 1.25) == 0, "Offset did not apply to the first line")
require(lyrics.lines[0].words.last?.start == 1.75, "Offset did not apply to word timing")
require(lyrics.activeLine(at: 4.3) == 2, "Repeated timestamp was lost")
require(lyrics.activeLine(at: 6.25) == 3, "Instrumental break did not clear the active lyric")
require(SongLyrics(text: "[ar:metadata]") == nil, "A metadata-only file became lyrics")
require(SongLyrics(text: "Unstamped words")?.isTimed == false, "Plain text acquired timing")
let clipPlan = LyricClipPlan(lyrics: lyrics, selected: [0, 1], duration: 8)!
require(clipPlan.start == 1.25 && clipPlan.length == 3.5, "Lyric video did not use the matching audio range")
require(clipPlan.caption(at: 0) == "First word" && clipPlan.caption(at: 1.5) == "Repeated",
        "Lyric video captions did not follow lyric timestamps")
require(LyricClipPlan(lyrics: lyrics, selected: [1], duration: 2) == nil,
        "Lyric video accepted a timestamp beyond the end of the recording")

var pulse = Array(repeating: 0.0, count: 20 * 200)
for index in stride(from: 23, to: pulse.count, by: 100) {
    pulse[index] = 1
}
let grid = BeatAnalysis.estimate(from: pulse, envelopeRate: 200, start: 3)!
require(abs(grid.period - 0.5) < 0.015, "Beat analysis did not recognize 120 BPM")
require(abs(grid.phase - 3.115) < 0.015, "Beat analysis did not recognize the phase")
require(BeatAnalysis.estimate(from: Array(repeating: 0, count: 4000),
                              envelopeRate: 200, start: 0) == nil, "Silence was treated as a beat grid")

let id = "dQw4w9WgXcQ"
require(YouTubeVideo.id(from: "https://music.youtube.com/watch?v=\(id)&list=playlist") == id,
        "Valid YouTube Music URL was rejected")
require(YouTubeVideo.id(from: "https://youtu.be/\(id)") == id, "Valid short link was rejected")
require(YouTubeVideo.id(from: "https://youtu.be.example.org/\(id)") == nil,
        "An unrelated domain was treated as YouTube")

let roomJSON = """
{"type":"state","playback":{"seq":10,"track":{"videoId":"\(id)","title":"Room track","artist":"Artist","durationMs":40000},"isPlaying":true,"positionMs":37000,"anchorMs":2000},"serverMs":1200}
"""
let frame = try JSONDecoder().decode(RoomFrame.self, from: Data(roomJSON.utf8))
require(frame.playback?.position(at: 1500) == 37, "A future room anchor advanced early")
require(frame.playback?.position(at: 3000) == 38, "The room position did not advance")
require(frame.playback?.position(at: 9000) == 40, "The room position exceeded the track duration")
require(frame.playback?.track?.video?.id == id, "The room video did not decode")
let control = RoomControl(action: "setTrack", positionMs: 0,
                          track: frame.playback?.track, isPlaying: false)
let encodedControl = try JSONSerialization.jsonObject(with: JSONEncoder().encode(control)) as? [String: Any]
require(encodedControl?["type"] as? String == "control", "Missing room control frame type")

let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord-\(UUID()).db")
defer { try? FileManager.default.removeItem(at: databaseURL) }
var fixture: OpaquePointer?
require(sqlite3_open(databaseURL.path, &fixture) == SQLITE_OK, "Could not create MediaStore fixture")
let fixtureSQL = """
CREATE TABLE files(_id INTEGER PRIMARY KEY, _data TEXT, title TEXT, artist TEXT, album TEXT, media_type INTEGER);
INSERT INTO files VALUES(1, '/storage/Music/Test.mp3', 'Test', 'Artist', 'Album', 2);
INSERT INTO files VALUES(2, '/storage/Music/Unknown.mp3', NULL, '<unknown>', NULL, 2);
INSERT INTO files VALUES(3, '/storage/DCIM/Picture.jpg', 'Photo', NULL, NULL, 1);
"""
require(sqlite3_exec(fixture, fixtureSQL, nil, nil, nil) == SQLITE_OK, "Could not populate MediaStore fixture")
require(sqlite3_close(fixture) == SQLITE_OK, "Could not close MediaStore fixture")
let originalData = try Data(contentsOf: databaseURL)
let archive = try AndroidMediaStore.read(databaseURL)
require(archive.count == 2 && archive.first?.filename == "Test.mp3", "MediaStore import did not select audio rows")
require(archive.last?.title == "Unknown.mp3" && archive.last?.artist == nil, "MediaStore metadata fallback failed")
let unchangedData = try Data(contentsOf: databaseURL)
require(originalData == unchangedData, "MediaStore input was modified")

print("Lyrics, beat analysis, YouTube URLs, room timing, and MediaStore tests passed.")

require(PlaybackRules.adjacentIndex(from: 2, offset: 1, count: 3, wraps: true) == 0,
        "Repeat-all did not wrap to the first song")
require(PlaybackRules.adjacentIndex(from: 0, offset: 1, count: 1, wraps: true) == nil,
        "A single-track queue tried to crossfade into itself")
require(PlaybackRules.fadeGain(remaining: 15, fadeEnabled: true) == 0.5,
        "Sleep timer did not reduce gain over 30 seconds")
require(PlaybackRules.speed(.nan) == 1 && PlaybackRules.speed(8) == 2, "Playback speed bounds failed")
require(StreamQuality.audioURL(" https://example.org/music.m3u8 ")?.path == "/music.m3u8",
        "Valid streaming link did not parse")
require(StreamQuality.audioURL("http://example.org/file.mp3") == nil &&
        StreamQuality.audioURL("https://user:password@example.org/file.mp3") == nil,
        "Streaming accepted an unsupported or credential-bearing URL")
require(PlaybackRules.nextSilence(after: 1.1, in: [1..<2, 5..<6]) == 2, "Silence lookup failed")
require(PlaybackRules.nextSilence(after: 2, in: [1..<2, 5..<6]) == nil, "Silence lookup skipped audible music")

let waveURL = FileManager.default.temporaryDirectory.appendingPathComponent("Dhun-\(UUID()).wav")
defer { try? FileManager.default.removeItem(at: waveURL) }
do {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8_000,
                                  AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
    let wave = try AVAudioFile(forWriting: waveURL, settings: settings)
    let pcm = AVAudioPCMBuffer(pcmFormat: wave.processingFormat, frameCapacity: 32_000)!
    pcm.frameLength = pcm.frameCapacity
    let samples = pcm.floatChannelData![0]
    for frame in 0..<Int(pcm.frameLength) {
        samples[frame] = (8_000..<24_000).contains(frame) ? 0 : 0.15
    }
    try wave.write(from: pcm)
}
let silence = SilenceAnalysis.ranges(in: waveURL)
require(silence.count == 1 && silence.first?.contains(2) == true,
        "Local PCM analysis did not find the silent section")
require(silence.first?.contains(3.1) == false, "Local PCM analysis would skip audible music")
print("Playback queue, speed, sleep fade, and silence tests passed.")

try MainActor.assumeIsolated {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Replay-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstID = UUID()
    let secondID = UUID()
    let first = ListeningReplay(storageURL: directory.appendingPathComponent("first.json"), installationID: firstID)
    let secondURL = directory.appendingPathComponent("second.json")
    let second = ListeningReplay(storageURL: secondURL, installationID: secondID)
    let date = Date()
    let year = Calendar.current.component(.year, from: date)
    let track = Track(id: UUID(), fileName: "a.wav", title: "Song", artist: "Artist", album: "Album")
    let copy = Track(id: UUID(), fileName: "b.wav", title: "Song", artist: "Artist", album: "Album")
    first.add(track: track, played: 1, content: 1, at: 0, countedPlay: true, date: date)
    second.add(track: copy, played: 1, content: 1, at: 0, countedPlay: true, date: date)
    let backup = try first.exportBackup()
    let merged = try second.importBackup(backup)
    let duplicate = try second.importBackup(backup)
    let ownBackup = try first.importBackup(backup)
    require(merged && !duplicate && !ownBackup, "Replay import did not detect repeated histories")
    let reopened = ListeningReplay(storageURL: secondURL, installationID: secondID)
    let combined = reopened.summary(for: year)
    require(combined.tracks.count == 1 && combined.plays == 2 && combined.seconds == 2,
            "Replay did not combine the same song across installations")
    do {
        _ = try reopened.importBackup(Data("{\"version\":999}".utf8))
        require(false, "Replay accepted an invalid backup")
    } catch ListeningReplay.BackupError.invalid {}
    print("Replay backup, duplicate detection, and persistence tests passed.")
}

let clipTrack = Track(id: UUID(), fileName: waveURL.lastPathComponent, title: "Test song", artist: "Artist", album: nil)
let clipURL = try await LyricClip.create(for: clipTrack, source: waveURL, plan: clipPlan)
defer { try? FileManager.default.removeItem(at: clipURL) }
let exportedClip = AVURLAsset(url: clipURL)
let clipAudio = try await exportedClip.loadTracks(withMediaType: .audio)
let clipVideo = try await exportedClip.loadTracks(withMediaType: .video)
let clipDuration = try await exportedClip.load(.duration).seconds
require(clipAudio.count == 1 && clipVideo.count == 1 && (2.5...2.9).contains(clipDuration),
        "Lyric clip export did not contain timed captions and the matching audio")
print("Synchronized lyric video export passed.")

final class AddOnFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "addon.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = components.queryItems ?? []
        let body: String
        switch components.percentEncodedPath {
        case "/music/manifest.json":
            body = #"{"name":"Test catalog","resources":["search","stream"],"settings":[{"key":"quality","default":"high","options":[{"value":"high"},{"value":"lossless","label":"Lossless"}]}]}"#
        case "/music/search" where query.contains(URLQueryItem(name: "q", value: "music & more"))
            && query.contains(URLQueryItem(name: "quality", value: "lossless")):
            body = #"{"tracks":[{"id":"track:1","title":"Test track","artist":"Test artist","albumArtworkURL":"https://covers.example/test.jpg","canvasURL":"https://covers.example/loop.mp4"}]}"#
        case "/music/stream/track:1" where query.contains(URLQueryItem(name: "quality", value: "lossless")):
            body = #"{"url":"https://media.example/track.m3u8","manifest":"hls","encrypted":false}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

let fixtureConfig = URLSessionConfiguration.ephemeral
fixtureConfig.protocolClasses = [AddOnFixture.self]
let fixtureSession = URLSession(configuration: fixtureConfig)
defer { fixtureSession.invalidateAndCancel() }
let source = BitChordSource("https://addon.example/music/manifest.json", transport: fixtureSession)!
let sourceManifest = try await source.connect()
require(sourceManifest.qualities.map(\.id) == ["high", "lossless"], "Provider quality tiers were lost")
let sourceSongs = try await source.search("music & more", manifest: sourceManifest, quality: "lossless")
require(sourceSongs.count == 1 && sourceSongs.first?.artwork?.host == "covers.example"
        && sourceSongs.first?.canvas?.lastPathComponent == "loop.mp4",
        "BitChord add-on search did not expose the provider's artwork")
let sourceStream = try await source.stream(sourceSongs[0], manifest: sourceManifest, quality: "lossless")
require(sourceStream.absoluteString == "https://media.example/track.m3u8",
        "BitChord add-on failed to resolve the requested stream")
do {
    _ = try await source.stream(sourceSongs[0], manifest: sourceManifest, quality: "lossless", forDownload: true)
    require(false, "The file download queue accepted an HLS manifest")
} catch BitChordSource.SourceError.downloadUnsupported {}
let playbackOnly = try JSONDecoder().decode(BitChordSource.Manifest.self,
                                            from: Data(#"{"allowDownloads":false}"#.utf8))
do {
    _ = try await source.stream(sourceSongs[0], manifest: playbackOnly, forDownload: true)
    require(false, "The add-on download opt-out was ignored")
} catch BitChordSource.SourceError.downloadDenied {}
print("BitChord add-on manifest, search, artwork and stream protocol tests passed.")

let bassBand = EqualizerBand(hertz: 120, sampleRate: 48_000, gain: 6)
var bassHistory = EqualizerBand.History()
var peak: Float = 0
for index in 0..<4_800 {
    let sample = Float(0.25 * sin(2 * Double.pi * 120 * Double(index) / 48_000))
    let result = bassBand.apply(sample, history: &bassHistory)
    if index >= 2_400 { peak = max(peak, abs(result)) }
}
require((0.48...0.52).contains(peak), "Bass boost did not apply the configured 6 dB gain")
let audioMix = await LocalEqualizer.mix(for: AVURLAsset(url: waveURL), settings: .init(enabled: true, bass: 5))
require(audioMix?.inputParameters.first?.audioTapProcessor != nil, "The local equalizer did not create an audio tap")
print("Equalizer response and local audio tap tests passed.")
