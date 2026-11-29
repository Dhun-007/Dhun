import AVFoundation
import Foundation

/// Estimates a tempo and beat phase from short PCM regions. Ambiguous tracks use regular crossfade.
enum BeatAnalysis {
    struct Grid: Sendable {
        let period: Double
        let phase: Double

        func elapsedSinceBeat(at position: Double) -> Double {
            let remainder = (position - phase).truncatingRemainder(dividingBy: period)
            return remainder < 0 ? remainder + period : remainder
        }
    }

    struct Pair: Sendable {
        let outgoing: Grid
        let incoming: Grid

        var incomingRate: Double { incoming.period / outgoing.period }
    }

    static func analyze(outgoing: URL, incoming: URL) -> Pair? {
        guard let tail = grid(at: outgoing, tail: true), !Task.isCancelled,
              let head = grid(at: incoming, tail: false) else { return nil }
        let pair = Pair(outgoing: tail, incoming: head)
        return (0.92...1.08).contains(pair.incomingRate) ? pair : nil
    }

    private static func grid(at url: URL, tail: Bool) -> Grid? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        guard (8000...384000).contains(rate), file.length > 0 else { return nil }
        let window = max(1, Int((rate / 200).rounded()))
        let envelopeRate = rate / Double(window)
        let maxFrames = AVAudioFramePosition(rate * 24)
        let start = tail ? max(0, file.length - maxFrames) : 0
        file.framePosition = start

        let windowsPerRead = 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                           frameCapacity: AVAudioFrameCount(window * windowsPerRead)) else { return nil }
        var energy: [Double] = []
        var remaining = min(maxFrames, file.length)
        while remaining >= AVAudioFramePosition(window) {
            if Task.isCancelled { return nil }
            let frameCount = AVAudioFrameCount(min(remaining, AVAudioFramePosition(buffer.frameCapacity)))
            do {
                try file.read(into: buffer, frameCount: frameCount)
            } catch {
                return nil
            }
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            let channelCount = min(2, Int(format.channelCount))
            guard channelCount > 0 else { return nil }
            for region in 0..<(Int(buffer.frameLength) / window) {
                let first = region * window
                var sum = 0.0
                for channel in 0..<channelCount {
                    let samples = channels[channel]
                    for frame in first..<first + window {
                        let sample = Double(samples[frame])
                        sum += sample * sample
                    }
                }
                energy.append(log1p(sqrt(sum / Double(window * channelCount)) * 100))
            }
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
        return estimate(from: energy, envelopeRate: envelopeRate, start: Double(start) / rate)
    }

    static func estimate(from energy: [Double], envelopeRate: Double, start: Double) -> Grid? {
        guard (100...300).contains(envelopeRate), energy.count >= Int(envelopeRate * 8),
              energy.allSatisfy(\.isFinite) else { return nil }
        let difference = 4
        let onsets = (difference..<energy.count).map { max(0, energy[$0] - energy[$0 - difference]) }
        let power = onsets.reduce(0) { $0 + $1 * $1 }
        guard power > 0.01 else { return nil }

        let fastest = Int(envelopeRate * 60 / 175)
        let slowest = Int(envelopeRate * 60 / 72)
        var scores = Array(repeating: 0.0, count: slowest + 2)
        for lag in (fastest - 1)...(slowest + 1) {
            var dot = 0.0
            var firstPower = 0.0
            var secondPower = 0.0
            for index in lag..<onsets.count {
                let a = onsets[index - lag]
                let b = onsets[index]
                dot += a * b
                firstPower += a * a
                secondPower += b * b
            }
            if firstPower > 0, secondPower > 0 { scores[lag] = dot / sqrt(firstPower * secondPower) }
        }

        let peaks = (fastest...slowest).filter {
            scores[$0] >= scores[$0 - 1] && scores[$0] > scores[$0 + 1]
        }
        guard let best = peaks.map({ scores[$0] }).max(), best >= 0.32,
              let lag = peaks.first(where: { scores[$0] >= best * 0.95 }) else { return nil }
        let alternatives = peaks.filter { abs($0 - lag) > 4 && abs($0 - lag * 2) > 4 }
        if let other = alternatives.map({ scores[$0] }).max(), other >= best * 0.94 { return nil }

        var phases = Array(repeating: 0.0, count: lag)
        for (index, onset) in onsets.enumerated() { phases[(index + difference) % lag] += onset }
        let phase = phases.indices.max(by: { phases[$0] < phases[$1] }) ?? 0
        let averagePhase = phases.reduce(0, +) / Double(lag)
        guard phases[phase] >= averagePhase * 2 else { return nil }
        return Grid(period: Double(lag) / envelopeRate, phase: start + Double(phase) / envelopeRate)
    }
}
