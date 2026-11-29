import SwiftUI

struct DhunCollectionIndex: Codable {
    var favorites: Set<UUID> = []
    var playlists: [DhunPlaylist] = []
}

struct DhunPlaylist: Codable, Identifiable {
    let id: UUID
    var title: String
    var tracks: [UUID] = []
}

struct CollectionsView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    @State private var newName = ""
    @State private var creating = false
    @State private var message: String?

    private var albums: [Album] {
        let values = Dictionary(grouping: library.tracks) { AlbumKey(title: $0.album, artist: $0.albumArtist ?? $0.artist) }
        return values.compactMap { key, tracks in
            guard let title = key.title, !title.isEmpty else { return nil }
            let sorted = tracks.sorted {
                let left = ($0.discNumber ?? 1, $0.trackNumber ?? Int.max)
                let right = ($1.discNumber ?? 1, $1.trackNumber ?? Int.max)
                if left != right { return left < right }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            return Album(id: key, title: title, tracks: sorted)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    CollectionTracksView(title: "Liked Songs", tracks: library.tracks.filter { library.isFavorite($0) },
                                         library: library, player: player)
                } label: { Label("Liked Songs", systemImage: "heart") }
            }

            Section("Playlists") {
                ForEach(library.collections.playlists) { playlist in
                    NavigationLink(playlist.title) {
                        EditablePlaylistView(id: playlist.id, library: library, player: player)
                    }
                }
                Button("New playlist", systemImage: "plus") { newName = ""; creating = true }
            }

            if !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums) { album in
                        NavigationLink {
                            CollectionTracksView(title: album.title, tracks: album.tracks, library: library, player: player)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(album.title)
                                if let artist = album.id.artist {
                                    Text(artist).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle("Collections")
        .alert("New playlist", isPresented: $creating) {
            TextField("Playlist name", text: $newName)
            Button("Create") {
                do { try library.createPlaylist(named: newName) }
                catch { message = error.localizedDescription }
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }

    private struct AlbumKey: Hashable { let title: String?; let artist: String? }
    private struct Album: Identifiable { let id: AlbumKey; let title: String; let tracks: [Track] }
}

private struct CollectionTracksView: View {
    let title: String
    let tracks: [Track]
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer

    var body: some View {
        List {
            if let first = tracks.first {
                Button("Play all", systemImage: "play.fill") { player.start(first, in: library, context: tracks) }
            } else {
                ContentUnavailableView("No tracks", systemImage: "music.note")
            }
            ForEach(tracks) { track in
                Button { player.start(track, in: library, context: tracks) } label: { CollectionTrackRow(track: track) }
                    .foregroundStyle(.primary)
            }
        }
        .navigationTitle(title)
    }
}

private struct EditablePlaylistView: View {
    let id: UUID
    @ObservedObject var library: MusicLibrary
    @ObservedObject var player: LocalPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var deleting = false
    @State private var adding = false
    @State private var newName = ""
    @State private var message: String?

    private var playlist: DhunPlaylist? { library.collections.playlists.first { $0.id == id } }
    private var tracks: [Track] {
        let byID = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })
        return (playlist?.tracks ?? []).compactMap { byID[$0] }
    }

    var body: some View {
        let entries = tracks
        List {
            if let first = entries.first {
                Button("Play all", systemImage: "play.fill") { player.start(first, in: library, context: entries) }
            } else {
                ContentUnavailableView("Playlist is empty", systemImage: "music.note.list")
            }
            ForEach(entries) { track in
                Button { player.start(track, in: library, context: entries) } label: { CollectionTrackRow(track: track) }
                    .foregroundStyle(.primary)
            }
            .onMove { start, end in
                var updated = entries.map(\.id)
                updated.move(fromOffsets: start, toOffset: end)
                saveTracks(updated)
            }
            .onDelete { offsets in
                var updated = entries.map(\.id)
                updated.remove(atOffsets: offsets)
                saveTracks(updated)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle(playlist?.title ?? "Playlist")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                EditButton()
                Menu("Playlist options", systemImage: "ellipsis.circle") {
                    Button("Add tracks", systemImage: "plus") { adding = true }
                    Button("Rename", systemImage: "pencil") {
                        newName = playlist?.title ?? ""
                        renaming = true
                    }
                    Button("Delete playlist", systemImage: "trash", role: .destructive) { deleting = true }
                }
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                AddTracksView(playlistID: id, library: library)
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Playlist name", text: $newName)
            Button("Save") {
                do { try library.renamePlaylist(id, to: newName) }
                catch { message = error.localizedDescription }
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this playlist?", isPresented: $deleting) {
            Button("Delete playlist", role: .destructive) {
                do { try library.deletePlaylist(id); dismiss() }
                catch { message = error.localizedDescription }
            }
        }
    }

    private func saveTracks(_ ids: [UUID]) {
        do { try library.setPlaylistTracks(ids, for: id) }
        catch { message = error.localizedDescription }
    }
}

private struct AddTracksView: View {
    let playlistID: UUID
    @ObservedObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: Set<UUID> = []
    @State private var message: String?

    var body: some View {
        let existing = Set(library.collections.playlists.first { $0.id == playlistID }?.tracks ?? [])
        List {
            ForEach(library.tracks.filter {
                !existing.contains($0.id) && (query.isEmpty || $0.title.localizedStandardContains(query)
                                                || $0.subtitle.localizedStandardContains(query))
            }) { track in
                Button {
                    if !selected.insert(track.id).inserted { selected.remove(track.id) }
                } label: {
                    HStack {
                        CollectionTrackRow(track: track)
                        Spacer()
                        if selected.contains(track.id) { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle("Add tracks")
        .searchable(text: $query)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    do {
                        try library.addToPlaylist(library.tracks.filter { selected.contains($0.id) }.map(\.id), id: playlistID)
                        dismiss()
                    } catch { message = error.localizedDescription }
                }
                .disabled(selected.isEmpty)
            }
        }
    }
}

private struct CollectionTrackRow: View {
    let track: Track
    var body: some View {
        VStack(alignment: .leading) {
            Text(track.title)
            if !track.subtitle.isEmpty { Text(track.subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
