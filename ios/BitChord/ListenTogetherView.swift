import SwiftUI

struct ListenTogetherView: View {
    let stopLocalPlayer: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var room = ListenTogether()
    @State private var server = ListenTogether.defaultServer
    @State private var name = ""
    @State private var roomCode = ""
    @State private var videoLink = ""
    @State private var following = false
    @State private var playerTime: Double?
    @State private var playerError: String?
    @State private var joinTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            if following, room.connected, let video = room.playback?.track?.video, scenePhase == .active {
                RoomYouTubePlayer(video: video, command: playbackCommand, report: report)
                    .id(video.id)
                    .frame(height: 220)
            }
            List {
                if let code = room.code {
                    connectedRoom(code)
                } else {
                    joinForm
                }
                if let text = room.status { Text(text).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Listen Together")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: room.playback?.track?.id) { _, _ in playerTime = nil; playerError = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { following = false; playerTime = nil }
        }
        .onDisappear {
            joinTask?.cancel()
            Task { await room.leave() }
        }
    }

    private var joinForm: some View {
        Section {
            TextField("Display name", text: $name).textContentType(.nickname)
            TextField("Room code", text: $roomCode).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Join room", systemImage: "person.2") { join(code: roomCode) }
                .disabled(room.joining || name.isEmpty || roomCode.isEmpty)
            Button("Create room", systemImage: "plus") { join(code: nil) }
                .disabled(room.joining || name.isEmpty)
            TextField("Room server", text: $server)
                .keyboardType(.URL).textContentType(.URL)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .disabled(room.joining)
            if room.joining { ProgressView("Connecting…") }
        } footer: {
            Text("Use the same BitChord server as your room. Your display name and a device pseudonym are shared with that server.")
        }
    }

    @ViewBuilder private func connectedRoom(_ code: String) -> some View {
        Section {
            ShareLink("Share code \(code)", item: code)
            if !room.connected {
                Button("Reconnect") { room.reconnect() }.disabled(room.joining)
            }
            Button("Leave room", role: .destructive) {
                following = false
                Task { await room.leave() }
            }
        }
        if let current = room.playback?.track {
            Section("Now playing") {
                Text(current.title.isEmpty ? current.videoId : current.title)
                if let video = current.video {
                    if following {
                        Button("Stop following playback") { following = false; playerTime = nil }
                        if let playerError { Text(playerError).foregroundStyle(.secondary) }
                    } else {
                        Button("Follow room playback", systemImage: "play.rectangle") {
                            stopLocalPlayer()
                            following = true
                        }
                        .disabled(!room.connected)
                    }
                    Link("Watch on YouTube", destination: video.watchURL)
                } else {
                    Text("This room item has no YouTube video.")
                }
                Button(room.playback?.isPlaying == true ? "Pause room" : "Play room", systemImage: "playpause") {
                    let action = room.playback?.isPlaying == true ? "pause" : "play"
                    send(RoomControl(action: action, positionMs: positionMS(room.position())))
                }
                .disabled(!room.canControl)
                Button("Sync room to my position", systemImage: "arrow.trianglehead.clockwise") {
                    if let playerTime { send(RoomControl(action: "seek", positionMs: positionMS(playerTime))) }
                }
                .disabled(!room.canControl || playerTime == nil)
            }
        }
        Section("Room queue") {
            TextField("Paste a YouTube video link", text: $videoLink)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Set room track") { add(playNext: false) }.disabled(!room.canControl || videoLink.isEmpty)
            Button("Add to queue") { add(playNext: true) }.disabled(!room.canControl || videoLink.isEmpty)
            if let items = room.queue?.items {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    Text(item.title.isEmpty ? item.videoId : item.title)
                }
            }
            HStack {
                Button("Previous", systemImage: "backward.end") { send(RoomControl(action: "previous")) }
                Spacer()
                Button("Next", systemImage: "forward.end") { send(RoomControl(action: "next")) }
            }
            .buttonStyle(.borderless)
            .disabled(!room.canControl)
        }
        Section("Members") {
            ForEach(room.members) { member in
                HStack {
                    Text(member.displayName)
                    Spacer()
                    if member.isHost { Text("Host") }
                    else if !member.connected { Text("Offline") }
                }
            }
            if room.isHost {
                Toggle("Host controls playback", isOn: Binding(
                    get: { room.hostOnly },
                    set: { send(RoomControl(action: "setHostOnlyControl", enabled: $0)) }
                ))
                .disabled(!room.connected)
            }
        }
    }

    private var playbackCommand: RoomYouTubePlayer.Command? {
        guard let playback = room.playback else { return nil }
        return .init(sequence: playback.seq, playing: playback.isPlaying,
                     position: room.position(), delay: room.delayUntilAnchor())
    }

    private func join(code: String?) {
        joinTask?.cancel()
        joinTask = Task { await room.join(server: server, code: code, name: name) }
    }

    private func send(_ control: RoomControl) {
        Task { await room.control(control) }
    }

    private func add(playNext: Bool) {
        guard let id = YouTubeVideo.id(from: videoLink) else {
            room.status = "Paste a valid YouTube video link."
            return
        }
        let track = RoomTrack(videoId: id, title: "YouTube · \(id)", artist: "", durationMs: nil)
        if playNext {
            send(RoomControl(action: "queueAdd", tracks: [track]))
        } else {
            send(RoomControl(action: "setTrack", positionMs: 0, track: track, isPlaying: false))
        }
        videoLink = ""
    }

    private func report(time: Double?, error: String?) {
        if let time, time.isFinite { playerTime = time }
        if let error { playerError = error }
    }

    private func positionMS(_ seconds: Double) -> Int64 {
        Int64(min(max(0, seconds), 86400) * 1000)
    }
}
