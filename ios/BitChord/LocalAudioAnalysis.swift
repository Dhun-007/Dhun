import AVFoundation
import Foundation

enum SilenceAnalysis {
    static func ranges(in url: URL) -> [Range<Double>] {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return [] }
        let rate = file.processingFormat.sampleRate
        let channels = Int(file.processingFormat.channelCount)
        guard rate.isFinite, (8000...384000).contains(rate), channels > 0, channels <= 32,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: AVAudioFrameCount(rate * 0.1))
        else { return [] }
        let duration = Double(file.length) / rate
        guard duration >= 1, duration <= 7200 else { return [] }

        var result: [Range<Double>] = []
        var start: Double?
        while file.framePosition < file.length {
            if Task.isCancelled { return [] }
            let first = Double(file.framePosition) / rate
            do { try file.read(into: buffer) } catch { return [] }
            guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            let length = Int(buffer.frameLength)
            let quiet = (0..<channels).allSatisfy { channel in
                let samples = UnsafeBufferPointer(start: data[channel], count: length)
                return samples.allSatisfy { abs($0) < 0.001 }
            }
            if quiet {
                if start == nil { start = first }
            } else if let lower = start {
                if first - lower >= 1 { result.append((lower + 0.15)..<(first - 0.15)) }
                start = nil
            }
        }
        if let start, duration - start >= 1 {
            result.append((start + 0.15)..<(duration - 0.15))
        }
        return result
    }
}

struct AudioDetails: Equatable {
    let codec: String?
    let sampleRate: Double?
    let bitDepth: UInt32?
    let channels: UInt32?
    let bitrate: Float?

    static func read(_ url: URL, asset: AVAsset) async -> AudioDetails? {
        let track = (try? await asset.loadTracks(withMediaType: .audio))?.first
        let bitrate: Float?
        if let track { bitrate = try? await track.load(.estimatedDataRate) } else { bitrate = nil }
        let file = url.isFileURL ? try? AVAudioFile(forReading: url) : nil
        let source = file?.fileFormat.streamDescription.pointee
        let description: CMFormatDescription?
        if let track { description = (try? await track.load(.formatDescriptions))?.first } else { description = nil }
        let encoded = description.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee ?? source
        guard let encoded else { return nil }
        let rawCodec = encoded.mFormatID
        let codecs: [UInt32: String] = [
            kAudioFormatAppleLossless: "ALAC", kAudioFormatFLAC: "FLAC", kAudioFormatLinearPCM: "PCM",
            kAudioFormatMPEG4AAC: "AAC", kAudioFormatMPEGLayer3: "MP3", kAudioFormatOpus: "Opus"
        ]
        let characters = (0..<4).reversed().map { UInt8((rawCodec >> ($0 * 8)) & 0xff) }
        let fourCC = characters.allSatisfy { (32...126).contains($0) }
            ? String(bytes: characters, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) : nil
        let bitDepth: UInt32?
        if rawCodec == kAudioFormatAppleLossless {
            bitDepth = [1: 16, 2: 20, 3: 24, 4: 32][encoded.mFormatFlags]
        } else if rawCodec == kAudioFormatLinearPCM || rawCodec == kAudioFormatFLAC {
            bitDepth = encoded.mBitsPerChannel == 0 ? nil : encoded.mBitsPerChannel
        } else {
            bitDepth = nil
        }
        return AudioDetails(codec: codecs[rawCodec] ?? fourCC,
                            sampleRate: encoded.mSampleRate > 0 ? encoded.mSampleRate : nil,
                            bitDepth: bitDepth, channels: encoded.mChannelsPerFrame > 0 ? encoded.mChannelsPerFrame : nil,
                            bitrate: bitrate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }
}
