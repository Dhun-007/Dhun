import Foundation
import Combine

struct ReplayTrack: Codable, Identifiable {
    let id: UUID
    var title: String
    var artist: String?
    var album: String?
    var seconds = 0.0
    var plays = 0
}

struct ReplayMonth: Codable {
    var tracks: [UUID: ReplayTrack] = [:]
}

struct ReplayYear {
    let tracks: [ReplayTrack]
    var seconds: Double { tracks.reduce(0) { $0 + $1.seconds } }
    var plays: Int { tracks.reduce(0) { $0 + $1.plays } }
    var artists: [(name: String, seconds: Double)] {
        ranked(by: { $0.artist })
    }
    var albums: [(name: String, seconds: Double)] {
        ranked(by: { track in
            guard let album = track.album, !album.isEmpty else { return nil }
            return [album, track.artist].compactMap { $0 }.joined(separator: " · ")
        })
    }

    private func ranked(by key: (ReplayTrack) -> String?) -> [(name: String, seconds: Double)] {
        var totals: [String: Double] = [:]
        for track in tracks {
            if let name = key(track), !name.isEmpty { totals[name, default: 0] += track.seconds }
        }
        return totals.map { (name: $0.key, seconds: $0.value) }
            .sorted { $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds }
    }
}

@MainActor
final class ListeningReplay: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var status: String?

    private struct Store: Codable {
        var months: [String: ReplayMonth] = [:]
        var sections: [UUID: [Int: Double]] = [:]
    }

    private var data = Store()
    private var dirty = false
    private var secondsSinceSave = 0.0
    private let url: URL?
    private let dateFormat = DateFormatter()

    init() {
        dateFormat.calendar = Calendar(identifier: .gregorian)
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.dateFormat = "yyyy-MM"
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        url = support?.appendingPathComponent("BitChord", isDirectory: true).appendingPathComponent("replay.json")
        if let url, FileManager.default.fileExists(atPath: url.path) {
            do {
                data = try JSONDecoder().decode(Store.self, from: Data(contentsOf: url))
            } catch {
                status = "Replay history could not be read."
            }
        }
    }

    var years: [Int] {
        Set(data.months.keys.compactMap { Int($0.prefix(4)) }).sorted(by: >)
    }

    func summary(for year: Int) -> ReplayYear {
        var merged: [UUID: ReplayTrack] = [:]
        let months = data.months.keys.filter { $0.hasPrefix("\(year)-") }.sorted()
        for month in months {
            for track in data.months[month]?.tracks.values ?? [:].values {
                if let previous = merged[track.id] {
                    var updated = track
                    updated.seconds += previous.seconds
                    updated.plays += previous.plays
                    merged[track.id] = updated
                } else {
                    merged[track.id] = track
                }
            }
        }
        return ReplayYear(tracks: merged.values.sorted {
            $0.seconds == $1.seconds ? $0.title < $1.title : $0.seconds > $1.seconds
        })
    }

    func add(track: Track, played seconds: Double, content: Double, at position: Double,
             countedPlay: Bool, date: Date = Date()) {
        guard seconds.isFinite, seconds >= 0, seconds <= 2, position.isFinite,
              (0...86_400).contains(position), seconds > 0 || countedPlay,
              status != "Replay history could not be read." else { return }
        let month = dateFormat.string(from: date)
        var entry = data.months[month]?.tracks[track.id]
            ?? ReplayTrack(id: track.id, title: track.title, artist: track.artist, album: track.album)
        entry.title = track.title
        entry.artist = track.artist
        entry.album = track.album
        entry.seconds += seconds
        if countedPlay { entry.plays += 1 }
        data.months[month, default: ReplayMonth()].tracks[track.id] = entry
        if content.isFinite, content > 0, content <= 2 {
            data.sections[track.id, default: [:]][Int(position) / 15, default: 0] += content
        }
        dirty = true
        secondsSinceSave += seconds
        if countedPlay || secondsSinceSave >= 12 { flush() }
    }

    func bestPart(for track: Track) -> TimeInterval? {
        guard let sections = data.sections[track.id], let top = sections.max(by: {
            $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
        }), top.value >= 24 else { return nil }
        return TimeInterval(top.key * 15)
    }

    func flush() {
        guard dirty, let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(data).write(to: url, options: .atomic)
            dirty = false
            secondsSinceSave = 0
            status = nil
            revision += 1
        } catch {
            status = "Replay could not save your latest listening activity."
            secondsSinceSave = 0
        }
    }
}
