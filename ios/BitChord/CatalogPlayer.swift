import MusicKit
import SwiftUI

@MainActor
final class CatalogPlayer: ObservableObject {
    @Published private(set) var hasQueue = false
    @Published var errorMessage: String?
    let player = ApplicationMusicPlayer.shared
    private var command: Task<Void, Never>?
    private var generation = 0

    func play<Item: PlayableMusicItem>(_ items: [Item], startingAt item: Item? = nil,
                                       stopLocal: () -> Void) {
        guard !items.isEmpty else { return }
        start(.init(for: items, startingAt: item), stopLocal: stopLocal)
    }

    func play(_ album: Album, startingAt track: MusicKit.Track, stopLocal: () -> Void) {
        start(.init(album: album, startingAt: track), stopLocal: stopLocal)
    }

    private func start(_ queue: ApplicationMusicPlayer.Queue, stopLocal: () -> Void) {
        stopLocal()
        errorMessage = nil
        player.queue = queue
        hasQueue = true
        perform { try await self.player.play() }
    }

    func stop() {
        guard hasQueue else { return }
        generation += 1
        command?.cancel()
        command = nil
        player.stop()
        hasQueue = false
    }

    func toggle() {
        guard hasQueue else { return }
        if player.state.playbackStatus == .playing {
            generation += 1
            command?.cancel()
            command = nil
            player.pause()
        } else {
            perform { try await self.player.play() }
        }
    }

    func previous() { perform { try await self.player.skipToPreviousEntry() } }
    func next() { perform { try await self.player.skipToNextEntry() } }

    private func perform(_ operation: @escaping () async throws -> Void) {
        generation += 1
        let requested = generation
        command?.cancel()
        command = Task {
            do {
                try await operation()
            } catch {
                guard !Task.isCancelled, requested == generation else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct CatalogMiniPlayer: View {
    @ObservedObject var catalog: CatalogPlayer
    @ObservedObject var state: MusicPlayer.State
    @ObservedObject var queue: ApplicationMusicPlayer.Queue
    let open: () -> Void

    var body: some View {
        if let entry = queue.currentEntry {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        CatalogArtwork(artwork: entry.artwork, width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if let subtitle = entry.subtitle {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                Button(state.playbackStatus == .playing ? "Pause" : "Play",
                       systemImage: state.playbackStatus == .playing ? "pause.fill" : "play.fill",
                       action: catalog.toggle)
                .labelStyle(.iconOnly)
                Button("Next", systemImage: "forward.end.fill", action: catalog.next)
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }
}

struct CatalogNowPlaying: View {
    @ObservedObject var catalog: CatalogPlayer
    @ObservedObject var state: MusicPlayer.State
    @ObservedObject var queue: ApplicationMusicPlayer.Queue
    @Environment(\.dismiss) private var dismiss
    @State private var position = 0.0
    @State private var isSeeking = false
    private let ticks = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var duration: Double? {
        guard let item = queue.currentEntry?.item, case .song(let song) = item,
              let duration = song.duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let entry = queue.currentEntry {
                    VStack(alignment: .leading, spacing: 18) {
                        CatalogArtwork(artwork: entry.artwork, width: 320, height: 320)
                            .frame(maxWidth: .infinity)
                        Text(entry.title).font(.title2.bold())
                        if let subtitle = entry.subtitle { Text(subtitle).foregroundStyle(.secondary) }
                        if let duration {
                            Slider(value: $position, in: 0...duration) { editing in
                                isSeeking = editing
                                if !editing { catalog.player.playbackTime = position }
                            }
                            .accessibilityLabel("Playback position")
                        }
                        HStack(spacing: 34) {
                            Button("Previous", systemImage: "backward.end.fill", action: catalog.previous)
                            Button(state.playbackStatus == .playing ? "Pause" : "Play",
                                   systemImage: state.playbackStatus == .playing ? "pause.fill" : "play.fill",
                                   action: catalog.toggle)
                            Button("Next", systemImage: "forward.end.fill", action: catalog.next)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .font(.title2)
                        .frame(maxWidth: .infinity)
                        if duration != nil {
                            Toggle("Shuffle", isOn: Binding(get: { state.shuffleMode == .songs },
                                                            set: { state.shuffleMode = $0 ? .songs : .off }))
                            Picker("Repeat", selection: Binding(
                                get: { state.repeatMode ?? MusicPlayer.RepeatMode.none },
                                set: { state.repeatMode = $0 }
                            )) {
                                Text("Off").tag(MusicPlayer.RepeatMode.none)
                                Text("All tracks").tag(MusicPlayer.RepeatMode.all)
                                Text("One track").tag(MusicPlayer.RepeatMode.one)
                            }
                        }
                        if queue.entries.count > 1 {
                            Text("Queue").font(.headline)
                            ForEach(queue.entries) { queued in
                                Button {
                                    queue.currentEntry = queued
                                    if state.playbackStatus != .playing { catalog.toggle() }
                                } label: {
                                    Label(queued.title, systemImage: queued.id == entry.id ? "waveform" : "music.note")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView("Nothing playing", systemImage: "music.note")
                }
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onReceive(ticks) { _ in
                guard !isSeeking, let duration else { return }
                let time = catalog.player.playbackTime
                if time.isFinite { position = min(duration, max(0, time)) }
            }
            .onChange(of: queue.currentEntry?.id) { _, _ in position = 0 }
        }
    }
}
