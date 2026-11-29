import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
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
    @Published private(set) var canvasURL: URL?
    @Published private(set) var artworkColor = Color.pink
    @Published private(set) var crossfadeSeconds: Int
    @Published private(set) var automixEnabled: Bool
    @Published private(set) var lyrics: SongLyrics?
    @Published private(set) var playbackSpeed: Float
    @Published private(set) var repeatMode: RepeatMode
    @Published private(set) var shuffleEnabled: Bool
    @Published private(set) var skipSilenceEnabled: Bool
    @Published private(set) var audioDetails: AudioDetails?
    @Published private(set) var sleepSecondsRemaining: Int?
    @Published private(set) var sleepAfterTrack = false
    @Published private(set) var sleepFadeEnabled: Bool
    @Published private(set) var streamQuality: StreamQuality
    @Published private(set) var cellularQuality: StreamQuality
    @Published private(set) var equalizer: EqualizerSettings
    @Published var errorMessage: String?
    var beforePlayback: (() -> Void)?

    let listenBrainz = ListenBrainz()
    let lastFM = LastFM()
    let discordPresence = DiscordPresence()
    let replay = ListeningReplay()
    private var listenStarted: Date?
    private var listenPosition: Double?
    private var listenedSeconds = 0.0
    private var listenSubmitted = false
    private var engine = AVQueuePlayer()
    private var preloaded: (track: Track, url: URL, item: AVPlayerItem)?
    private struct Crossfade {
        let track: Track
        let player: AVQueuePlayer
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
    private struct SourceQueue {
        let source: BitChordSource
        let manifest: BitChordSource.Manifest
        let quality: String
        let songs: [UUID: BitChordSource.Song]
    }
    private var sourceQueue: SourceQueue?
    private var streamResolution: Task<Void, Never>?
    private var timer: Any?
    private var playbackObserver: NSKeyValueObservation?
    private var currentItemObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var audioDetailsTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var silentRanges: [Range<Double>] = []
    private var skippingSilence = false
    private var sleepTask: Task<Void, Never>?
    private var sleepGain: Float = 1
    private var sourceOrder: [UUID] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    init() {
        crossfadeSeconds = min(12, max(0, UserDefaults.standard.integer(forKey: "crossfadeSeconds")))
        automixEnabled = UserDefaults.standard.bool(forKey: "automixEnabled")
        playbackSpeed = PlaybackRules.speed(UserDefaults.standard.object(forKey: "playbackSpeed") as? Float ?? 1)
        repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .off
        shuffleEnabled = UserDefaults.standard.bool(forKey: "shuffleEnabled")
        skipSilenceEnabled = UserDefaults.standard.bool(forKey: "skipSilenceEnabled")
        sleepFadeEnabled = UserDefaults.standard.object(forKey: "sleepFadeEnabled") as? Bool ?? true
        streamQuality = StreamQuality(rawValue: UserDefaults.standard.integer(forKey: "directStreamQuality")) ?? .automatic
        cellularQuality = (UserDefaults.standard.object(forKey: "directStreamCellularQuality") as? Int)
            .flatMap(StreamQuality.init(rawValue:)) ?? .dataSaver
        equalizer = UserDefaults.standard.data(forKey: "localEqualizer")
            .flatMap { try? JSONDecoder().decode(EqualizerSettings.self, from: $0) } ?? .init()
        observeEngine()
        retryScrobbles()
    }

    func retryScrobbles() {
        lastFM.retryPending()
        listenBrainz.retryPending()
    }

    private func observeEngine() {
        engine.actionAtItemEnd = .pause
        timer = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.readPosition()
                self?.updateSleepAtTrackEnd()
                self?.skipSilenceIfNeeded()
                self?.updateCrossfade()
            }
        }
        playbackObserver = engine.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.readPlaybackState() }
        }
        currentItemObserver = engine.observe(\.currentItem) { [weak self] _, _ in
            Task { @MainActor in self?.adoptPreloadedItem() }
        }
    }

    deinit {
        if let timer { engine.removeTimeObserver(timer) }
        crossfadePreparation?.cancel()
        beatTask?.cancel()
        sleepTask?.cancel()
        silenceTask?.cancel()
        streamResolution?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
    }

    func start(_ track: Track, in library: MusicLibrary, context: [Track]? = nil) {
        sourceQueue = nil
        let source = context ?? library.tracks
        sourceOrder = source.map(\.id)
        queue = shuffleEnabled ? [track] + source.filter { $0.id != track.id }.shuffled() : source
        urls = Dictionary(uniqueKeysWithValues: queue.compactMap { entry in
            library.file(for: entry).map { (entry.id, $0) }
        })
        load(track)
    }

    func startStream(_ url: URL, title: String) {
        let track = Track(id: UUID(), fileName: "", title: title, artist: nil, album: nil)
        sourceQueue = nil
        sourceOrder = [track.id]
        queue = [track]
        urls = [track.id: url]
        load(track)
    }

    func startSource(_ source: BitChordSource, manifest: BitChordSource.Manifest, quality: String, songs: [BitChordSource.Song],
                     startingAt selected: BitChordSource.Song, url: URL) {
        let entries = songs.map { song in
            (Track(id: UUID(), fileName: "", title: song.title, artist: song.artist, album: song.album), song)
        }
        guard let first = entries.first(where: { $0.1.id == selected.id })?.0 else { return }
        sourceQueue = SourceQueue(source: source, manifest: manifest, quality: quality,
                                  songs: Dictionary(uniqueKeysWithValues: entries.map { ($0.0.id, $0.1) }))
        let tracks = entries.map(\.0)
        sourceOrder = tracks.map(\.id)
        queue = shuffleEnabled ? [first] + tracks.filter { $0.id != first.id }.shuffled() : tracks
        urls = [first.id: url]
        load(first)
    }

    var isStreaming: Bool {
        guard let current else { return false }
        return urls[current.id]?.isFileURL == false
    }

    func setStreamQuality(_ quality: StreamQuality, cellular: Bool) {
        if cellular {
            cellularQuality = quality
            UserDefaults.standard.set(quality.rawValue, forKey: "directStreamCellularQuality")
        } else {
            streamQuality = quality
            UserDefaults.standard.set(quality.rawValue, forKey: "directStreamQuality")
        }
        if isStreaming, let item = engine.currentItem { applyStreamQuality(to: item) }
    }

    private func applyStreamQuality(to item: AVPlayerItem) {
        item.preferredPeakBitRate = Double(streamQuality.rawValue)
        item.preferredPeakBitRateForExpensiveNetworks = Double(cellularQuality.rawValue)
    }

    func setEqualizer(_ configuration: EqualizerSettings) {
        guard equalizer != configuration else { return }
        equalizer = configuration
        if let encoded = try? JSONEncoder().encode(configuration) {
            UserDefaults.standard.set(encoded, forKey: "localEqualizer")
        }
        for item in engine.items() { configureEqualizer(for: item) }
        if let incoming = crossfade?.player.currentItem { configureEqualizer(for: incoming) }
    }

    private func configureEqualizer(for item: AVPlayerItem) {
        guard equalizer.active else { item.audioMix = nil; return }
        let configuration = equalizer
        Task { [weak self, weak item] in
            guard let item else { return }
            let mix = await LocalEqualizer.mix(for: item.asset, settings: configuration)
            guard self?.equalizer == configuration, !Task.isCancelled else { return }
            item.audioMix = mix
        }
    }

    func select(_ track: Track) {
        guard queue.contains(track) else { return }
        load(track)
    }

    func remove(_ track: Track) {
        adoptPreloadedItem()
        if current?.id == track.id { stop() }
        if crossfade?.track.id == track.id { cancelCrossfade() }
        queue.removeAll { $0.id == track.id }
        urls.removeValue(forKey: track.id)
        sourceOrder.removeAll { $0 == track.id }
        refreshQueue()
    }

    func pause() {
        streamResolution?.cancel()
        streamResolution = nil
        engine.pause()
        crossfade?.player.pause()
        readPlaybackState()
        replay.flush()
    }

    func stop() {
        streamResolution?.cancel()
        streamResolution = nil
        guard current != nil else { return }
        let wasStreaming = isStreaming || sourceQueue != nil
        replay.flush()
        cancelSleepTimer()
        cancelCrossfade()
        beatTask?.cancel()
        mixPlan = nil
        clearRateRecovery()
        engine.pause()
        clearItemObservers()
        preloaded = nil
        engine.actionAtItemEnd = .pause
        engine.removeAllItems()
        if wasStreaming {
            queue = []
            urls = [:]
            sourceOrder = []
            sourceQueue = nil
        }
        current = nil
        artwork = nil
        canvasURL = nil
        artworkColor = .pink
        lyrics = nil
        audioDetails = nil
        elapsed = 0
        duration = 0
        isPlaying = false
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
        updateRemoteCommands()
        publishNowPlaying()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func toggle() {
        if engine.timeControlStatus == .paused { play() } else { pause() }
    }

    func next() {
        adoptPreloadedItem()
        guard let track = adjacent(offset: 1) else { return }
        if crossfade?.track.id == track.id { finishCrossfade() }
        else { load(track) }
    }

    func previous() {
        adoptPreloadedItem()
        if elapsed > 3 {
            seek(to: 0)
        } else if let track = adjacent(offset: -1) {
            load(track)
        }
    }

    func seek(to seconds: Double) {
        adoptPreloadedItem()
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

    var upcoming: [Track] {
        guard let index = currentQueueIndex else { return [] }
        return Array(queue.dropFirst(index + 1))
    }

    func enqueue(_ track: Track, from library: MusicLibrary, next: Bool) {
        adoptPreloadedItem()
        guard let currentQueueIndex else {
            start(track, in: library, context: [track])
            return
        }
        guard queue[currentQueueIndex].id != track.id, let url = library.file(for: track) else { return }
        urls[track.id] = url
        if !sourceOrder.contains(track.id) { sourceOrder.append(track.id) }
        var updated = queue.filter { $0.id != track.id }
        if next, let position = updated.firstIndex(where: { $0.id == current?.id }) {
            updated.insert(track, at: position + 1)
        } else {
            updated.append(track)
        }
        queue = updated
        refreshQueue()
    }

    func setUpcoming(_ tracks: [Track]) {
        adoptPreloadedItem()
        guard let index = currentQueueIndex else { return }
        let played = Array(queue.prefix(index + 1))
        var seen = Set(played.map(\.id))
        queue = played + tracks.filter {
            (urls[$0.id] != nil || sourceQueue?.songs[$0.id] != nil) && seen.insert($0.id).inserted
        }
        refreshQueue()
    }

    func setShuffle(_ enabled: Bool) {
        guard enabled != shuffleEnabled else { return }
        adoptPreloadedItem()
        shuffleEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "shuffleEnabled")
        if enabled {
            setUpcoming(upcoming.shuffled())
        } else {
            let order = Dictionary(uniqueKeysWithValues: sourceOrder.enumerated().map { ($0.element, $0.offset) })
            setUpcoming(upcoming.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) })
        }
    }

    func setRepeat(_ mode: RepeatMode) {
        guard mode != repeatMode else { return }
        repeatMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "repeatMode")
        refreshQueue()
    }

    func setPlaybackSpeed(_ value: Float) {
        let speed = PlaybackRules.speed(value)
        guard speed != playbackSpeed else { return }
        let wasPlaying = engine.timeControlStatus == .playing
        cancelCrossfade()
        rateRecovery = nil
        playbackSpeed = speed
        UserDefaults.standard.set(speed, forKey: "playbackSpeed")
        engine.defaultRate = speed
        if wasPlaying { engine.rate = speed }
        publishNowPlaying()
    }

    func setSkipSilence(_ enabled: Bool) {
        guard enabled != skipSilenceEnabled else { return }
        skipSilenceEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "skipSilenceEnabled")
        prepareSilence()
    }

    func setSleepFade(_ enabled: Bool) {
        sleepFadeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sleepFadeEnabled")
        if !enabled { applySleepGain(1) }
    }

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let interval = min(720, max(1, minutes)) * 60
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(interval))
        sleepSecondsRemaining = interval
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                let time = clock.now.duration(to: deadline).components
                let remaining = Double(time.seconds) + Double(time.attoseconds) / 1e18
                guard let self else { return }
                if remaining <= 0 {
                    self.pause()
                    self.cancelSleepTimer()
                    return
                }
                let seconds = Int(ceil(remaining))
                if self.sleepSecondsRemaining != seconds { self.sleepSecondsRemaining = seconds }
                self.applySleepGain(PlaybackRules.fadeGain(remaining: remaining, fadeEnabled: self.sleepFadeEnabled))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func sleepWhenTrackEnds() {
        adoptPreloadedItem()
        guard current != nil else { return }
        cancelSleepTimer()
        sleepAfterTrack = true
        refreshQueue()
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepSecondsRemaining = nil
        let wasAfterTrack = sleepAfterTrack
        sleepAfterTrack = false
        applySleepGain(1)
        if wasAfterTrack { refreshQueue() }
    }

    private func applySleepGain(_ gain: Float) {
        guard abs(gain - sleepGain) > 0.001 else { return }
        if sleepGain > 0.001 {
            engine.volume = min(1, (engine.volume / sleepGain) * gain)
            if let fade = crossfade { fade.player.volume = min(1, (fade.player.volume / sleepGain) * gain) }
        } else if crossfade == nil {
            engine.volume = gain
        }
        sleepGain = gain
    }

    private func updateSleepAtTrackEnd() {
        guard sleepAfterTrack, duration > 0 else { return }
        let remaining = (duration - elapsed) / Double(playbackSpeed)
        applySleepGain(PlaybackRules.fadeGain(remaining: remaining, fadeEnabled: sleepFadeEnabled))
    }

    private func refreshQueue() {
        adoptPreloadedItem()
        cancelCrossfade()
        prepareMix()
        updatePreload()
        updateRemoteCommands()
    }

    func setCrossfade(_ seconds: Int) {
        let value = min(12, max(0, seconds))
        guard value != crossfadeSeconds else { return }
        cancelCrossfade()
        crossfadeSeconds = value
        UserDefaults.standard.set(value, forKey: "crossfadeSeconds")
        adoptPreloadedItem()
        updatePreload()
    }

    func setAutomix(_ enabled: Bool) {
        guard enabled != automixEnabled else { return }
        cancelCrossfade()
        clearRateRecovery()
        automixEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "automixEnabled")
        adoptPreloadedItem()
        prepareMix()
        updatePreload()
    }

    func attachLyrics(_ lyrics: SongLyrics, to track: Track) {
        guard current?.id == track.id else { return }
        lyricsTask?.cancel()
        self.lyrics = lyrics
    }

    private func play() {
        guard current != nil else { return }
        beforePlayback?()
        if remoteTargets.isEmpty { configureRemoteCommands() }
        updateRemoteCommands()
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

    private func load(_ track: Track, promotedPlayer: AVQueuePlayer? = nil, promotionRate: Float? = nil,
                      adoptedItem: (url: URL, item: AVPlayerItem)? = nil) {
        streamResolution?.cancel()
        streamResolution = nil
        if adoptedItem == nil, urls[track.id] == nil, let sourceQueue, let song = sourceQueue.songs[track.id] {
            streamResolution = Task { [weak self] in
                do {
                    let url = try await sourceQueue.source.stream(song, manifest: sourceQueue.manifest,
                                                                  quality: sourceQueue.quality)
                    guard !Task.isCancelled, let self, self.queue.contains(track) else { return }
                    self.streamResolution = nil
                    self.urls[track.id] = url
                    self.load(track)
                } catch {
                    if !Task.isCancelled { self?.errorMessage = error.localizedDescription }
                }
            }
            return
        }
        guard let url = adoptedItem?.url ?? urls[track.id],
              adoptedItem != nil || (url.isFileURL ? FileManager.default.fileExists(atPath: url.path) : url.scheme == "https") else {
            errorMessage = "The file for \(track.title) is missing. Import it again from Files."
            return
        }
        if let oldID = current?.id, oldID != track.id, sourceQueue?.songs[oldID] != nil {
            urls.removeValue(forKey: oldID)
        }

        replay.flush()
        clearItemObservers()
        clearPreload()
        clearRateRecovery()
        if promotedPlayer != nil { engine.pause() }
        cancelCrossfade()
        if let promotedPlayer {
            if let timer { engine.removeTimeObserver(timer) }
            playbackObserver = nil
            currentItemObserver = nil
            engine.pause()
            engine.removeAllItems()
            engine = promotedPlayer
            observeEngine()
        }
        let item = adoptedItem?.item ?? promotedPlayer?.currentItem ?? AVPlayerItem(url: url)
        current = track
        listenStarted = nil
        listenPosition = nil
        listenedSeconds = 0
        listenSubmitted = false
        artwork = nil
        canvasURL = sourceQueue?.songs[track.id]?.canvas
        lyrics = nil
        audioDetails = nil
        duration = 0
        elapsed = 0
        skippingSilence = false
        if promotedPlayer == nil && adoptedItem == nil {
            item.audioTimePitchAlgorithm = .spectral
            if !url.isFileURL { applyStreamQuality(to: item) }
            else { configureEqualizer(for: item) }
            engine.pause()
            engine.removeAllItems()
            engine.insert(item, after: nil)
        }
        engine.volume = sleepGain
        engine.defaultRate = playbackSpeed
        if let promotionRate, promotionRate != playbackSpeed {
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
                guard let self else { return }
                self.adoptPreloadedItem()
                guard self.engine.currentItem.map(ObjectIdentifier.init) == itemID,
                      self.preloaded == nil else { return }
                if self.sleepAfterTrack {
                    self.pause()
                    self.cancelSleepTimer()
                    self.seek(to: 0)
                } else if self.repeatMode == .one || (self.repeatMode == .all && self.queue.count == 1) {
                    if let track = self.current { self.load(track) }
                } else if self.crossfade != nil {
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
        if adoptedItem == nil { play() } else { readPlaybackState() }
        prepareMix()
        updatePreload()
        prepareSilence()
        audioDetailsTask = Task { [weak self] in
            let details = await AudioDetails.read(url, asset: item.asset)
            guard !Task.isCancelled else { return }
            self?.audioDetails = details
        }
        let suppliedArtwork = sourceQueue?.songs[track.id]?.artwork
        artworkTask = Task { [weak self] in
            let cover = if let suppliedArtwork { await Self.loadRemoteArtwork(suppliedArtwork) } else { nil as UIImage? }
            var image = cover
            if image == nil { image = await Self.loadArtwork(for: item.asset) }
            guard let image,
                  !Task.isCancelled, let self else { return }
            self.artwork = image
            self.artworkColor = Self.color(from: image)
            self.publishNowPlaying()
        }
        lyricsTask = Task { [weak self] in
            guard let lyrics = await SongLyrics.embedded(in: item.asset),
                  !Task.isCancelled else { return }
            self?.lyrics = lyrics
        }
    }

    private func clearPreload() {
        engine.actionAtItemEnd = .pause
        if let preloaded, engine.currentItem !== preloaded.item, engine.items().contains(preloaded.item) {
            engine.remove(preloaded.item)
        }
        preloaded = nil
    }

    private func updatePreload() {
        if !automixEnabled, crossfadeSeconds == 0, !sleepAfterTrack, repeatMode != .one,
           let next = adjacent(offset: 1), let currentItem = engine.currentItem,
           let url = urls[next.id], url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
            if preloaded?.track.id == next.id { return }
            clearPreload()
            let item = AVPlayerItem(url: url)
            item.audioTimePitchAlgorithm = .spectral
            configureEqualizer(for: item)
            guard engine.canInsert(item, after: currentItem) else { return }
            engine.insert(item, after: currentItem)
            preloaded = (next, url, item)
            engine.actionAtItemEnd = .advance
        } else {
            clearPreload()
        }
    }

    private func adoptPreloadedItem() {
        guard let preloaded, engine.currentItem === preloaded.item else { return }
        self.preloaded = nil
        load(preloaded.track, adoptedItem: (preloaded.url, preloaded.item))
    }

    private func clearItemObservers() {
        itemObserver = nil
        artworkTask?.cancel()
        artworkTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        audioDetailsTask?.cancel()
        audioDetailsTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        silentRanges = []
        skippingSilence = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        endObserver = nil
        stallObserver = nil
    }

    private func updateCrossfade() {
        if let recovery = rateRecovery {
            let fraction = min(1, max(0, (elapsed - recovery.start) / 2))
            let rate = recovery.initial + Float(fraction) * (playbackSpeed - recovery.initial)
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
            engine.volume = Float(cos(fraction * .pi / 2)) * sleepGain
            fade.player.volume = Float(sin(fraction * .pi / 2)) * sleepGain
            if fraction >= 1 { finishCrossfade() }
            return
        }

        let smart = mixPlan
        let seconds = smart != nil ? max(6, Double(crossfadeSeconds)) : Double(crossfadeSeconds)
        let window = min(seconds * Double(playbackSpeed), duration / 2)
        let remaining = duration - elapsed
        guard repeatMode != .one, !sleepAfterTrack, !attemptedCrossfade, !isStreaming, engine.timeControlStatus == .playing,
              window > 0, remaining > 0.25, remaining <= window,
              let track = adjacent(offset: 1), let url = urls[track.id],
              url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return }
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
            self.configureEqualizer(for: incomingItem)
            let incoming = AVQueuePlayer(items: [incomingItem])
            incoming.actionAtItemEnd = .pause
            incoming.volume = 0
            incoming.defaultRate = self.playbackSpeed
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
                incoming.defaultRate = PlaybackRules.speed(self.playbackSpeed * Float(pair.incomingRate))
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
            fade.player.volume = sleepGain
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
        engine.volume = sleepGain
    }

    private func prepareMix() {
        beatTask?.cancel()
        mixPlan = nil
        guard automixEnabled, repeatMode != .one, !sleepAfterTrack, let track = current, let next = adjacent(offset: 1),
              let outgoing = urls[track.id], outgoing.isFileURL,
              let incoming = urls[next.id], incoming.isFileURL else { return }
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

    private func prepareSilence() {
        silenceTask?.cancel()
        silentRanges = []
        guard skipSilenceEnabled, let current, let url = urls[current.id], url.isFileURL else { return }
        silenceTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) { SilenceAnalysis.ranges(in: url) }
            let ranges = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, self?.current?.id == current.id else { return }
            self?.silentRanges = ranges
        }
    }

    private func skipSilenceIfNeeded() {
        guard skipSilenceEnabled, !skippingSilence, crossfade == nil, !attemptedCrossfade,
              engine.timeControlStatus == .playing,
              let item = engine.currentItem,
              let target = PlaybackRules.nextSilence(after: elapsed, in: silentRanges),
              target < duration - 0.15 else { return }
        skippingSilence = true
        listenPosition = nil
        engine.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, self.engine.currentItem === item else { return }
                self.skippingSilence = false
                self.listenPosition = nil
                self.publishNowPlaying()
            }
        }
    }

    private func clearRateRecovery() {
        guard rateRecovery != nil else { return }
        rateRecovery = nil
        engine.defaultRate = playbackSpeed
        if engine.timeControlStatus == .playing { engine.rate = playbackSpeed }
    }

    private var currentQueueIndex: Int? {
        guard let current else { return nil }
        return queue.firstIndex(where: { $0.id == current.id })
    }

    private func adjacent(offset: Int) -> Track? {
        guard let index = currentQueueIndex,
              let target = PlaybackRules.adjacentIndex(from: index, offset: offset, count: queue.count,
                                                       wraps: repeatMode == .all) else { return nil }
        return queue[target]
    }

    private func readPosition() {
        adoptPreloadedItem()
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
        guard current != nil else { return }
        isPlaying = engine.timeControlStatus != .paused
        publishNowPlaying()
    }

    private func measureListen() {
        guard engine.timeControlStatus == .playing,
              let current, !isStreaming, duration > 0 else {
            listenPosition = nil
            return
        }
        let step = elapsed - (listenPosition ?? elapsed)
        listenPosition = elapsed
        if listenStarted == nil {
            listenStarted = Date()
            lastFM.nowPlaying(track: current, duration: duration)
        }
        let validStep = step > 0 && step <= 0.75
        let seconds = validStep ? step / Double(max(0.5, engine.rate)) : 0
        listenedSeconds += seconds
        let qualifying = !listenSubmitted && listenedSeconds >= min(duration / 2, 240)
        if seconds > 0 || qualifying {
            replay.add(track: current, played: seconds, content: validStep ? step : 0,
                       at: elapsed, countedPlay: qualifying)
        }
        if qualifying, let start = listenStarted {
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
              let data = try? await item.load(.dataValue) else { return nil }
        return image(from: data)
    }

    private static func loadRemoteArtwork(_ url: URL) async -> UIImage? {
        let request = URLRequest(url: url, timeoutInterval: 12)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(for: request),
              response.url?.scheme?.lowercased() == "https",
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= 5_000_000 else { return nil }
        do {
            var data = Data()
            for try await byte in bytes {
                guard data.count < 5_000_000 else { return nil }
                data.append(byte)
            }
            return image(from: data)
        } catch { return nil }
    }

    private static func image(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                  kCGImageSourceCreateThumbnailWithTransform as String: true,
                  kCGImageSourceThumbnailMaxPixelSize as String: 720
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    private static let colorContext = CIContext(options: [.cacheIntermediates: false])

    private static func color(from artwork: UIImage) -> Color {
        guard let cover = artwork.cgImage else { return .pink }
        let image = CIImage(cgImage: cover)
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = image.extent
        guard let output = filter.outputImage else { return .pink }
        var rgba = [UInt8](repeating: 0, count: 4)
        colorContext.render(output, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        guard rgba[3] > 0 else { return .pink }
        return Color(red: Double(rgba[0]) / 255, green: Double(rgba[1]) / 255, blue: Double(rgba[2]) / 255)
    }

    private func updateRemoteCommands() {
        let advance = current != nil && adjacent(offset: 1) != nil
        let goBack = current != nil && (adjacent(offset: -1) != nil || elapsed > 3)
        if canAdvance != advance { canAdvance = advance }
        if canGoBack != goBack { canGoBack = goBack }
        guard !remoteTargets.isEmpty else { return }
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
