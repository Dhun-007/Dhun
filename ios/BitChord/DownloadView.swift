import SwiftUI

struct DownloadView: View {
    @ObservedObject var library: MusicLibrary
    @State private var link = ""
    @State private var status: String?
    @State private var download: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                TextField("Direct HTTPS audio link", text: $link)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(download != nil)
                if download != nil {
                    ProgressView("Downloading…")
                    Button("Cancel", role: .cancel) { download?.cancel() }
                } else {
                    Button("Download to Library", systemImage: "arrow.down.circle", action: start)
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Audio file")
            } footer: {
                Text("Use a direct link to audio you have permission to download. The file will be available offline in Library.")
            }
            if let status { Text(status).foregroundStyle(.secondary) }
        }
        .navigationTitle("Download audio")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { download?.cancel() }
    }

    private func start() {
        let enteredLink = link
        status = nil
        download = Task {
            defer { download = nil }
            do {
                let result = try await AudioDownload.fetch(enteredLink)
                defer { try? FileManager.default.removeItem(at: result.file) }
                try Task.checkCancellation()
                try await library.importTrack(from: result.file, originalName: result.name)
                status = "Saved to Library."
                link = ""
            } catch {
                status = Task.isCancelled ? "Download cancelled." : error.localizedDescription
            }
        }
    }
}
