import AVFoundation
import MediaToolbox

struct EqualizerSettings: Codable, Equatable, Sendable {
    var enabled = false
    var bass: Double = 0
    var mid: Double = 0
    var treble: Double = 0

    var active: Bool { enabled && (bass != 0 || mid != 0 || treble != 0) }
}

struct EqualizerBand {
    let b0: Float
    let b1: Float
    let b2: Float
    let a1: Float
    let a2: Float

    init(hertz: Double, sampleRate: Double, gain: Double) {
        let amplitude = pow(10.0, min(12, max(-12, gain)) / 40.0)
        let omega = 2 * Double.pi * min(hertz, sampleRate * 0.45) / sampleRate
        let alpha = sin(omega) / 1.6
        let a0 = 1 + alpha / amplitude
        b0 = Float((1 + alpha * amplitude) / a0)
        b1 = Float((-2 * cos(omega)) / a0)
        b2 = Float((1 - alpha * amplitude) / a0)
        a1 = b1
        a2 = Float((1 - alpha / amplitude) / a0)
    }

    struct History {
        var z1: Float = 0
        var z2: Float = 0
    }

    func apply(_ input: Float, history: inout History) -> Float {
        let output = input * b0 + history.z1
        history.z1 = input * b1 - output * a1 + history.z2
        history.z2 = input * b2 - output * a2
        return output
    }
}

enum LocalEqualizer {
    @MainActor
    static func mix(for asset: AVAsset, settings: EqualizerSettings) async -> AVAudioMix? {
        guard settings.active, let url = (asset as? AVURLAsset)?.url, url.isFileURL,
              let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return nil }
        let parameters = tracks.compactMap { track -> AVMutableAudioMixInputParameters? in
            guard let tap = makeTap(settings: settings) else { return nil }
            let input = AVMutableAudioMixInputParameters(track: track)
            input.audioTapProcessor = tap
            return input
        }
        guard !parameters.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        return mix
    }

    private static func makeTap(settings: EqualizerSettings) -> MTAudioProcessingTap? {
        let context = Unmanaged.passRetained(EqualizerContext(settings: settings))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: context.toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<EqualizerContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                Unmanaged<EqualizerContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut)
                guard status == noErr else { framesOut.pointee = 0; return }
                Unmanaged<EqualizerContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().process(buffers, frames: framesOut.pointee,
                                                  reset: flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0)
            }
        )
        var tap: MTAudioProcessingTap?
        let result = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        if result != noErr { context.release() }
        return result == noErr ? tap : nil
    }
}

private final class EqualizerContext {
    private let settings: EqualizerSettings
    private var bands: [EqualizerBand] = []
    private var history: [EqualizerBand.History] = []
    private let headroom: Float

    init(settings: EqualizerSettings) {
        self.settings = settings
        headroom = Float(pow(10, -max(0, settings.bass, settings.mid, settings.treble) / 20))
    }

    func prepare(_ format: AudioStreamBasicDescription) {
        bands = []
        guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mSampleRate >= 8_000, (1...32).contains(format.mChannelsPerFrame) else { return }
        bands = [
            EqualizerBand(hertz: 120, sampleRate: format.mSampleRate, gain: settings.bass),
            EqualizerBand(hertz: 1_200, sampleRate: format.mSampleRate, gain: settings.mid),
            EqualizerBand(hertz: 8_000, sampleRate: format.mSampleRate, gain: settings.treble)
        ]
        history = Array(repeating: .init(), count: Int(format.mChannelsPerFrame) * bands.count)
    }

    func process(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int, reset: Bool) {
        guard !bands.isEmpty else { return }
        if reset {
            for index in history.indices { history[index] = .init() }
        }
        var baseChannel = 0
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, (baseChannel + channels) * bands.count <= history.count else { return }
            defer { baseChannel += channels }
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = min(frames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.stride))
            for frame in 0..<count {
                for channel in 0..<channels {
                    let index = frame * channels + channel
                    let state = (baseChannel + channel) * bands.count
                    var sample = samples[index] * headroom
                    for band in bands.indices {
                        sample = bands[band].apply(sample, history: &history[state + band])
                    }
                    samples[index] = min(1, max(-1, sample))
                }
            }
        }
    }
}
