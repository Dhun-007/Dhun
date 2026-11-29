import Foundation
import SQLite3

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
