import PhasmaCore

/// One transport owns the governor. Brief spikes are absorbed by look-ahead and the dwell time.
struct PlaybackQuality {
    private let blur: Bool
    private let automatic: Bool
    private let baseScale: Double
    private var rung = 0
    private var dwell = 0
    private var recentMisses: UInt8 = 0
    private var overBudget = 0
    private var headroom = 0
    private var caps: [Int] { [8, 4, 2, 2, 2] }

    init(blur: Bool, resolution: PreviewResolution) {
        self.blur = blur
        automatic = resolution == .auto
        baseScale = resolution.scale
    }

    var cap: Int? { blur ? caps[rung] : nil }
    var scale: Double {
        guard automatic else { return baseScale }
        return (blur ? [1, 1, 1, 0.5, 0.25] : [1, 0.5, 0.25])[rung]
    }

    mutating func record(onTime: Bool, cost: Double?, interval: Double) {
        dwell += 1
        recentMisses = (recentMisses << 1) | (onTime ? 0 : 1)
        overBudget = (cost ?? 0) > 0.85 * interval ? overBudget + 1 : 0
        let fast = cost.map { $0 < 0.60 * interval } ?? true
        headroom = onTime && fast ? headroom + 1 : 0
        guard dwell >= 30 else { return }
        let bottom = automatic && blur ? 4 : (automatic || blur ? 2 : 0)
        if rung < bottom && (recentMisses.nonzeroBitCount >= 2 || overBudget >= 8) {
            rung += 1
        } else if rung > 0 && headroom >= 90 {
            rung -= 1
        } else {
            return
        }
        dwell = 0
        recentMisses = 0
        overBudget = 0
        headroom = 0
    }
}
