import SwiftUI

struct BitChordSourceView: View {
    let player: LocalPlayer
    @Environment(\.dismiss) private var dismiss
    @AppStorage("bitChordAddOnAddress") private var savedAddress = ""
    @AppStorage("bitChordAddOnQuality") private var quality = ""
    @AppStorage("downloadsWiFiOnly") private var wifiOnly = false
    @State private var address = ""
    @State private var query = ""
    @State private var source: BitChordSource?
    @State private var manifest: BitChordSource.Manifest?
    @State private var songs: [BitChordSource.Song] = []
    @State private var operation: Task<Void, Never>?
    @State private var isBusy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("HTTPS add-on address", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect source", systemImage: "link", action: connect)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !savedAddress.isEmpty {
                        Button("Disconnect source", role: .destructive, action: disconnect)
                    }
                } footer: {
                    Text("Enter the address of a BitChord add-on you have access to.")
                }
                if let manifest {
                    Section(manifest.name ?? "Search music") {
                        if !manifest.qualities.isEmpty {
                            Picker("Source audio quality", selection: $quality) {
                                Text("Source default").tag("")
                                ForEach(manifest.qualities) { Text($0.title).tag($0.id) }
                            }
                            .disabled(isBusy)
                            .onChange(of: quality) { _, _ in songs = [] }
                        }
                        Button("Test source", systemImage: "checkmark.circle", action: testSource)
                            .disabled(isBusy)
                        TextField("Song, artist, or album", text: $query)
                            .submitLabel(.search)
                            .onSubmit(search)
                        Button("Search", systemImage: "magnifyingglass", action: search)
                            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if isBusy { ProgressView() }
                if let message { Text(message).foregroundStyle(.secondary) }
                ForEach(songs) { song in
                    Button { play(song) } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: song.artwork) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    Image(systemName: "music.note").foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 46, height: 46)
                            .background(.quaternary)
                            .clipShape(.rect(cornerRadius: 7))
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song.title).lineLimit(2)
                                if !song.subtitle.isEmpty {
                                    Text(song.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "play.fill").foregroundStyle(.tint)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                    .disabled(isBusy)
                    .contextMenu {
                        if manifest?.downloadsAllowed == true {
                            Button("Save offline", systemImage: "arrow.down.circle") { download(song) }
                                .disabled(isBusy)
                        }
                    }
                }
            }
            .navigationTitle("BitChord Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear {
                address = savedAddress
                if !savedAddress.isEmpty { connect() }
            }
            .onDisappear { operation?.cancel() }
        }
    }

    private func connect() {
        guard let candidate = BitChordSource(address) else {
            message = "Enter a valid HTTPS add-on address or manifest link."
            return
        }
        run {
            songs = []
            source = nil
            manifest = nil
            let details = try await candidate.connect()
            try Task.checkCancellation()
            source = candidate
            manifest = details
            if savedAddress != candidate.baseURL.absoluteString ||
                !details.qualities.contains(where: { $0.id == quality }) { quality = "" }
            savedAddress = candidate.baseURL.absoluteString
        }
    }

    private func disconnect() {
        operation?.cancel()
        isBusy = false
        savedAddress = ""
        quality = ""
        address = ""
        source = nil
        manifest = nil
        songs = []
        message = nil
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source, let manifest, !term.isEmpty else { return }
        run {
            let matches = try await source.search(term, manifest: manifest, quality: quality)
            try Task.checkCancellation()
            songs = matches
            if matches.isEmpty { message = "No tracks matched your search." }
        }
    }

    private func testSource() {
        guard let source, let manifest else { return }
        run {
            _ = try await source.search("music", manifest: manifest, quality: quality)
            try Task.checkCancellation()
            message = "The add-on accepted a catalog search."
        }
    }

    private func play(_ song: BitChordSource.Song) {
        guard let source, let manifest else { return }
        run {
            let url = try await source.stream(song, manifest: manifest, quality: quality)
            try Task.checkCancellation()
            player.startSource(source, manifest: manifest, quality: quality, songs: songs, startingAt: song, url: url)
            dismiss()
        }
    }

    private func download(_ song: BitChordSource.Song) {
        guard let source, let manifest else { return }
        run {
            let url = try await source.stream(song, manifest: manifest, quality: quality, forDownload: true)
            try Task.checkCancellation()
            let metadata = CatalogTrackMetadata(title: song.title, artist: song.artist, album: song.album)
            try AudioDownload.shared.enqueue(url.absoluteString, wifiOnly: wifiOnly, metadata: metadata)
            message = "Added to downloads. Check the Library for progress."
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        operation?.cancel()
        isBusy = true
        message = nil
        operation = Task {
            do { try await work() }
            catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if !Task.isCancelled { isBusy = false }
        }
    }
}
