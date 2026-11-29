import AuthenticationServices
import CryptoKit
import Foundation
import Security

struct GoogleOAuth {
    struct Attempt {
        let url: URL
        let state: String
        let verifier: String
    }

    struct Session: Decodable {
        let accessToken: String
        let expiresIn: TimeInterval

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
        }
    }

    let clientID = Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthClientID") as? String ?? ""
    let callbackScheme = Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthCallbackScheme") as? String ?? ""
    private let scope = "https://www.googleapis.com/auth/youtube.readonly"

    private var redirect: String { "\(callbackScheme):/oauth2redirect" }
    var isConfigured: Bool {
        clientID.hasSuffix(".apps.googleusercontent.com") && callbackScheme == clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    func begin() throws -> Attempt {
        guard isConfigured else { throw AccountError.unconfigured }
        let verifier = try randomString()
        let state = try randomString()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var endpoint = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        endpoint.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        return Attempt(url: endpoint.url!, state: state, verifier: verifier)
    }

    func complete(_ callback: URL, attempt: Attempt) async throws -> Session {
        guard let result = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              result.scheme == callbackScheme, result.path == "/oauth2redirect",
              result.queryItems?.first(where: { $0.name == "state" })?.value == attempt.state,
              let code = result.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else { throw AccountError.invalidCallback }

        let request = form("https://oauth2.googleapis.com/token", parameters: [
            "client_id": clientID, "redirect_uri": redirect, "code": code,
            "grant_type": "authorization_code", "code_verifier": attempt.verifier
        ])
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw AccountError.exchangeFailed }
        return try JSONDecoder().decode(Session.self, from: data)
    }

    func revoke(_ token: String) async throws {
        let request = form("https://oauth2.googleapis.com/revoke", parameters: ["token": token])
        let (_, response) = try await send(request)
        guard response.statusCode == 200 else { throw AccountError.revokeFailed }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw AccountError.exchangeFailed }
        return (data, response)
    }

    private func form(_ address: String, parameters: [String: String]) -> URLRequest {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let pairs = parameters.sorted { $0.key < $1.key }.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(pairs.joined(separator: "&").utf8)
        return request
    }

    private func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw AccountError.exchangeFailed }
        return base64URL(Data(bytes))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private enum AccountError: LocalizedError {
        case unconfigured, invalidCallback, exchangeFailed, revokeFailed

        var errorDescription: String? {
            switch self {
            case .unconfigured: return "Configure a Google iOS OAuth client to use YouTube account access."
            case .invalidCallback: return "Google did not return a valid sign-in result."
            case .exchangeFailed: return "Google could not complete sign-in."
            case .revokeFailed: return "Signed out here. Remove BitChord access in your Google Account to finish revoking it."
            }
        }
    }
}
