import AVFoundation
import ImageIO
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class LocalPlayer: ObservableObject {
    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var queue: [Track] = []
    @Published private(set) var canAdvance = false
    @Published private(set) var canGoBack = false
    @Published private(set) var artwork: UIImage?
    @Published private(set) var crossfadeSeconds: Int
    @Published private(set) var lyrics: SongLyrics?
    @Published var errorMessage: String?

    private var engine = AVPlayer()
    private struct Crossfade {
        let track: Track
        let player: AVPlayer
        let startsAt: Double
        let duration: Double
    }
    private var crossfade: Crossfade?
    private var attemptedCrossfade = false
    private var crossfadePreparation: Task<Void, Never>?
    private var urls: [UUID: URL] = [:]
    private var timer: Any?
    private var playbackObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    init() {
        crossfadeSeconds = min(12, max(0, UserDefaults.standard.integer(forKey: "crossfadeSeconds")))
        observeEngine()
        configureRemoteCommands()
        updateRemoteCommands()
    }

    private func observeEngine() {
        timer = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.readPosition()
                self?.updateCrossfade()
            }
        }
        playbackObserver = engine.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.readPlaybackState() }
        }
    }

    deinit {
        if let timer { engine.removeTimeObserver(timer) }
        crossfadePreparation?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
    }

    func start(_ track: Track, in library: MusicLibrary) {
        queue = library.tracks
        urls = Dictionary(uniqueKeysWithValues: queue.compactMap { entry in
            library.file(for: entry).map { (entry.id, $0) }
        })
        load(track)
    }

    func select(_ track: Track) {
        guard queue.contains(track) else { return }
        load(track)
    }

    func remove(_ track: Track) {
        if current?.id == track.id { stop() }
        if crossfade?.track.id == track.id { cancelCrossfade() }
        queue.removeAll { $0.id == track.id }
        urls.removeValue(forKey: track.id)
        updateRemoteCommands()
    }

    func pause() {
        engine.pause()
        crossfade?.player.pause()
        readPlaybackState()
    }

    func stop() {
        cancelCrossfade()
        engine.pause()
        clearItemObservers()
        engine.replaceCurrentItem(with: nil)
        current = nil
        artwork = nil
        lyrics = nil
        elapsed = 0
        duration = 0
        isPlaying = false
        updateRemoteCommands()
        publishNowPlaying()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func toggle() {
        if engine.timeControlStatus == .paused { play() } else { pause() }
    }

    func next() {
        if let track = adjacent(offset: 1) { load(track) }
    }

    func previous() {
        if elapsed > 3 {
            seek(to: 0)
        } else if let track = adjacent(offset: -1) {
            load(track)
        }
    }

    func seek(to seconds: Double) {
        guard current != nil, duration > 0, seconds.isFinite else { return }
        cancelCrossfade()
        let target = min(max(0, seconds), duration)
        engine.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] finished in
            if finished {
                Task { @MainActor in
                    self?.readPosition()
                    self?.publishNowPlaying()
                }
            }
        }
    }

    func setCrossfade(_ seconds: Int) {
        let value = min(12, max(0, seconds))
        guard value != crossfadeSeconds else { return }
        cancelCrossfade()
        crossfadeSeconds = value
        UserDefaults.standard.set(value, forKey: "crossfadeSeconds")
    }

    func attachLyrics(_ lyrics: SongLyrics, to track: Track) {
        guard current?.id == track.id else { return }
        lyricsTask?.cancel()
        self.lyrics = lyrics
    }

    private func play() {
        guard current != nil else { return }
        if duration > 0, elapsed >= duration - 0.1 { seek(to: 0) }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            engine.play()
            if let fade = crossfade, elapsed >= fade.startsAt { fade.player.play() }
            readPlaybackState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func load(_ track: Track, promotedPlayer: AVPlayer? = nil) {
        guard let url = urls[track.id], FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "The file for \(track.title) is missing. Import it again from Files."
            return
        }

        clearItemObservers()
        if promotedPlayer != nil { engine.pause() }
        cancelCrossfade()
        if let promotedPlayer {
            if let timer { engine.removeTimeObserver(timer) }
            playbackObserver = nil
            engine.pause()
            engine.replaceCurrentItem(with: nil)
            engine = promotedPlayer
            observeEngine()
        }
        let item = promotedPlayer?.currentItem ?? AVPlayerItem(url: url)
        current = track
        artwork = nil
        lyrics = nil
        duration = 0
        elapsed = 0
        if promotedPlayer == nil { engine.replaceCurrentItem(with: item) }
        let itemID = ObjectIdentifier(item)
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.engine.currentItem.map(ObjectIdentifier.init) == itemID else { return }
                self.readPosition()
                if self.engine.currentItem?.status == .failed {
                    self.errorMessage = self.engine.currentItem?.error?.localizedDescription
                        ?? "This track could not be played."
                    self.pause()
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.engine.currentItem.map(ObjectIdentifier.init) == itemID else { return }
                if self.crossfade != nil {
                    self.finishCrossfade()
                } else if self.adjacent(offset: 1) != nil {
                    self.next()
                } else {
                    self.pause()
                    self.seek(to: 0)
                }
            }
        }
        stallObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.engine.currentItem.map(ObjectIdentifier.init) == itemID else { return }
                self.errorMessage = "Playback ended before the track finished."
                self.pause()
            }
        }
        updateRemoteCommands()
        play()
        artworkTask = Task { [weak self] in
            guard let image = await Self.loadArtwork(for: item.asset),
                  !Task.isCancelled, let self else { return }
            self.artwork = image
            self.publishNowPlaying()
        }
        lyricsTask = Task { [weak self] in
            guard let lyrics = await SongLyrics.embedded(in: item.asset),
                  !Task.isCancelled else { return }
            self?.lyrics = lyrics
        }
    }

    private func clearItemObservers() {
        itemObserver = nil
        artworkTask?.cancel()
        artworkTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        endObserver = nil
        stallObserver = nil
    }

    private func updateCrossfade() {
        if let fade = crossfade {
            if fade.player.currentItem?.status == .failed {
                cancelCrossfade()
                attemptedCrossfade = true
                return
            }
            if engine.timeControlStatus != .playing {
                fade.player.pause()
                return
            }
            guard elapsed >= fade.startsAt else { return }
            if fade.player.timeControlStatus == .paused { fade.player.play() }
            guard fade.player.timeControlStatus == .playing else { return }
            let fraction = min(1, max(0, (elapsed - fade.startsAt) / fade.duration))
            engine.volume = Float(cos(fraction * .pi / 2))
            fade.player.volume = Float(sin(fraction * .pi / 2))
            if fraction >= 1 { finishCrossfade() }
            return
        }

        let window = min(Double(crossfadeSeconds), duration / 2)
        let remaining = duration - elapsed
        guard !attemptedCrossfade, engine.timeControlStatus == .playing,
              window > 0, remaining > 0.25, remaining <= window,
              let track = adjacent(offset: 1), let url = urls[track.id],
              FileManager.default.fileExists(atPath: url.path) else { return }
        attemptedCrossfade = true
        // Keep the overlap below half the length of either song.
        crossfadePreparation = Task { [weak self, weak item = engine.currentItem] in
            let asset = AVURLAsset(url: url)
            guard let length = try? await asset.load(.duration), length.seconds.isFinite,
                  !Task.isCancelled, let self, let item, self.engine.currentItem === item,
                  self.attemptedCrossfade, self.engine.timeControlStatus == .playing,
                  self.adjacent(offset: 1)?.id == track.id else { return }
            let overlap = min(remaining, length.seconds / 2)
            guard overlap > 0.25, self.duration - self.elapsed > 0.25 else { return }
            let startsAt = max(self.elapsed, self.duration - overlap)
            let incoming = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            incoming.volume = 0
            self.crossfade = Crossfade(track: track, player: incoming, startsAt: startsAt,
                                       duration: self.duration - startsAt)
            // For a short incoming track, wait until its shorter overlap window.
            if self.elapsed >= startsAt { incoming.play() }
        }
    }

    private func finishCrossfade() {
        guard let fade = crossfade else { return }
        crossfade = nil
        if fade.player.currentItem?.status == .readyToPlay && fade.player.currentTime().seconds > 0 {
            fade.player.volume = 1
            load(fade.track, promotedPlayer: fade.player)
        } else {
            fade.player.pause()
            load(fade.track)
        }
    }

    private func cancelCrossfade() {
        crossfadePreparation?.cancel()
        crossfadePreparation = nil
        crossfade?.player.pause()
        crossfade = nil
        attemptedCrossfade = false
        engine.volume = 1
    }

    private func adjacent(offset: Int) -> Track? {
        guard let current, let index = queue.firstIndex(where: { $0.id == current.id }),
              queue.indices.contains(index + offset) else { return nil }
        return queue[index + offset]
    }

    private func readPosition() {
        guard let item = engine.currentItem else { return }
        let oldDuration = duration
        let time = engine.currentTime().seconds
        let length = item.duration.seconds
        if time.isFinite { elapsed = max(0, time) }
        if length.isFinite, length > 0 { duration = length }
        updateRemoteCommands()
        if oldDuration != duration { publishNowPlaying() }
    }

    private func readPlaybackState() {
        isPlaying = current != nil && engine.timeControlStatus != .paused
        publishNowPlaying()
    }

    private func publishNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let current else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: engine.rate
        ]
        if let artist = current.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = current.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        center.nowPlayingInfo = info
    }

    private static func loadArtwork(for asset: AVAsset) async -> UIImage? {
        guard let metadata = try? await asset.load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: metadata,
                                                      filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                  kCGImageSourceCreateThumbnailWithTransform as String: true,
                  kCGImageSourceThumbnailMaxPixelSize as String: 720
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    private func updateRemoteCommands() {
        let advance = adjacent(offset: 1) != nil
        let goBack = adjacent(offset: -1) != nil || elapsed > 3
        if canAdvance != advance { canAdvance = advance }
        if canGoBack != goBack { canGoBack = goBack }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = current != nil
        center.pauseCommand.isEnabled = current != nil
        center.togglePlayPauseCommand.isEnabled = current != nil
        center.nextTrackCommand.isEnabled = canAdvance
        center.previousTrackCommand.isEnabled = canGoBack
        center.changePlaybackPositionCommand.isEnabled = current != nil && duration > 0
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand) { $0.play() }
        bind(center.pauseCommand) { $0.pause() }
        bind(center.togglePlayPauseCommand) { $0.toggle() }
        bind(center.nextTrackCommand) { $0.next() }
        bind(center.previousTrackCommand) { $0.previous() }
        let seek = center.changePlaybackPositionCommand
        let target = seek.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in self?.seek(to: seconds) }
            return .success
        }
        remoteTargets.append((seek, target))
    }

    private func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (LocalPlayer) -> Void) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self { action(self) }
            }
            return .success
        }
        remoteTargets.append((command, target))
    }
}
