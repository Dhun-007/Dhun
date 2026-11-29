import Foundation
import SwiftUI

@MainActor
final class ListenTogether: ObservableObject {
    @Published private(set) var code: String?
    @Published private(set) var members: [RoomMember] = []
    @Published private(set) var queue: RoomQueue?
    @Published private(set) var playback: RoomPlayback?
    @Published private(set) var connected = false
    @Published private(set) var joining = false
    @Published private(set) var hostOnly = false
    @Published var status: String?

    var isHost: Bool { members.first { $0.id == identityID }?.isHost == true }
    var canControl: Bool { connected && (!hostOnly || isHost) }

    private struct Membership: Decodable {
        let code: String
        let token: String
        let you: RoomMember
        let party: RoomSnapshot
    }

    private struct Identity: Encodable { let userId: String; let deviceId: String; let displayName: String }
    private struct Ping: Encodable { let type = "ping"; let clientMs: Int64 }
    private struct Clock: Decodable { let serverMs: Int64 }

    private let session: URLSession
    private var membership: Membership?
    private var identityID: String?
    private var server: URL?
    private var socket: URLSessionWebSocketTask?
    private var listener: Task<Void, Never>?
    private var pings: Task<Void, Never>?
    private var clockOffset: Double = 0
    private var bestRoundTrip = Double.infinity

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 18
        session = URLSession(configuration: config)
    }

    deinit {
        socket?.cancel(with: .goingAway, reason: nil)
        listener?.cancel()
        pings?.cancel()
        session.invalidateAndCancel()
    }

    static let defaultServer = "https://bitchord-listen-together.onrender.com"

    func join(server raw: String, code input: String?, name: String) async {
        guard !joining, code == nil else { return }
        joining = true
        status = nil
        defer { joining = false }

        do {
            let base = try Self.parseServer(raw)
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf8.count <= 80 else { throw RoomError.invalidName }
            let code = input?.uppercased().filter { !$0.isWhitespace }
            if let code, code.range(of: #"^[A-Z0-9]{6}$"#, options: .regularExpression) == nil {
                throw RoomError.invalidCode
            }
            let key = "listenTogetherPseudonym"
            let pseudonym = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
            UserDefaults.standard.set(pseudonym, forKey: key)
            let path = code.map { "/api/parties/\($0)/join" } ?? "/api/parties"
            var request = makeRequest(base: base, path: path)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(Identity(userId: pseudonym, deviceId: pseudonym,
                                                                 displayName: name))
            let data = try await requestData(request)
            let result = try JSONDecoder().decode(Membership.self, from: data)
            try Task.checkCancellation()
            guard result.code.range(of: #"^[A-Z0-9]{6}$"#, options: .regularExpression) != nil else {
                throw RoomError.server
            }
            membership = result
            identityID = result.you.id
            self.code = result.code
            server = base
            install(result.party)
            let start = Self.now()
            if let clockData = try? await requestData(makeRequest(base: base, path: "/api/time")),
               let time = try? JSONDecoder().decode(Clock.self, from: clockData) {
                sampleClock(echo: start, server: time.serverMs)
            }
            guard !Task.isCancelled, membership?.token == result.token else { return }
            openSocket()
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    func control(_ command: RoomControl) async {
        guard canControl, let socket else { return }
        do { try await send(command, to: socket) }
        catch { status = "The room command could not be sent." }
    }

    func leave() async {
        let request: URLRequest? = membership.flatMap { current in
            server.map { base in
                var request = makeRequest(base: base, path: "/api/parties/\(current.code)/leave", token: current.token)
                request.httpMethod = "POST"
                return request
            }
        }
        reset()
        if let request { _ = try? await requestData(request) }
    }

    func position() -> TimeInterval {
        playback?.position(at: Double(Self.now()) + clockOffset) ?? 0
    }

    func delayUntilAnchor() -> Double {
        guard let playback, playback.isPlaying else { return 0 }
        return max(0, min(5, (Double(playback.anchorMs) - Double(Self.now()) - clockOffset) / 1000))
    }

    private func openSocket() {
        guard let membership, let server else { return }
        socket?.cancel(with: .goingAway, reason: nil)
        pings?.cancel()
        var request = makeRequest(base: server, path: "/ws/parties/\(membership.code)", token: membership.token)
        var url = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        url.scheme = "wss"
        request.url = url.url
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 256 * 1024
        self.socket = socket
        socket.resume()
        pings = Task { [weak self, weak socket] in
            for interval in [0, 2, 8] {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, let socket else { return }
                try? await self.send(Ping(clientMs: Self.now()), to: socket)
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let socket else { return }
                try? await self.send(Ping(clientMs: Self.now()), to: socket)
            }
        }
        listener = Task { [weak self, weak socket] in
            guard let socket else { return }
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard let self, self.socket === socket else { return }
                    self.receive(message, from: socket)
                }
            } catch {
                guard !Task.isCancelled, let self, self.socket === socket else { return }
                self.connected = false
                self.status = "Room connection lost. Reconnect or leave the room."
                self.pings?.cancel()
            }
        }
    }

    func reconnect() {
        guard !connected, membership != nil else { return }
        status = nil
        openSocket()
    }

    private func receive(_ message: URLSessionWebSocketTask.Message, from socket: URLSessionWebSocketTask) {
        let data: Data
        switch message {
        case .data(let bytes): data = bytes
        case .string(let string): data = Data(string.utf8)
        @unknown default: return
        }
        guard let frame = try? JSONDecoder().decode(RoomFrame.self, from: data) else { return }
        switch frame.type {
        case "welcome":
            if let party = frame.party { install(party) }
            connected = true
            status = nil
        case "state":
            if let state = frame.playback, state.seq > (playback?.seq ?? -1) {
                playback = state
            }
            if let state = frame.playback, state.seq >= (playback?.seq ?? -1),
               let queue = queue, let remoteQueue = try? JSONDecoder().decode(QueueReference.self, from: data),
               remoteQueue.playback.queueSeq != queue.seq {
                Task { try? await socket.send(.string("{\"type\":\"syncQueue\"}")) }
            }
        case "members":
            if let members = frame.members { self.members = members }
            if let hostOnly = frame.hostOnlyControl { self.hostOnly = hostOnly }
        case "queue":
            if let queue = frame.queue, queue.seq >= (self.queue?.seq ?? -1) { self.queue = queue }
        case "pong":
            if let echo = frame.clientMs, let server = frame.serverMs { sampleClock(echo: echo, server: server) }
        case "error":
            status = frame.message ?? "The server rejected the room command."
        case "bye":
            reset()
            status = frame.reason == "kicked" ? "The host removed you from the room." : "You left the room."
        default: break
        }
    }

    private struct QueueReference: Decodable {
        struct Revision: Decodable { let queueSeq: Int64 }
        let playback: Revision
    }

    private func install(_ party: RoomSnapshot) {
        members = party.members ?? []
        playback = party.playback
        queue = party.queue
        hostOnly = party.hostOnlyControl ?? false
    }

    private func reset() {
        listener?.cancel()
        pings?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        membership = nil
        identityID = nil
        server = nil
        code = nil
        queue = nil
        connected = false
        playback = nil
        members = []
        hostOnly = false
        status = nil
        clockOffset = 0
        bestRoundTrip = .infinity
    }

    static func parseServer(_ raw: String) throws -> URL {
        guard let url = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path == "" || url.path == "/", let result = url.url else { throw RoomError.invalidServer }
        return result
    }

    private func makeRequest(base: URL, path: String, token: String? = nil) -> URLRequest {
        var target = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        target.path = path
        var request = URLRequest(url: target.url!)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func requestData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw RoomError.server }
        switch status {
        case 200..<300: return data
        case 404: throw RoomError.missing
        case 409: throw RoomError.full
        default: throw RoomError.server
        }
    }

    private func send<T: Encodable>(_ command: T, to socket: URLSessionWebSocketTask) async throws {
        let data = try JSONEncoder().encode(command)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func sampleClock(echo: Int64, server: Int64) {
        let roundTrip = Double(Self.now()) - Double(echo)
        guard (0...5000).contains(roundTrip), roundTrip < bestRoundTrip else { return }
        clockOffset = Double(server) - Double(echo) - roundTrip / 2
        bestRoundTrip = roundTrip
    }

    private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private enum RoomError: LocalizedError {
        case invalidServer, invalidName, invalidCode, missing, full, server
        var errorDescription: String? {
            switch self {
            case .invalidServer: return "Enter the HTTPS address of a BitChord room server."
            case .invalidName: return "Enter a display name under 80 bytes."
            case .invalidCode: return "Enter a six-character room code."
            case .missing: return "Room not found."
            case .full: return "The room is full."
            case .server: return "The room server could not complete the request."
            }
        }
    }
}
