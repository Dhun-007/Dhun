import AVFoundation
import CoreGraphics
import CoreText
import Foundation

struct LyricClipPlan {
    let start: Double
    let length: Double
    let lines: [SongLyrics.Line]

    init?(lyrics: SongLyrics, selected: Set<Int>, duration: Double) {
        guard duration.isFinite else { return nil }
        lines = lyrics.lines.filter {
            selected.contains($0.id) && $0.start.map { $0 < duration } == true && !$0.text.isEmpty
        }
        guard let first = lines.first?.start, let last = lines.last?.start,
              last - first <= 25 else { return nil }
        start = first
        let next = lyrics.lines.compactMap(\.start).first { $0 > last }
        let end = min(duration, first + 30, max(last + 2, next ?? last + 4))
        length = end - first
        guard length >= 0.25 else { return nil }
    }

    func caption(at offset: Double) -> String {
        lines.last(where: { ($0.start ?? .infinity) <= start + offset })?.text ?? ""
    }
}

enum LyricClip {
    enum ClipError: LocalizedError {
        case missingAudio, encoding

        var errorDescription: String? {
            switch self {
            case .missingAudio: "The local recording has no audio available for the selected lyrics."
            case .encoding: "Dhun could not encode the lyric clip."
            }
        }
    }

    static func create(for track: Track, source: URL, plan: LyricClipPlan) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
        let intermediate = directory.appendingPathComponent("Dhun-caption-\(UUID()).mp4")
        let output = directory.appendingPathComponent("Dhun lyrics \(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: intermediate) }
        do {
            try await writeCaptions(for: track, plan: plan, to: intermediate)
            try await addAudio(from: source, plan: plan, captions: intermediate, to: output)
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func writeCaptions(for track: Track, plan: LyricClipPlan, to url: URL) async throws {
        let size = 640
        let fps: Int32 = 10
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: size, kCVPixelBufferHeightKey as String: size,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw ClipError.encoding }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ClipError.encoding }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw ClipError.encoding }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(45))
        var previousCaption: String?
        var buffer: CVPixelBuffer?
        let attribution = [track.title, track.artist].compactMap { $0 }.joined(separator: " · ")
        for frame in 0..<Int(ceil(plan.length * Double(fps))) {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, clock.now < deadline else { throw writer.error ?? ClipError.encoding }
                try await Task.sleep(for: .milliseconds(10))
            }
            let caption = plan.caption(at: Double(frame) / Double(fps))
            if previousCaption != caption {
                buffer = try render(caption, attribution: attribution, pool: pool, size: size)
                previousCaption = caption
            }
            let time = CMTime(value: Int64(frame), timescale: fps)
            guard let buffer, adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? ClipError.encoding
            }
        }
        writer.endSession(atSourceTime: CMTime(seconds: plan.length, preferredTimescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ClipError.encoding }
    }

    private static func render(_ text: String, attribution: String, pool: CVPixelBufferPool,
                               size: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw ClipError.encoding
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: size, height: size,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                  space: space, bitmapInfo: bitmap) else { throw ClipError.encoding }
        let dark = CGColor(red: 0.08, green: 0.03, blue: 0.19, alpha: 1)
        let violet = CGColor(red: 0.37, green: 0.14, blue: 0.48, alpha: 1)
        if let gradient = CGGradient(colorsSpace: space, colors: [dark, violet] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size, y: size),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            ctx.setFillColor(dark)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        draw(text, size: 44, in: CGRect(x: 64, y: 145, width: 512, height: 340), on: ctx)
        draw(attribution, size: 24, in: CGRect(x: 64, y: 42, width: 512, height: 86), on: ctx)
        return pixelBuffer
    }

    private static func draw(_ text: String, size: CGFloat, in rect: CGRect, on context: CGContext) {
        let attributed = NSAttributedString(string: String(text.prefix(400)), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), CGPath(rect: rect, transform: nil), nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
    }

    private static func addAudio(from source: URL, plan: LyricClipPlan, captions: URL, to output: URL) async throws {
        let audio = AVURLAsset(url: source)
        let video = AVURLAsset(url: captions)
        let composition = AVMutableComposition()
        guard let audioTrack = try await audio.loadTracks(withMediaType: .audio).first,
              let videoTrack = try await video.loadTracks(withMediaType: .video).first,
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipError.missingAudio }
        let audioRange = try await audioTrack.load(.timeRange)
        let videoRange = try await videoTrack.load(.timeRange)
        let start = max(audioRange.start, CMTime(seconds: plan.start, preferredTimescale: 600))
        let length = min(videoRange.duration, audioRange.end - start)
        guard length.seconds >= 0.15 else { throw ClipError.missingAudio }
        try sound.insertTimeRange(CMTimeRange(start: start, duration: length), of: audioTrack, at: .zero)
        try picture.insertTimeRange(CMTimeRange(start: videoRange.start, duration: length), of: videoTrack, at: .zero)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw ClipError.encoding }
        if #available(iOS 18.0, macOS 15.0, *) {
            try await export.export(to: output, as: .mp4)
        } else {
            export.outputURL = output
            export.outputFileType = .mp4
            await export.export()
            guard export.status == .completed else { throw export.error ?? ClipError.encoding }
        }
    }
}
