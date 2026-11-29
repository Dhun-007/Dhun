import SwiftUI

struct DownloadView: View {
    @ObservedObject var downloads = AudioDownload.shared
    @AppStorage("downloadsWiFiOnly") private var wifiOnly = false
    @State private var link = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                TextField("Direct HTTPS audio link", text: $link)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Wi-Fi only", isOn: $wifiOnly)
                Button("Add to downloads", systemImage: "arrow.down.circle", action: enqueue)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let status { Text(status).foregroundStyle(.secondary) }
                if let message = downloads.storageMessage { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Add a direct link to audio you have permission to save. Completed downloads are added to Library.")
            }
            if !downloads.jobs.isEmpty {
                Section("Downloads") {
                    ForEach(downloads.jobs.reversed()) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(job.name).lineLimit(1)
                            Text(job.message ?? stateText(job.state))
                                .foregroundStyle(.secondary).font(.caption)
                            if job.state == .transferring {
                                if let progress = downloads.progress[job.id] { ProgressView(value: progress) }
                                else { ProgressView() }
                            }
                            if job.state == .failed {
                                Button("Retry") { downloads.retry(job) }.buttonStyle(.borderless)
                            }
                        }
                        .swipeActions {
                            if job.state != .staged {
                                Button(job.state == .transferring ? "Cancel" : "Clear",
                                       systemImage: "xmark.circle", role: .destructive) { downloads.remove(job) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func enqueue() {
        do {
            try downloads.enqueue(link, wifiOnly: wifiOnly)
            link = ""
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    private func stateText(_ state: QueuedDownload.State) -> String {
        switch state {
        case .queued: return "Queued"
        case .transferring: return "Downloading"
        case .staged: return "Saving to Library"
        case .completed: return "Saved to Library"
        case .failed: return "Could not download"
        }
    }
}
