import SwiftUI

@MainActor
final class DiscordPresence: ObservableObject {
    enum State { case disconnected, connecting, connected, failed }

    @Published private(set) var state = State.disconnected
    private var pump: Task<Void, Never>?
    private var activity: Update?
    private var sent: Update?

    private struct Update: Equatable {
        let track: Track
        let start: UInt64
        let end: UInt64
    }

    private let appID = (Bundle.main.object(forInfoDictionaryKey: "DiscordApplicationID") as? String)
        .flatMap(UInt64.init) ?? 0

    var available: Bool { appID != 0 && BCDDiscordSDKAvailable() }

    deinit { pump?.cancel() }

    func connect() {
        guard available, state != .connected, state != .connecting else { return }
        state = .connecting
        BCDDiscordConnect(appID)
        pump?.cancel()
        pump = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let result = BCDDiscordPoll()
                switch result {
                case 2:
                    if self.state != .connected {
                        self.sent = nil
                        self.state = .connected
                        self.publish()
                    }
                case -1:
                    self.state = .failed
                    BCDDiscordDisconnect()
                    return
                default:
                    self.state = .connecting
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    func disconnect() {
        pump?.cancel()
        pump = nil
        BCDDiscordDisconnect()
        sent = nil
        state = .disconnected
    }

    func update(track: Track?, elapsed: Double, duration: Double, rate: Float) {
        if let track, rate > 0, duration > 0, elapsed.isFinite, duration.isFinite {
            let interval = Date().timeIntervalSince1970 - elapsed / Double(rate)
            let end = interval + duration / Double(rate)
            let startTime = UInt64(max(0, interval))
            let endTime = UInt64(max(0, end))
            if let previous = activity, previous.track.id == track.id,
               abs(Double(previous.start) - Double(startTime)) < 2,
               abs(Double(previous.end) - Double(endTime)) < 2 { return }
            activity = Update(track: track, start: startTime, end: endTime)
        } else {
            activity = nil
        }
        publish()
    }

    private func publish() {
        guard state == .connected, activity != sent else { return }
        sent = activity
        if let activity {
            BCDDiscordPublish(String(activity.track.title.prefix(128)),
                              String((activity.track.artist ?? "").prefix(128)),
                              activity.start, activity.end)
        } else {
            BCDDiscordClear()
        }
    }
}

struct DiscordPresenceView: View {
    @ObservedObject var service: DiscordPresence
    @ObservedObject var player: LocalPlayer

    var body: some View {
        Form {
            Section("Rich Presence") {
                if !service.available {
                    Text("To link Discord, build BitChord with an approved Discord Social SDK application.")
                        .foregroundStyle(.secondary)
                } else {
                    switch service.state {
                    case .disconnected:
                        Button("Connect Discord", action: service.connect)
                    case .connecting:
                        ProgressView("Connecting…")
                        Button("Cancel", role: .cancel, action: service.disconnect)
                    case .connected:
                        Text("Connected")
                        Button("Disconnect", role: .destructive, action: service.disconnect)
                    case .failed:
                        Text("Discord could not connect.")
                        Button("Retry", action: service.connect)
                    }
                }
            }
            if let track = player.current {
                ShareLink(item: "Listening to \(track.title)\(track.artist.map { " by " + $0 } ?? "") in BitChord") {
                    Label("Share current track", systemImage: "square.and.arrow.up")
                }
            }
            Link("Open Discord", destination: URL(string: "https://discord.com/channels/@me")!)
        }
        .navigationTitle("Discord")
    }
}
