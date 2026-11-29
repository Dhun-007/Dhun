import SwiftUI
import UniformTypeIdentifiers

struct ReplayView: View {
    @ObservedObject var replay: ListeningReplay
    @State private var selectedYear = Calendar.current.component(.year, from: Date())
    @State private var backup: ReplayDocument?
    @State private var showExport = false
    @State private var showImport = false
    @State private var showStory = false
    @State private var backupMessage: String?

    var body: some View {
        let years = Array(Set(replay.years + [selectedYear])).sorted(by: >)
        let year = replay.summary(for: selectedYear)

        List {
            Picker("Year", selection: $selectedYear) {
                ForEach(years, id: \.self) { value in Text(String(value)).tag(value) }
            }
            if let status = replay.status { Text(status).foregroundStyle(.secondary) }
            if year.tracks.isEmpty {
                ContentUnavailableView("Nothing to replay yet", systemImage: "chart.bar",
                                       description: Text("Play songs from your library to build your listening history."))
            } else {
                Section("Your year in music") {
                    LabeledContent("Minutes listened", value: Int(year.seconds / 60).formatted())
                    LabeledContent("Qualifying plays", value: year.plays.formatted())
                    LabeledContent("Tracks played", value: year.tracks.count.formatted())
                    Button("Play Replay Story", systemImage: "play.rectangle") { showStory = true }
                    ShareLink("Share Replay", item: shareText(year))
                }
                Section("Top tracks") {
                    ForEach(Array(year.tracks.prefix(10).enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                            if let artist = item.artist { Text(artist).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                rankings("Top artists", items: year.artists)
                rankings("Top albums", items: year.albums)
            }
            Section {
                Button("Export Replay", systemImage: "square.and.arrow.up") {
                    do {
                        backup = ReplayDocument(contents: try replay.exportBackup())
                        showExport = true
                        backupMessage = nil
                    } catch {
                        backupMessage = error.localizedDescription
                    }
                }
                Button("Import Replay", systemImage: "square.and.arrow.down") { showImport = true }
                if let backupMessage { Text(backupMessage).foregroundStyle(.secondary) }
            } header: {
                Text("Backups")
            } footer: {
                Text("Export this device’s listening history to Files. Import each device’s file to combine their activity.")
            }
        }
        .navigationTitle("Replay")
        .onAppear { replay.flush() }
        .sheet(isPresented: $showStory) {
            ReplayStory(year: selectedYear, summary: year)
        }
        .fileExporter(isPresented: $showExport, document: backup, contentType: .json,
                      defaultFilename: "Dhun-Replay") { result in
            switch result {
            case .success: backupMessage = "Replay exported."
            case .failure(let error): backupMessage = error.localizedDescription
            }
            backup = nil
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size > ListeningReplay.backupLimit { throw ListeningReplay.BackupError.tooLarge }
                let imported = try replay.importBackup(Data(contentsOf: url))
                backupMessage = imported ? "Replay histories combined." : "This history is already included."
            } catch {
                backupMessage = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func rankings(_ title: String, items: [(name: String, seconds: Double)]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(Array(items.prefix(10)), id: \.name) { item in
                    LabeledContent(item.name, value: "\(Int(item.seconds / 60)) min")
                }
            }
        }
    }

    private func shareText(_ year: ReplayYear) -> String {
        var lines = ["My Dhun Replay \(selectedYear)",
                     "\(Int(year.seconds / 60)) minutes listened · \(year.plays) plays"]
        if let track = year.tracks.first { lines.append("Top track: \(track.title)") }
        if let artist = year.artists.first { lines.append("Top artist: \(artist.name)") }
        return lines.joined(separator: "\n")
    }
}

private struct ReplayStory: View {
    @Environment(\.dismiss) private var dismiss
    let year: Int
    let summary: ReplayYear

    var body: some View {
        NavigationStack {
            TabView {
                card("Minutes listened", value: Int(summary.seconds / 60).formatted(), icon: "headphones", color: .purple)
                card("Qualifying plays", value: summary.plays.formatted(), icon: "play.circle", color: .blue)
                if let track = summary.tracks.first {
                    card("Top track", value: track.title, icon: "music.note", color: .pink)
                }
                if let artist = summary.artists.first {
                    card("Top artist", value: artist.name, icon: "music.mic", color: .indigo)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .background(Color.black)
            .navigationTitle("Replay \(year.formatted(.number.grouping(.never)))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func card(_ label: String, value: String, icon: String, color: Color) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: icon).font(.largeTitle).accessibilityHidden(true)
                Text(label).font(.title2)
                Text(value).font(.largeTitle.bold()).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 72)
            .foregroundStyle(.white)
        }
        .background(.linearGradient(colors: [color.opacity(0.85), .black], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

private struct ReplayDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let contents: Data

    init(contents: Data) { self.contents = contents }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        contents = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: contents)
    }
}
