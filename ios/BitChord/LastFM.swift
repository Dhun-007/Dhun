import CryptoKit
import Security
import SwiftUI

@MainActor
final class LastFM: ObservableObject {
    struct Account: Codable {
        let apiKey: String
        let secret: String
        let session: String
        let username: String
    }

    struct Attempt {
        let apiKey: String
        let secret: String
        let token: String
        var authorizationURL: URL {
            var url = URLComponents(string: "https://www.last.fm/api/auth/")!
            url.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                              URLQueryItem(name: "token", value: token)]
            return url.url!
        }
    }

    @Published private(set) var username: String?
    @Published private(set) var status: String?
    private var account: Account?
    var connected: Bool { account != nil }
    private lazy var outbox = ScrobbleOutbox(name: "lastfm", submit: { [weak self] entry in
        guard let self else { return .reconnect }
        return await self.deliver(entry)
    }, report: { [weak self] in self?.status = $0 })

    init() {
        var query = Self.keychain
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            account = try? JSONDecoder().decode(Account.self, from: data)
            username = account?.username
        }
    }

    func begin(key: String, secret: String) async throws -> Attempt {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [key, secret].allSatisfy({ $0.range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil })
        else { throw ServiceError.credentials }
        struct Token: Decodable { let token: String }
        let data = try await call("auth.getToken", apiKey: key, secret: secret)
        let response = try JSONDecoder().decode(Token.self, from: data)
        return Attempt(apiKey: key, secret: secret, token: response.token)
    }

    func finish(_ attempt: Attempt) async throws {
        struct Result: Decodable {
            struct Session: Decodable { let name: String; let key: String }
            let session: Session
        }
        let data = try await call("auth.getSession", apiKey: attempt.apiKey, secret: attempt.secret,
                                  parameters: ["token": attempt.token])
        let session = try JSONDecoder().decode(Result.self, from: data).session
        let updated = Account(apiKey: attempt.apiKey, secret: attempt.secret,
                              session: session.key, username: session.name)
        let value = try JSONEncoder().encode(updated)
        let dataKey = kSecValueData as String
        var result = SecItemUpdate(Self.keychain as CFDictionary, [dataKey: value] as CFDictionary)
        if result == errSecItemNotFound {
            var entry = Self.keychain
            entry[dataKey] = value
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            result = SecItemAdd(entry as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ServiceError.keychain }
        account = updated
        username = updated.username
        status = nil
        retryPending()
    }

    func disconnect() throws {
        let result = SecItemDelete(Self.keychain as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw ServiceError.keychain }
        account = nil
        username = nil
        status = nil
        outbox.setOwner(nil)
    }

    func retryPending() {
        guard let account else { return }
        let owner = ScrobbleOutbox.identity(account.apiKey + ":" + account.username.lowercased())
        outbox.setOwner(owner)
    }

    func scrobble(track: Track, startedAt: Date, duration: Double) {
        guard account != nil, track.titleFromMetadata == true,
              let artist = track.artist, !artist.isEmpty, duration.isFinite, duration > 30 else { return }
        outbox.enqueue(PendingScrobble(title: track.title, artist: artist, album: track.album,
                                      startedAt: startedAt, duration: duration))
    }

    func nowPlaying(track: Track, duration: Double) {
        guard let account, track.titleFromMetadata == true,
              let artist = track.artist, !artist.isEmpty, duration.isFinite, duration > 30 else { return }
        let request = parameters(sk: account.session, title: track.title, artist: artist, album: track.album, duration: duration)
        Task {
            _ = try? await call("track.updateNowPlaying", apiKey: account.apiKey, secret: account.secret,
                                parameters: request)
        }
    }

    private func deliver(_ entry: PendingScrobble) async -> ScrobbleOutbox.Result {
        guard let account, let duration = entry.duration else { return .reconnect }
        var values = parameters(sk: account.session, title: entry.title, artist: entry.artist,
                                album: entry.album, duration: duration)
        values["timestamp"] = String(Int(entry.startedAt.timeIntervalSince1970))
        do {
            let data = try await call("track.scrobble", apiKey: account.apiKey, secret: account.secret, parameters: values)
            struct Submission: Decodable {
                struct Scrobbles: Decodable {
                    struct Counts: Decodable { let accepted: Int }
                    let counts: Counts
                    enum CodingKeys: String, CodingKey { case counts = "@attr" }
                }
                let scrobbles: Scrobbles
            }
            let accepted = try JSONDecoder().decode(Submission.self, from: data).scrobbles.counts.accepted
            return accepted == 1 ? .done("Last scrobble accepted.") : .discard("Last.fm ignored this scrobble.")
        } catch ServiceError.session {
            return .reconnect
        } catch ServiceError.rejected {
            return .discard("Last.fm rejected this scrobble.")
        } catch {
            return .retry
        }
    }

    private func parameters(sk: String, title: String, artist: String, album: String?, duration: Double) -> [String: String] {
        var values = ["sk": sk, "artist": artist, "track": title, "duration": String(Int(min(duration, 86400)))]
        if let album { values["album"] = album }
        return values
    }
    static func signature(parameters: [String: String], secret: String) -> String {
        let joined = parameters.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined()
        return Insecure.MD5.hash(data: Data((joined + secret).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func call(_ method: String, apiKey: String, secret: String,
                      parameters: [String: String] = [:]) async throws -> Data {
        var values = parameters
        values["method"] = method
        values["api_key"] = apiKey
        values["api_sig"] = Self.signature(parameters: values, secret: secret)
        values["format"] = "json"
        var request = URLRequest(url: URL(string: "https://ws.audioscrobbler.com/2.0/")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let ordinary = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(values.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: ordinary) ?? "")
        }.joined(separator: "&").utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        struct Failure: Decodable { let error: Int }
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            switch failure.error {
            case 9: throw ServiceError.session
            case 14: throw ServiceError.authorization
            case 15: throw ServiceError.expired
            case 8, 11, 16, 29: throw ServiceError.unavailable
            default: throw ServiceError.rejected
            }
        }
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw ServiceError.unavailable }
        if code == 429 || code >= 500 { throw ServiceError.unavailable }
        if code == 401 || code == 403 { throw ServiceError.session }
        if !(200..<300).contains(code) { throw ServiceError.rejected }
        return data
    }

    private static let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "fm.last.BitChord",
        kSecAttrAccount as String: "account"
    ]

    private enum ServiceError: LocalizedError {
        case credentials, authorization, expired, session, unavailable, rejected, keychain
        var errorDescription: String? {
            switch self {
            case .credentials: return "Enter your Last.fm API key and shared secret."
            case .authorization: return "Allow access in your browser, then tap Finish connecting."
            case .expired: return "This authorization expired. Start a new connection."
            case .session: return "Your Last.fm session is no longer valid. Disconnect and connect again."
            case .unavailable: return "Last.fm could not complete the request."
            case .rejected: return "Last.fm rejected the request. Check your account settings and API credentials."
            case .keychain: return "The iPhone Keychain could not update the Last.fm account."
            }
        }
    }
}

struct LastFMView: View {
    @ObservedObject var service: LastFM
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var secret = ""
    @State private var attempt: LastFM.Attempt?
    @State private var working = false
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                if let username = service.username {
                    Text(username)
                    Button("Disconnect", role: .destructive) {
                        do { try service.disconnect(); status = nil }
                        catch { status = error.localizedDescription }
                    }
                } else if let attempt {
                    Button("Open Last.fm authorization") { openURL(attempt.authorizationURL) }
                    Button("Finish connecting") { finish(attempt) }.disabled(working)
                    Button("Cancel", role: .cancel) { self.attempt = nil; status = nil }.disabled(working)
                } else {
                    TextField("Last.fm API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Shared secret", text: $secret)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Connect", action: connect).disabled(working || key.isEmpty || secret.isEmpty)
                }
                if working { ProgressView() }
                if let status { Text(status).foregroundStyle(.secondary) }
                if let status = service.status { Text(status).foregroundStyle(.secondary) }
            } footer: {
                Text("Last.fm receives the metadata and start time of qualifying local listens. Your credentials and session are stored in Keychain.")
            }
            Link("Create a Last.fm API account", destination: URL(string: "https://www.last.fm/api/account/create")!)
            Link("Manage connected applications", destination: URL(string: "https://www.last.fm/settings/applications")!)
        }
        .navigationTitle("Last.fm")
    }

    private func connect() {
        let apiKey = key
        let apiSecret = secret
        working = true
        status = nil
        Task {
            defer { working = false }
            do {
                let next = try await service.begin(key: apiKey, secret: apiSecret)
                attempt = next
                key = ""
                secret = ""
                openURL(next.authorizationURL)
            } catch { status = error.localizedDescription }
        }
    }

    private func finish(_ pending: LastFM.Attempt) {
        working = true
        status = nil
        Task {
            defer { working = false }
            do {
                try await service.finish(pending)
                attempt = nil
            } catch { status = error.localizedDescription }
        }
    }
}
