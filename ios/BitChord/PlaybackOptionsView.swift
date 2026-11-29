import AVFoundation
import SwiftUI

struct PlaybackOptionsView: View {
    @ObservedObject var player: LocalPlayer
    @State private var customMinutes = 90
    @AppStorage("animatedArtwork") private var animatedArtwork = true
    @AppStorage("onlineAnimatedArtwork") private var onlineAnimatedArtwork = false

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Speed", selection: Binding(get: { player.playbackSpeed }, set: player.setPlaybackSpeed)) {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { speed in
                        Text("\(speed, format: .number)×").tag(speed)
                    }
                }
                Toggle("Skip silence", isOn: Binding(get: { player.skipSilenceEnabled }, set: player.setSkipSilence))
                Toggle("Shuffle", isOn: Binding(get: { player.shuffleEnabled }, set: player.setShuffle))
                Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: player.setRepeat)) {
                    ForEach(RepeatMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                }
                Stepper(value: Binding(get: { player.crossfadeSeconds }, set: player.setCrossfade), in: 0...12) {
                    Text(player.crossfadeSeconds == 0
                         ? "Crossfade off" : "Crossfade \(player.crossfadeSeconds) seconds")
                }
                Toggle("Automix (beta)", isOn: Binding(get: { player.automixEnabled }, set: player.setAutomix))
            }

            Section("Sleep timer") {
                if let seconds = player.sleepSecondsRemaining {
                    LabeledContent("Time left", value: String(format: "%d:%02d:%02d",
                                                            seconds / 3600, seconds / 60 % 60, seconds % 60))
                } else if player.sleepAfterTrack {
                    Text("Stops after this track").foregroundStyle(.secondary)
                }
                Menu("Start sleep timer", systemImage: "moon") {
                    ForEach([15, 30, 45, 60], id: \.self) { minutes in
                        Button("\(minutes) minutes") { player.startSleepTimer(minutes: minutes) }
                    }
                    Button("End of track", action: player.sleepWhenTrackEnds).disabled(player.current == nil)
                }
                Stepper("Custom duration \(customMinutes) minutes", value: $customMinutes, in: 5...720, step: 5)
                Button("Start \(customMinutes)-minute timer") { player.startSleepTimer(minutes: customMinutes) }
                Toggle("30-second fade-out", isOn: Binding(get: { player.sleepFadeEnabled }, set: player.setSleepFade))
                if player.sleepAfterTrack || player.sleepSecondsRemaining != nil {
                    Button("Cancel sleep timer", role: .cancel, action: player.cancelSleepTimer)
                }
            }

            Section {
                Picker("All networks", selection: Binding(get: { player.streamQuality },
                                                         set: { player.setStreamQuality($0, cellular: false) })) {
                    ForEach(StreamQuality.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Cellular and metered", selection: Binding(get: { player.cellularQuality },
                                                                 set: { player.setStreamQuality($0, cellular: true) })) {
                    ForEach(StreamQuality.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Direct stream quality")
            } footer: {
                Text("These limits apply to adaptive streams. The metered limit can lower the all-network limit.")
            }

            Section("Artwork") {
                Toggle("Animate cover artwork", isOn: $animatedArtwork)
                Toggle("Load motion artwork from sources", isOn: $onlineAnimatedArtwork)
                    .disabled(!animatedArtwork)
            }

            Section {
                Toggle("Equalizer", isOn: Binding(
                    get: { player.equalizer.enabled },
                    set: { enabled in
                        var value = player.equalizer
                        value.enabled = enabled
                        player.setEqualizer(value)
                    }
                ))
                if player.equalizer.enabled {
                    Menu("Equalizer presets", systemImage: "slider.horizontal.3") {
                        Button("Flat") { player.setEqualizer(.init(enabled: true)) }
                        Button("Bass boost") { player.setEqualizer(.init(enabled: true, bass: 5)) }
                        Button("Vocals") { player.setEqualizer(.init(enabled: true, bass: -2, mid: 4)) }
                        Button("Treble boost") { player.setEqualizer(.init(enabled: true, treble: 5)) }
                    }
                    equalizerBand("Bass", band: \.bass)
                    equalizerBand("Mid", band: \.mid)
                    equalizerBand("Treble", band: \.treble)
                }
            } footer: {
                Text("The equalizer applies to supported local audio files.")
            }

            if player.current != nil {
                Section("Stats for nerds") {
                    if let details = player.audioDetails {
                        if let codec = details.codec { LabeledContent("Source codec", value: codec) }
                        if let rate = details.sampleRate {
                            LabeledContent("Source sample rate", value: "\((rate / 1000).formatted()) kHz")
                        }
                        if let bits = details.bitDepth { LabeledContent("Source bit depth", value: "\(bits) bits") }
                        if let channels = details.channels { LabeledContent("Source channels", value: "\(channels)") }
                        if let bitrate = details.bitrate {
                            LabeledContent("Estimated source bitrate", value: "\(Int(bitrate / 1000)) kbps")
                        }
                    } else {
                        Text("Format details unavailable").foregroundStyle(.secondary)
                    }
                    let session = AVAudioSession.sharedInstance()
                    let output = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
                    if !output.isEmpty && player.isPlaying {
                        LabeledContent("Output route", value: output)
                        if session.sampleRate > 0 {
                            LabeledContent("Output sample rate", value: "\((session.sampleRate / 1_000).formatted()) kHz")
                        }
                    }
                }
            }
        }
        .navigationTitle("Playback")
    }

    private func equalizerBand(_ label: String, band: WritableKeyPath<EqualizerSettings, Double>) -> some View {
        Stepper(value: Binding(
            get: { player.equalizer[keyPath: band] },
            set: { gain in
                var value = player.equalizer
                value[keyPath: band] = gain
                player.setEqualizer(value)
            }
        ), in: -12...12, step: 1) {
            LabeledContent(label, value: "\(player.equalizer[keyPath: band].formatted(.number.sign(strategy: .always()))) dB")
        }
    }
}

struct UpcomingQueueView: View {
    @ObservedObject var player: LocalPlayer
    @Environment(\.editMode) private var editMode
    @State private var selection: Set<UUID> = []
    @State private var undoQueue: [Track]?

    var body: some View {
        List(selection: $selection) {
            if player.upcoming.isEmpty {
                ContentUnavailableView("Queue is empty", systemImage: "text.line.first.and.arrowtriangle.forward")
            } else {
                ForEach(player.upcoming) { track in
                    if editMode?.wrappedValue.isEditing == true {
                        row(track).tag(track.id)
                    } else {
                        Button { player.select(track) } label: { row(track) }
                            .foregroundStyle(.primary)
                            .swipeActions {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    remove([track.id])
                                }
                            }
                    }
                }
                .onMove { from, to in
                    var ordered = player.upcoming
                    undoQueue = ordered
                    ordered.move(fromOffsets: from, toOffset: to)
                    player.setUpcoming(ordered)
                }
            }
        }
        .navigationTitle("Up Next")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let undoQueue {
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        player.setUpcoming(undoQueue)
                        self.undoQueue = nil
                        selection.removeAll()
                    }
                    .labelStyle(.iconOnly)
                }
                if editMode?.wrappedValue.isEditing == true && !selection.isEmpty {
                    Button("Remove selected", systemImage: "trash") { remove(selection) }
                        .labelStyle(.iconOnly)
                }
                EditButton()
            }
        }
        .onChange(of: player.current?.id) { _, _ in
            undoQueue = nil
            selection.removeAll()
        }
    }

    private func row(_ track: Track) -> some View {
        VStack(alignment: .leading) {
            Text(track.title)
            if !track.subtitle.isEmpty {
                Text(track.subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func remove(_ ids: Set<UUID>) {
        undoQueue = player.upcoming
        player.setUpcoming(player.upcoming.filter { !ids.contains($0.id) })
        selection.subtract(ids)
    }
}
