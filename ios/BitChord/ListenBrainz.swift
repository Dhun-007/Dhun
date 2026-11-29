import Security
import SwiftUI

@MainActor
final class ListenBrainz: ObservableObject {
    @Published private(set) var connected: Bool
    @Published private(set) var status: String?
    private var token: String?
    private lazy var outbox = ScrobbleOutbox(name: "listenbrainz", submit: { [weak self] entry in
        guard let self else { return .reconnect }
        return await self.deliver(entry)
    }, report: { [weak self] in self?.status = $0 })

    init() {
        var query = Self.credential
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &value)
        let data = code == errSecSuccess ? value as? Data : nil
        token = data.flatMap { String(data: $0, encoding: .utf8) }
        connected = token != nil
    }

    func connect(_ input: String) async throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[A-Za-z0-9-]{16,128}$"#, options: .regularExpression) != nil else {
            throw ConnectionError.invalidToken
        }
        let request = authorized(path: "validate-token", token: value)
        let (data, response) = try await send(request)
        struct Validation: Decodable { let valid: Bool }
        guard response.statusCode == 200, (try? JSONDecoder().decode(Validation.self, from: data).valid) == true
        else { throw ConnectionError.invalidToken }

        let label = kSecValueData as String
        let secret = Data(value.utf8)
        var result = SecItemUpdate(Self.credential as CFDictionary, [label: secret] as CFDictionary)
        if result == errSecItemNotFound {
            var entry = Self.credential
            entry[label] = secret
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            result = SecItemAdd(entry as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ConnectionError.keychain }
        token = value
        connected = true
        status = nil
        retryPending()
    }

    func disconnect() throws {
        let result = SecItemDelete(Self.credential as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw ConnectionError.keychain }
        token = nil
        connected = false
        status = nil
        outbox.setOwner(nil)
    }

    func retryPending() {
        guard let token else { return }
        outbox.setOwner(ScrobbleOutbox.identity(token))
    }

    func submit(track: Track, startedAt: Date) {
        guard token != nil, let artist = track.artist, !artist.isEmpty else { return }
        outbox.enqueue(PendingScrobble(title: track.title, artist: artist, album: track.album,
                                      startedAt: startedAt, duration: nil))
    }

    private func deliver(_ entry: PendingScrobble) async -> ScrobbleOutbox.Result {
        guard let token else { return .reconnect }
        do {
            var metadata = ["track_name": entry.title, "artist_name": entry.artist]
            if let album = entry.album { metadata["release_name"] = album }
            let body: [String: Any] = [
                // Import accepts listens which were queued while offline.
                "listen_type": entry.attempts == 0 ? "single" : "import",
                "payload": [[
                    "listened_at": Int(entry.startedAt.timeIntervalSince1970),
                    "track_metadata": metadata
                ]]
            ]
            var request = authorized(path: "submit-listens", token: token)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await send(request)
            switch response.statusCode {
            case 200..<300: return .done("Last listen submitted.")
            case 401, 403: return .reconnect
            case 408, 429, 500..<600: return .retry
            default: return .discard("ListenBrainz rejected this listen.")
            }
        } catch {
            return .retry
        }
    }

    private static let credential: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "org.listenbrainz.BitChord",
        kSecAttrAccount as String: "user-token"
    ]

    private func authorized(path: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.listenbrainz.org/1/\(path)")!)
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("BitChord-iOS/0.2 (https://github.com/hgurjar-creater/BitChord)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    private enum ConnectionError: LocalizedError {
        case invalidToken, keychain

        var errorDescription: String? {
            switch self {
            case .invalidToken: return "ListenBrainz did not accept this user token."
            case .keychain: return "The iPhone Keychain could not update the token."
            }
        }
    }
}

struct ListenBrainzView: View {
    @ObservedObject var service: ListenBrainz
    @State private var token = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                if service.connected {
                    Text("Connected")
                    Button("Disconnect", role: .destructive) {
                        do { try service.disconnect() }
                        catch { self.errorMessage = error.localizedDescription }
                    }
                } else {
                    SecureField("ListenBrainz user token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(isConnecting)
                    Button("Connect", action: connect)
                        .disabled(token.isEmpty || isConnecting)
                    if isConnecting { ProgressView() }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
                if let status = service.status { Text(status).foregroundStyle(.secondary) }
            } footer: {
                Text("BitChord sends the title, artist, album, and start time of qualifying local listens to ListenBrainz. The token is stored in the Keychain.")
            }
            Link("Get your ListenBrainz token", destination: URL(string: "https://listenbrainz.org/settings/")!)
        }
        .navigationTitle("ListenBrainz")
    }

    private func connect() {
        let input = token
        isConnecting = true
        errorMessage = nil
        Task {
            defer { isConnecting = false }
            do {
                try await service.connect(input)
                token = ""
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
