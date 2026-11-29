import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AndroidBackup: Decodable, Sendable {
    struct Preference: Decodable, Sendable {
        let type: String
        let value: String?
    }

    struct Month: Codable, Identifiable, Sendable {
        struct Track: Codable, Identifiable, Sendable {
            let id: String
            let title: String?
            let artist: String?
            let ms: Int64?
            let plays: Int?
        }

        let month: String
        let tracks: [Track]?
        var id: String { month }
    }

    let app: String
    let version: Int
    let settings: [String: Preference]?
    let listening: [Month]?

    var crossfade: Int? {
        guard let value = settings?["crossfade_seconds"], value.type == "int",
              let raw = value.value, let number = Int(raw), (0...12).contains(number) else { return nil }
        return number
    }

    static func read(_ url: URL) throws -> AndroidBackup {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        let limit = 30 * 1024 * 1024
        let data = try stream.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw BackupError.tooLarge }
        guard let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.app == "bitchord" else { throw BackupError.invalid }
        guard backup.version == 1 else { throw BackupError.version }
        var seen: Set<String> = []
        for month in backup.listening ?? [] {
            guard month.month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
                  seen.insert(month.id).inserted else { throw BackupError.invalid }
        }
        return backup
    }

    private enum BackupError: LocalizedError {
        case tooLarge, invalid, version

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "The Android backup exceeds 30 MB."
            case .invalid: return "Choose a JSON backup exported by BitChord for Android."
            case .version: return "This BitChord backup version is unsupported."
            }
        }
    }
}

struct AndroidBackupView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    @State private var showPicker = false
    @State private var showConfirmation = false
    @State private var pending: AndroidBackup?
    @State private var status: String?
    @State private var reading = false

    var body: some View {
        List {
            Section {
                Button("Choose Android backup", systemImage: "square.and.arrow.down") { showPicker = true }
                    .disabled(reading || library.loadError != nil)
                if reading { ProgressView("Reading backup…") }
                if let status { Text(status).foregroundStyle(.secondary) }
            } footer: {
                Text("Export a JSON backup in BitChord for Android. This imports its listening archive and crossfade setting. Transfer your audio files separately using Import audio.")
            }

            if !library.androidHistory.isEmpty {
                Section("Listening archive") {
                    ForEach(library.androidHistory) { month in
                        NavigationLink {
                            List {
                                ForEach(Array((month.tracks ?? []).enumerated()), id: \.offset) { _, track in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(track.title ?? track.id)
                                        if let artist = track.artist, !artist.isEmpty {
                                            Text(artist).font(.subheadline).foregroundStyle(.secondary)
                                        }
                                        Text("\(max(0, track.plays ?? 0)) plays").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .navigationTitle(month.month)
                        } label: {
                            Text(month.month)
                        }
                    }
                }
            }
        }
        .navigationTitle("Android backup")
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.json]) { result in
            reading = true
            status = nil
            Task {
                defer { reading = false }
                do {
                    let url = try result.get()
                    pending = try await Task.detached(priority: .userInitiated) { try AndroidBackup.read(url) }.value
                    showConfirmation = true
                } catch {
                    status = error.localizedDescription
                }
            }
        }
        .confirmationDialog("Import this Android backup?", isPresented: $showConfirmation,
                            titleVisibility: .visible, presenting: pending) { pending in
            Button("Import backup") {
                do {
                    try library.saveAndroidHistory(pending.listening ?? [])
                    if let crossfade = pending.crossfade { player.setCrossfade(crossfade) }
                    status = "Android backup imported."
                } catch {
                    status = error.localizedDescription
                }
                self.pending = nil
            }
            Button("Cancel", role: .cancel) { self.pending = nil }
        } message: { _ in
            Text("This replaces the previous Android listening archive in BitChord.")
        }
    }
}
