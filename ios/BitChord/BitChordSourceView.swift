import SwiftUI

struct BitChordSourceView: View {
    let player: LocalPlayer
    @Environment(\.dismiss) private var dismiss
    @AppStorage("bitChordAddOnAddress") private var savedAddress = ""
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
            savedAddress = candidate.baseURL.absoluteString
        }
    }

    private func disconnect() {
        operation?.cancel()
        isBusy = false
        savedAddress = ""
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
            let matches = try await source.search(term, manifest: manifest)
            try Task.checkCancellation()
            songs = matches
            if matches.isEmpty { message = "No tracks matched your search." }
        }
    }

    private func play(_ song: BitChordSource.Song) {
        guard let source, let manifest else { return }
        run {
            let url = try await source.stream(song, manifest: manifest)
            try Task.checkCancellation()
            player.startStream(url, title: song.title, artist: song.artist, album: song.album, artwork: song.artwork)
            dismiss()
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
