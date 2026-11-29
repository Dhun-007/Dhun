import Foundation
import SwiftUI
import UIKit

struct QueuedDownload: Codable, Identifiable {
    enum State: String, Codable { case queued, transferring, staged, completed, failed }
    let id: UUID
    var source: URL?
    var name: String
    let wifiOnly: Bool
    var state: State
    var message: String?
    var catalogMetadata: CatalogTrackMetadata?
}

@MainActor
final class AudioDownload: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = AudioDownload()
    static let sessionID = "com.music.bitchord.ios.audio-downloads"
    private static let sizeLimit: Int64 = 250 * 1024 * 1024

    @Published private(set) var jobs: [QueuedDownload] = []
    @Published private(set) var progress: [UUID: Double] = [:]
    @Published private(set) var storageMessage: String?

    private weak var library: MusicLibrary?
    private var taskIDs: Set<UUID> = []
    private var imports: Set<UUID> = []
    private var snapshotInProgress = false
    private var completion: (() -> Void)?
    private let folder: URL?
    private var ledger: URL? { folder?.appendingPathComponent("queue.json") }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForResource = 3600
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        // Delegate callbacks use the main actor so staging and persistence finish before a completion event.
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    private override init() {
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        folder = support?.appendingPathComponent("BitChord", isDirectory: true)
            .appendingPathComponent("download-queue", isDirectory: true)
        super.init()
        if let ledger, FileManager.default.fileExists(atPath: ledger.path) {
            do {
                jobs = try JSONDecoder().decode([QueuedDownload].self, from: Data(contentsOf: ledger))
            } catch {
                storageMessage = "The download queue could not be opened."
            }
        }
    }

    func attach(to library: MusicLibrary) {
        self.library = library
        restore()
    }

    func restore() {
        guard !snapshotInProgress else { return }
        snapshotInProgress = true
        session.getAllTasks { [weak self] existing in
            Task { @MainActor in
                guard let self else { return }
                self.snapshotInProgress = false
                let active = Set(existing.compactMap { $0.taskDescription.flatMap(UUID.init(uuidString:)) })
                for job in self.jobs {
                    if job.state == .completed, let stage = self.stageURL(job.id) {
                        try? FileManager.default.removeItem(at: stage)
                    } else if job.state != .failed, let stage = self.stageURL(job.id),
                       FileManager.default.fileExists(atPath: stage.path) {
                        self.importIfReady(job.id)
                    } else if (job.state == .queued || job.state == .transferring),
                              !active.contains(job.id), !self.taskIDs.contains(job.id) {
                        self.start(job)
                    }
                }
            }
        }
    }

    func enqueue(_ raw: String, wifiOnly: Bool, metadata: CatalogTrackMetadata? = nil) throws {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { throw DownloadError.invalidLink }
        guard !jobs.contains(where: { $0.source == url && $0.state != .completed }) else {
            throw DownloadError.duplicate
        }
        guard storageMessage != "The download queue could not be opened." else {
            throw DownloadError.storage
        }
        let name = url.lastPathComponent.isEmpty ? "Audio file" : url.lastPathComponent
        let job = QueuedDownload(id: UUID(), source: url, name: name, wifiOnly: wifiOnly, state: .queued,
                                 catalogMetadata: metadata)
        jobs.append(job)
        do { try save() }
        catch { jobs.removeLast(); throw error }
        start(job)
    }

    func retry(_ job: QueuedDownload) {
        guard job.state == .failed, !taskIDs.contains(job.id), !imports.contains(job.id) else { return }
        if let stage = stageURL(job.id), FileManager.default.fileExists(atPath: stage.path) {
            importIfReady(job.id)
        } else {
            start(job)
        }
    }

    func remove(_ job: QueuedDownload) {
        guard !imports.contains(job.id) else { return }
        jobs.removeAll { $0.id == job.id }
        progress.removeValue(forKey: job.id)
        if let stage = stageURL(job.id) { try? FileManager.default.removeItem(at: stage) }
        saveChanges()
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == job.id.uuidString { task.cancel() }
        }
    }

    func handleBackgroundEvents(_ handler: @escaping () -> Void) {
        completion = handler
        _ = session
    }

    private func start(_ job: QueuedDownload) {
        guard let url = job.source, !taskIDs.contains(job.id), !imports.contains(job.id),
              let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs[index].state = .transferring
        jobs[index].message = nil
        saveChanges()
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !job.wifiOnly
        let task = session.downloadTask(with: request)
        task.taskDescription = job.id.uuidString
        taskIDs.insert(job.id)
        task.resume()
    }

    private func stageURL(_ id: UUID) -> URL? { folder?.appendingPathComponent(id.uuidString + ".incoming") }

    private func importIfReady(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !imports.contains(id),
              let file = stageURL(id), FileManager.default.fileExists(atPath: file.path) else { return }
        jobs[index].state = .staged
        jobs[index].message = nil
        saveChanges()
        guard let library else { return }
        let job = jobs[index]
        imports.insert(id)
        Task {
            defer { imports.remove(id) }
            do {
                try await library.importTrack(from: file, originalName: job.name, existingID: id,
                                              catalogMetadata: job.catalogMetadata)
                if let index = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[index].state = .completed
                    jobs[index].source = nil
                    jobs[index].message = nil
                    saveChanges()
                    try? FileManager.default.removeItem(at: file)
                }
            } catch {
                if (error as? MusicLibrary.LibraryError) == .unsupported {
                    try? FileManager.default.removeItem(at: file)
                }
                fail(id, with: message(for: error))
            }
        }
    }

    private func receiveFile(_ file: URL, from task: URLSessionDownloadTask) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)),
              let index = jobs.firstIndex(where: { $0.id == id && $0.state == .transferring }),
              let stage = stageURL(id) else { return }
        do {
            guard let response = task.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode), response.url?.scheme?.lowercased() == "https",
                  response.mimeType?.hasPrefix("audio/") == true || response.mimeType == "application/octet-stream"
            else { throw DownloadError.invalidResponse }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= Self.sizeLimit else { throw DownloadError.tooLarge }
            let candidate = URL(fileURLWithPath: response.suggestedFilename ?? jobs[index].name)
            let name = candidate.lastPathComponent.isEmpty ? jobs[index].name : candidate.lastPathComponent
            let extensions = ["audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/flac": "flac",
                              "audio/x-flac": "flac", "audio/wav": "wav", "audio/x-wav": "wav", "audio/aac": "aac"]
            if candidate.pathExtension.isEmpty, let mime = response.mimeType, let ext = extensions[mime] {
                jobs[index].name = "\(name).\(ext)"
            } else {
                jobs[index].name = name
            }
            try FileManager.default.moveItem(at: file, to: stage)
            importIfReady(id)
        } catch {
            fail(id, with: message(for: error))
        }
    }

    private func fail(_ id: UUID, with description: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = .failed
        jobs[index].message = description
        progress[id] = nil
        saveChanges()
    }

    private func message(for error: Error) -> String {
        let value = error as NSError
        if (value.domain == NSCocoaErrorDomain && value.code == NSFileWriteOutOfSpaceError)
            || (value.domain == NSPOSIXErrorDomain && value.code == Int(ENOSPC)) {
            return "Your device is out of storage."
        }
        if let error = error as? DownloadError { return error.localizedDescription }
        if (error as? MusicLibrary.LibraryError) == .unsupported { return "This file is not playable audio." }
        return "The download could not be saved. You can retry it."
    }

    private func saveChanges() {
        do { try save(); storageMessage = nil }
        catch { storageMessage = message(for: error) }
    }

    private func save() throws {
        guard var folder, let ledger else { throw DownloadError.storage }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try folder.setResourceValues(policy)
        try JSONEncoder().encode(jobs).write(to: ledger,
                                            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated { receiveFile(location, from: downloadTask) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        MainActor.assumeIsolated {
            guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)),
                  jobs.contains(where: { $0.id == id }) else { return }
            if max(totalBytesWritten, totalBytesExpectedToWrite) > Self.sizeLimit {
                fail(id, with: DownloadError.tooLarge.localizedDescription)
                downloadTask.cancel()
            } else if totalBytesExpectedToWrite > 0 {
                progress[id] = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
            taskIDs.remove(id)
            if let error, jobs.contains(where: { $0.id == id && $0.state == .transferring }) {
                fail(id, with: message(for: error))
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let done = completion
            completion = nil
            done?()
        }
    }

    private enum DownloadError: LocalizedError {
        case invalidLink, invalidResponse, tooLarge, duplicate, storage

        var errorDescription: String? {
            switch self {
            case .invalidLink: return "Enter a direct HTTPS link to an audio file."
            case .invalidResponse: return "The server did not return a downloadable audio file."
            case .tooLarge: return "The audio file must be between 1 byte and 250 MB."
            case .duplicate: return "This link is already in your download queue."
            case .storage: return "The download queue could not be saved."
            }
        }
    }
}

@MainActor
final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == AudioDownload.sessionID else { completionHandler(); return }
        AudioDownload.shared.handleBackgroundEvents(completionHandler)
    }
}
