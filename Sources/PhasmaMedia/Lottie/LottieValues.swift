import CoreFoundation
import Foundation
import PhasmaCore

typealias LottieObject = [String: Any]
typealias LottieWarning = (String) -> Void

struct LottieWarnings {
    private(set) var messages: [String] = []
    private var seen: Set<String> = []

    mutating func append(_ message: String) {
        if seen.insert(message).inserted { messages.append(message) }
    }
}

extension Dictionary where Key == String, Value == Any {
    func object(_ key: String) -> LottieObject? { self[key] as? LottieObject }
    func objects(_ key: String) -> [LottieObject] {
        (self[key] as? [Any])?.compactMap { $0 as? LottieObject } ?? []
    }
    func number(_ key: String) -> Double? { lottieNumber(self[key]) }
    func integer(_ key: String) -> Int? { number(key).flatMap(Int.init(exactly:)) }
    func string(_ key: String) -> String? { self[key] as? String }
    func flag(_ key: String) -> Bool {
        if let number = number(key) { return number == 1 }
        return (self[key] as? Bool) == true
    }
}

func lottieNumber(_ raw: Any?) -> Double? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite else { return nil }
    return number.doubleValue
}

func lottieNumbers(_ raw: Any?) -> [Double]? {
    if let scalar = lottieNumber(raw) { return [scalar] }
    guard let values = raw as? [Any] else { return nil }
    let numbers = values.compactMap(lottieNumber)
    return numbers.count == values.count ? numbers : nil
}

func lottieVector(_ raw: Any?) -> Vec3? {
    guard let values = lottieNumbers(raw), values.count >= 2 else { return nil }
    return Vec3(values[0], values[1], values.count > 2 ? values[2] : 0)
}

func lottieColor(_ raw: Any?) -> RGBAColor? {
    guard let values = lottieNumbers(raw), values.count >= 3 else { return nil }
    return RGBAColor(red: values[0], green: values[1], blue: values[2], alpha: values.count > 3 ? values[3] : 1)
}

func lottieRGB(_ color: RGBAColor) -> [Double] { [color.red, color.green, color.blue] }

struct LottieClock {
    let rate: FrameRate
    /// Frame in the file at which this Phasma clock reads zero.
    var origin: Double = 0

    func time(_ frame: Double) -> MediaTime? {
        let relative = frame - origin
        let ticks = relative * Double(MediaTime.ticksPerSecond) / rate.fps
        guard ticks.isFinite, abs(ticks) < Double(Int64.max / 4 - 1024) else { return nil }
        if let integer = Int(exactly: relative) { return rate.time(ofFrame: integer) }
        return MediaTime(ticks: Int64(ticks.rounded()))
    }

    func frame(_ time: MediaTime) -> Double {
        let index = rate.frameIndex(at: time)
        if rate.time(ofFrame: index) == time { return Double(index) + origin }
        return time.seconds * rate.fps + origin
    }
}

func lottieRate(_ value: Double) -> FrameRate? {
    guard (0.001...10_000).contains(value) else { return nil }
    if let match = FrameRate.common.min(by: { abs($0.fps - value) < abs($1.fps - value) }),
       abs(match.fps - value) < 0.005 { return match }
    if let integer = Int(exactly: value) { return FrameRate(integer) }
    // Prefer the smallest rational that reproduces the supplied decimal.
    for denominator in 1...10_000 {
        let numerator = (value * Double(denominator)).rounded()
        if numerator > 0, abs(numerator / Double(denominator) - value) < 1e-9 {
            return FrameRate(Int(numerator), denominator)
        }
    }
    return FrameRate(approximating: value)
}

let lottieBlendModes: [BlendMode] = [
    .normal, .multiply, .screen, .overlay, .darken, .lighten, .colorDodge, .colorBurn, .hardLight,
    .softLight, .difference, .exclusion, .hue, .saturation, .color, .luminosity, .add, .hardMix
]

let lottieMaskModes: [String: MaskMode] = [
    "a": .add, "s": .subtract, "i": .intersect, "l": .lighten, "d": .darken, "f": .difference, "n": .none
]
