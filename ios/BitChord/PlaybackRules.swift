import Foundation

enum RepeatMode: String, CaseIterable {
    case off, all, one

    var label: String {
        switch self {
        case .off: return "Off"
        case .all: return "All tracks"
        case .one: return "One track"
        }
    }
}

enum PlaybackRules {
    static func adjacentIndex(from current: Int, offset: Int, count: Int, wraps: Bool) -> Int? {
        guard count > 1, (0..<count).contains(current), offset == 1 || offset == -1 else { return nil }
        let next = current + offset
        if (0..<count).contains(next) { return next }
        return wraps ? (offset == 1 ? 0 : count - 1) : nil
    }

    static func fadeGain(remaining: Double, fadeEnabled: Bool) -> Float {
        if remaining <= 0 { return 0 }
        return fadeEnabled ? Float(min(1, remaining / 30)) : 1
    }

    static func speed(_ value: Float) -> Float {
        value.isFinite ? min(2, max(0.5, value)) : 1
    }

    static func nextSilence(after elapsed: Double, in ranges: [Range<Double>]) -> Double? {
        var left = 0
        var right = ranges.count
        while left < right {
            let middle = (left + right) / 2
            if ranges[middle].upperBound <= elapsed { left = middle + 1 } else { right = middle }
        }
        guard left < ranges.count, ranges[left].contains(elapsed),
              ranges[left].upperBound - elapsed >= 0.2 else { return nil }
        return ranges[left].upperBound
    }
}
