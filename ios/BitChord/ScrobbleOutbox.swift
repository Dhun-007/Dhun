import Foundation
import CryptoKit

struct PendingScrobble: Codable, Identifiable {
    var id = UUID()
    let title: String
    let artist: String
    let album: String?
    let startedAt: Date
    let duration: Double?
    var attempts = 0
    var nextAttempt = Date()

    static func retryDelay(attempt: Int) -> TimeInterval {
        min(3600, 20 * pow(2, Double(min(8, max(0, attempt - 1)))))
    }
}

@MainActor
final class ScrobbleOutbox {
    enum Result {
        case done(String)
        case discard(String)
        case retry
        case reconnect
    }

    private struct Store: Codable {
        var owner: String?
        var entries: [PendingScrobble] = []
    }

    private let url: URL?
    private let submit: (PendingScrobble) async -> Result
    private let report: (String) -> Void
    private var queue = Store()
    private var worker: Task<Void, Never>?
    private var generation = 0

    init(name: String, submit: @escaping (PendingScrobble) async -> Result, report: @escaping (String) -> Void) {
        self.submit = submit
        self.report = report
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        url = support?.appendingPathComponent("BitChord", isDirectory: true)
            .appendingPathComponent("scrobble-outbox", isDirectory: true).appendingPathComponent(name + ".json")
        if let url, let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            queue = decoded
        }
    }

    deinit { worker?.cancel() }

    static func identity(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func setOwner(_ owner: String?) {
        if queue.owner != owner {
            generation += 1
            worker?.cancel()
            worker = nil
            queue = Store(owner: owner)
            persist()
        }
        start()
    }

    func enqueue(_ entry: PendingScrobble) {
        guard queue.owner != nil else { return }
        if queue.entries.count >= 2048 { queue.entries.removeFirst() }
        queue.entries.append(entry)
        persist()
        start()
    }

    func start() {
        guard worker == nil, queue.owner != nil, !queue.entries.isEmpty else { return }
        let generation = self.generation
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let entry = self.queue.entries.first, self.generation == generation else { break }
                let delay = entry.nextAttempt.timeIntervalSinceNow
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(min(delay, 60)))
                    continue
                }
                let result = await self.submit(entry)
                guard !Task.isCancelled, self.generation == generation else { return }
                guard let index = self.queue.entries.firstIndex(where: { $0.id == entry.id }) else { continue }
                switch result {
                case .done(let message), .discard(let message):
                    self.queue.entries.remove(at: index)
                    self.report(message)
                case .retry:
                    self.queue.entries[index].attempts += 1
                    let delay = PendingScrobble.retryDelay(attempt: self.queue.entries[index].attempts)
                    self.queue.entries[index].nextAttempt = Date().addingTimeInterval(delay)
                    self.report("Saved for retry. \(self.queue.entries.count) pending.")
                case .reconnect:
                    self.report("Reconnect your account to send saved listens.")
                    self.worker = nil
                    return
                }
                self.persist()
            }
            if self?.generation == generation { self?.worker = nil }
        }
    }

    private func persist() {
        guard let url else {
            report("The offline queue could not be saved.")
            return
        }
        do {
            var folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var policy = URLResourceValues()
            policy.isExcludedFromBackup = true
            try folder.setResourceValues(policy)
            try JSONEncoder().encode(queue).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            report("The offline queue could not be saved.")
        }
    }
}
