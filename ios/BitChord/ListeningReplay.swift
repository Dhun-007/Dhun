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
        var imported: [UUID: Backup]?
    }

    private struct Backup: Codable {
        let version: Int
        let device: UUID
        let exportedAt: Date
        let months: [String: ReplayMonth]
    }

    private struct TrackKey: Hashable {
        let id: UUID?
        let title: String
        let artist: String?
        let album: String?

        init(_ track: ReplayTrack) {
            id = track.artist == nil ? track.id : nil
            title = track.artist == nil ? "" : track.title
            artist = track.artist
            album = track.artist == nil ? nil : track.album
        }
    }

    enum BackupError: LocalizedError {
        case invalid, tooLarge, unavailable, tooManyDevices

        var errorDescription: String? {
            switch self {
            case .invalid: "This file is invalid or uses an unsupported Replay backup format."
            case .tooLarge: "Replay backups must be smaller than 16 MB."
            case .unavailable: "Replay storage is unavailable."
            case .tooManyDevices: "Replay can combine backups from up to 25 other installations."
            }
        }
    }

    static let backupLimit = 16 * 1024 * 1024
    private var data = Store()
    private var dirty = false
    private var secondsSinceSave = 0.0
    private let url: URL?
    private let dateFormat = DateFormatter()
    private let deviceID: UUID

    init(storageURL: URL? = nil, installationID: UUID? = nil) {
        if let installationID {
            deviceID = installationID
        } else {
            let key = "replayBackupInstallation"
            deviceID = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
            UserDefaults.standard.set(deviceID.uuidString, forKey: key)
        }
        dateFormat.calendar = Calendar(identifier: .gregorian)
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.dateFormat = "yyyy-MM"
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        url = storageURL ?? support?.appendingPathComponent("BitChord", isDirectory: true)
            .appendingPathComponent("replay.json")
        if let url, FileManager.default.fileExists(atPath: url.path) {
            do {
                data = try JSONDecoder().decode(Store.self, from: Data(contentsOf: url))
            } catch {
                status = "Replay history could not be read."
            }
        }
    }

    var years: [Int] {
        Set(histories.flatMap { $0.keys.compactMap { Int($0.prefix(4)) } }).sorted(by: >)
    }

    private var histories: [[String: ReplayMonth]] {
        [data.months] + (data.imported ?? [:]).values.map(\.months)
    }

    func summary(for year: Int) -> ReplayYear {
        var merged: [TrackKey: ReplayTrack] = [:]
        for history in histories {
            for month in history.keys.filter({ $0.hasPrefix("\(year)-") }).sorted() {
                for track in history[month]?.tracks.values ?? [:].values {
                    let key = TrackKey(track)
                    var updated = track
                    if let previous = merged[key] {
                        updated.seconds += previous.seconds
                        updated.plays += previous.plays
                    }
                    merged[key] = updated
                }
            }
        }
        return ReplayYear(tracks: merged.values.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.id.uuidString < $1.id.uuidString
        })
    }

    func exportBackup() throws -> Data {
        guard url != nil, status != "Replay history could not be read." else { throw BackupError.unavailable }
        let backup = Backup(version: 1, device: deviceID, exportedAt: Date(), months: data.months)
        let contents = try JSONEncoder().encode(backup)
        guard contents.count <= Self.backupLimit else { throw BackupError.tooLarge }
        return contents
    }

    @discardableResult
    func importBackup(_ contents: Data) throws -> Bool {
        guard let url, status != "Replay history could not be read." else { throw BackupError.unavailable }
        guard contents.count <= Self.backupLimit else { throw BackupError.tooLarge }
        guard let backup = try? JSONDecoder().decode(Backup.self, from: contents), backup.version == 1,
              backup.months.allSatisfy({ month, value in
                  month.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil &&
                  value.tracks.allSatisfy { id, track in
                      id == track.id && (0...2678400).contains(track.seconds) && (0...2678400).contains(track.plays)
                  }
              }) else { throw BackupError.invalid }
        guard backup.device != deviceID else { return false }
        var imports = data.imported ?? [:]
        if let previous = imports[backup.device] {
            guard previous.exportedAt < backup.exportedAt else { return false }
        } else if imports.count >= 25 {
            throw BackupError.tooManyDevices
        }
        imports[backup.device] = backup
        var updated = data
        updated.imported = imports
        try write(updated, to: url)
        data = updated
        didSave()
        return true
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
            try write(data, to: url)
            didSave()
        } catch {
            status = "Replay could not save your latest listening activity."
            secondsSinceSave = 0
        }
    }

    private func write(_ store: Store, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(store).write(to: url, options: .atomic)
    }

    private func didSave() {
        dirty = false
        secondsSinceSave = 0
        status = nil
        revision += 1
    }
}
