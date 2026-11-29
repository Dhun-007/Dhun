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
    @Published private(set) var automixEnabled: Bool
    @Published private(set) var lyrics: SongLyrics?
    @Published var errorMessage: String?

    let listenBrainz = ListenBrainz()
    let lastFM = LastFM()
    let discordPresence = DiscordPresence()
    private var listenStarted: Date?
    private var listenPosition: Double?
    private var listenedSeconds = 0.0
    private var listenSubmitted = false
    private var engine = AVPlayer()
    private struct Crossfade {
        let track: Track
        let player: AVPlayer
        let startsAt: Double
        let duration: Double
        let rate: Float
    }
    private var crossfade: Crossfade?
    private var attemptedCrossfade = false
    private var crossfadePreparation: Task<Void, Never>?
    private var beatTask: Task<Void, Never>?
    private var mixPlan: (next: UUID, pair: BeatAnalysis.Pair)?
    private var rateRecovery: (initial: Float, start: Double)?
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
        automixEnabled = UserDefaults.standard.bool(forKey: "automixEnabled")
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
        beatTask?.cancel()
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
        prepareMix()
        updateRemoteCommands()
    }

    func pause() {
        engine.pause()
        crossfade?.player.pause()
        readPlaybackState()
    }

    func stop() {
        cancelCrossfade()
        beatTask?.cancel()
        mixPlan = nil
        clearRateRecovery()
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
        clearRateRecovery()
        listenPosition = nil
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

    func setAutomix(_ enabled: Bool) {
        guard enabled != automixEnabled else { return }
        cancelCrossfade()
        clearRateRecovery()
        automixEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "automixEnabled")
        prepareMix()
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

    private func load(_ track: Track, promotedPlayer: AVPlayer? = nil, promotionRate: Float = 1) {
        guard let url = urls[track.id], FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "The file for \(track.title) is missing. Import it again from Files."
            return
        }

        clearItemObservers()
        clearRateRecovery()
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
        listenStarted = nil
        listenPosition = nil
        listenedSeconds = 0
        listenSubmitted = false
        artwork = nil
        lyrics = nil
        duration = 0
        elapsed = 0
        if promotedPlayer == nil { engine.replaceCurrentItem(with: item) }
        if promotionRate != 1 {
            engine.defaultRate = promotionRate
            rateRecovery = (promotionRate, engine.currentTime().seconds)
        }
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
        prepareMix()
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
        if let recovery = rateRecovery {
            let fraction = min(1, max(0, (elapsed - recovery.start) / 2))
            let rate = recovery.initial + Float(fraction) * (1 - recovery.initial)
            engine.defaultRate = rate
            if engine.timeControlStatus == .playing && abs(engine.rate - rate) > 0.004 { engine.rate = rate }
            if fraction == 1 { clearRateRecovery() }
        }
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

        let smart = mixPlan
        let window = min(smart != nil ? max(6, Double(crossfadeSeconds)) : Double(crossfadeSeconds), duration / 2)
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
            let incomingItem = AVPlayerItem(asset: asset)
            incomingItem.audioTimePitchAlgorithm = .spectral
            let incoming = AVPlayer(playerItem: incomingItem)
            incoming.volume = 0
            if let smart, smart.next == track.id {
                let pair = smart.pair
                let sinceBeat = pair.outgoing.elapsedSinceBeat(at: startsAt)
                let incomingPhase = pair.incoming.elapsedSinceBeat(at: 0)
                let offset = max(0, pair.incoming.period - incomingPhase + sinceBeat * pair.incomingRate)
                    .truncatingRemainder(dividingBy: pair.incoming.period)
                if offset > 0.025 {
                    _ = await incoming.seek(to: CMTime(seconds: offset, preferredTimescale: 600),
                                            toleranceBefore: .zero, toleranceAfter: .zero)
                }
                guard !Task.isCancelled, self.engine.currentItem === item,
                      self.duration - self.elapsed > 0.25 else { return }
                incoming.defaultRate = Float(pair.incomingRate)
            }
            self.crossfade = Crossfade(track: track, player: incoming, startsAt: startsAt,
                                       duration: self.duration - startsAt, rate: incoming.defaultRate)
            // For a short incoming track, wait until its shorter overlap window.
            if self.elapsed >= startsAt { incoming.play() }
        }
    }

    private func finishCrossfade() {
        guard let fade = crossfade else { return }
        crossfade = nil
        if fade.player.currentItem?.status == .readyToPlay && fade.player.currentTime().seconds > 0 {
            fade.player.volume = 1
            load(fade.track, promotedPlayer: fade.player, promotionRate: fade.rate)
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

    private func prepareMix() {
        beatTask?.cancel()
        mixPlan = nil
        guard automixEnabled, let track = current, let next = adjacent(offset: 1),
              let outgoing = urls[track.id], let incoming = urls[next.id] else { return }
        beatTask = Task { [weak self] in
            let analysis = Task.detached(priority: .utility) {
                BeatAnalysis.analyze(outgoing: outgoing, incoming: incoming)
            }
            let pair = await withTaskCancellationHandler {
                await analysis.value
            } onCancel: {
                analysis.cancel()
            }
            guard !Task.isCancelled, let self, self.current?.id == track.id,
                  self.adjacent(offset: 1)?.id == next.id, let pair else { return }
            self.mixPlan = (next.id, pair)
        }
    }

    private func clearRateRecovery() {
        guard rateRecovery != nil else { return }
        rateRecovery = nil
        engine.defaultRate = 1
        if engine.timeControlStatus == .playing { engine.rate = 1 }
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
        measureListen()
        updateRemoteCommands()
        if oldDuration != duration { publishNowPlaying() }
    }

    private func readPlaybackState() {
        isPlaying = current != nil && engine.timeControlStatus != .paused
        publishNowPlaying()
    }

    private func measureListen() {
        guard listenBrainz.connected || lastFM.connected, !listenSubmitted, engine.timeControlStatus == .playing,
              let current, duration > 0 else {
            listenPosition = nil
            return
        }
        let step = elapsed - (listenPosition ?? elapsed)
        listenPosition = elapsed
        if listenStarted == nil {
            listenStarted = Date()
            lastFM.nowPlaying(track: current, duration: duration)
        }
        if step > 0, step <= 0.75 { listenedSeconds += step / Double(max(0.1, engine.rate)) }
        if let start = listenStarted, listenedSeconds >= min(duration / 2, 240) {
            listenSubmitted = true
            listenBrainz.submit(track: current, startedAt: start)
            lastFM.scrobble(track: current, startedAt: start, duration: duration)
        }
    }

    private func publishNowPlaying() {
        discordPresence.update(track: current, elapsed: elapsed, duration: duration, rate: engine.rate)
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
