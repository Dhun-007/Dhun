import Foundation

enum AudioDownload {
    private static let sizeLimit: Int64 = 250 * 1024 * 1024

    static func fetch(_ raw: String) async throws -> (file: URL, name: String) {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw DownloadError.invalidLink }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let delegate = DownloadDelegate()
        let file: URL
        let response: URLResponse
        do {
            (file, response) = try await session.download(from: url, delegate: delegate)
        } catch {
            if delegate.hitLimit { throw DownloadError.tooLarge }
            throw error
        }
        do {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  response.url?.scheme?.lowercased() == "https" else { throw DownloadError.invalidResponse }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= sizeLimit else { throw DownloadError.tooLarge }
            let mime = response.mimeType?.lowercased()
            guard mime?.hasPrefix("audio/") == true || mime == "application/octet-stream" else {
                throw DownloadError.invalidResponse
            }
            let filename = URL(fileURLWithPath: response.suggestedFilename ?? url.lastPathComponent)
            let name = filename.lastPathComponent.isEmpty ? "Downloaded audio" : filename.lastPathComponent
            let extensions = [
                "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/flac": "flac", "audio/x-flac": "flac",
                "audio/wav": "wav", "audio/x-wav": "wav", "audio/aiff": "aiff", "audio/aac": "aac"
            ]
            if filename.pathExtension.isEmpty, let mime, let ext = extensions[mime] {
                return (file, "\(name).\(ext)")
            }
            return (file, name)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var exceeded = false
        var hitLimit: Bool { lock.withLock { exceeded } }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > AudioDownload.sizeLimit {
                lock.withLock { exceeded = true }
                downloadTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
        }
    }

    private enum DownloadError: LocalizedError {
        case invalidLink, invalidResponse, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalidLink: return "Enter a direct HTTPS link to an audio file."
            case .invalidResponse: return "The server did not return a downloadable audio file."
            case .tooLarge: return "The audio file must be between 1 byte and 250 MB."
            }
        }
    }
}
