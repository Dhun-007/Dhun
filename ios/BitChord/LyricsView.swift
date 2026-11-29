import SwiftUI
import UniformTypeIdentifiers

struct LyricsView: View {
    @ObservedObject var player: LocalPlayer
    @ObservedObject var library: MusicLibrary
    @State private var showImporter = false
    @State private var isLookingUp = false
    @State private var status: String?
    @State private var selectedLines: Set<Int> = []
    @State private var selecting = false
    @State private var clipTask: Task<Void, Never>?
    @State private var clip: URL?
    @State private var isCreatingClip = false

    var body: some View {
        VStack {
            if let lyrics = player.lyrics {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            let active = lyrics.activeLine(at: player.elapsed)
                            ForEach(lyrics.lines) { line in
                                lyric(line, active: active)
                                    .id(line.id)
                            }
                        }
                        .padding(24)
                    }
                    .onChange(of: lyrics.activeLine(at: player.elapsed), initial: true) { _, line in
                        if let line {
                            withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo(line, anchor: .center) }
                        }
                    }
                }
            } else {
                ContentUnavailableView("No lyrics", systemImage: "quote.bubble",
                                       description: Text("Import an LRC file or find lyrics for the current track."))
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            if isLookingUp { ProgressView("Finding lyrics…").padding(.bottom) }
        }
        .navigationTitle("Lyrics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Lyrics options", systemImage: "ellipsis.circle") {
                    Button("Import lyrics file", systemImage: "square.and.arrow.down") { showImporter = true }
                        .disabled(player.current == nil)
                    Button("Find on LRCLIB", systemImage: "magnifyingglass", action: lookup)
                        .disabled(isLookingUp || player.current?.artist == nil)
                    if player.lyrics != nil {
                        Button(selecting ? "Cancel selection" : "Select lines to share",
                               systemImage: "quote.bubble") {
                            selecting.toggle()
                            selectedLines.removeAll()
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                VStack(spacing: 12) {
                    HStack {
                        Button("Cancel") {
                            selecting = false
                            selectedLines.removeAll()
                        }
                        Spacer()
                        ShareLink("Share text", item: sharedLyrics)
                            .disabled(selectedLines.isEmpty)
                    }
                    if let clip {
                        ShareLink(item: clip) { Label("Share video", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                    } else if isCreatingClip {
                        ProgressView("Creating video…")
                    } else if player.lyrics?.isTimed == true {
                        Button("Create video", systemImage: "video", action: createClip)
                            .disabled(selectedLines.isEmpty)
                    }
                }
                .padding()
                .background(.regularMaterial)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType(filenameExtension: "lrc") ?? .data, .plainText]) { result in
            do {
                guard let track = player.current else { return }
                let url = try result.get()
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let source = try SongLyrics.readLocalLyrics(at: url)
                try save(source, for: track)
            } catch {
                status = error.localizedDescription
            }
        }
        .onChange(of: player.current?.id) { _, _ in
            status = nil
            selecting = false
            selectedLines.removeAll()
            resetClip()
        }
        .onChange(of: player.lyrics) { _, _ in
            selecting = false
            selectedLines.removeAll()
            resetClip()
        }
        .onChange(of: selectedLines) { _, _ in resetClip() }
        .onDisappear { resetClip() }
    }

    private func resetClip() {
        clipTask?.cancel()
        clipTask = nil
        isCreatingClip = false
        clip = nil
    }

    private func createClip() {
        guard let track = player.current, let url = library.file(for: track), let lyrics = player.lyrics,
              let plan = LyricClipPlan(lyrics: lyrics, selected: selectedLines, duration: player.duration) else {
            status = "Select timed lyrics within a 25-second section of your local track."
            return
        }
        status = nil
        isCreatingClip = true
        clipTask = Task {
            do {
                let output = try await LyricClip.create(for: track, source: url, plan: plan)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: output)
                    return
                }
                clip = output
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
            if !Task.isCancelled { isCreatingClip = false }
        }
    }

    private var sharedLyrics: String {
        let lines = player.lyrics?.lines.filter { selectedLines.contains($0.id) }.map(\.text) ?? []
        let attribution = [player.current?.title, player.current?.artist].compactMap { $0 }.joined(separator: " · ")
        return (lines + ["", attribution]).joined(separator: "\n")
    }

    private func lyric(_ line: SongLyrics.Line, active: Int?) -> some View {
        let highlighted = active == line.id
        var rendered = AttributedString()
        for word in line.words {
            var piece = AttributedString(word.text)
            if highlighted, let start = word.start, start <= player.elapsed {
                piece.foregroundColor = .pink
            }
            rendered.append(piece)
        }

        return Button {
            if selecting {
                if selectedLines.remove(line.id) == nil { selectedLines.insert(line.id) }
            } else if let start = line.start {
                player.seek(to: start)
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                if selecting {
                    Image(systemName: selectedLines.contains(line.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
                Text(rendered)
                    .font(.title2.weight(highlighted ? .bold : .semibold))
                    .foregroundStyle(highlighted || line.start == nil ? .primary : .secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedLines.contains(line.id) ? .isSelected : [])
        .disabled(selecting ? line.text.isEmpty || (selectedLines.count >= 5 && !selectedLines.contains(line.id))
                            : line.start == nil)
    }

    private func lookup() {
        guard let track = player.current else { return }
        let duration = player.duration
        isLookingUp = true
        status = nil
        Task {
            defer { isLookingUp = false }
            do {
                let source = try await SongLyrics.lookup(for: track, duration: duration)
                guard player.current?.id == track.id else { return }
                try save(source, for: track)
                status = "Lyrics from LRCLIB"
            } catch {
                if player.current?.id == track.id { status = error.localizedDescription }
            }
        }
    }

    private func save(_ source: String, for track: Track) throws {
        guard let url = library.file(for: track),
              let lyrics = SongLyrics(text: source) else { throw LyricsError.noLyrics }
        try source.write(to: SongLyrics.sidecar(for: url), atomically: true, encoding: .utf8)
        player.attachLyrics(lyrics, to: track)
        status = nil
    }
}
