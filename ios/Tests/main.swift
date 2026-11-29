import Foundation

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

print("Lyrics, beat analysis, and YouTube URL tests passed.")
