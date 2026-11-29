import SwiftUI

struct ReplayView: View {
    @ObservedObject var replay: ListeningReplay
    @State private var selectedYear = Calendar.current.component(.year, from: Date())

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
                    ShareLink("Share Replay", item: shareText(year))
                }
                Section("Top tracks") {
                    ForEach(year.tracks.prefix(10)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                            if let artist = item.artist { Text(artist).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                rankings("Top artists", items: year.artists)
                rankings("Top albums", items: year.albums)
            }
        }
        .navigationTitle("Replay")
        .onAppear { replay.flush() }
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
