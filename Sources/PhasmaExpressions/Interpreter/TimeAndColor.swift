import Foundation
import PhasmaCore

extension Runtime {
    func timeCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        let settings = try displaySettings(context.address.compositionID)
        let time = try finiteArgument(args, 0, fallback: name == "framesToTime" ? nil : context.time + settings.startTime)
        let rate: Double
        if name == "timeToTimecode" {
            rate = try finiteArgument(args, 1, fallback: 30).rounded(.towardZero)
        } else if name == "timeToNTSCTimecode" {
            rate = FrameRate.fps29_97.fps
        } else if args.isUndefined(1) {
            let frameDuration = try currentComp()?.frameDuration ?? (1 / 30)
            rate = settings.frameRate?.fps ?? 1 / frameDuration
        } else {
            rate = try finiteArgument(args, 1)
        }
        guard rate > 0, rate <= 10_000 else { throw error("The frame rate is out of range.") }
        if name == "framesToTime" { return .number(time / rate) }
        let durationIndex = name == "timeToFeetAndFrames" ? 3 : 2
        let duration = try truth(args.at(durationIndex))
        let unrounded = time * rate
        let exactRate = name != "timeToTimecode" && name != "timeToNTSCTimecode" && args.isUndefined(1)
            ? settings.frameRate : nil
        let frames: Double
        let tickLimit = Double(Int64.max / 2) / Double(MediaTime.ticksPerSecond)
        if let exactRate, abs(time) <= tickLimit {
            // The expression clock is exposed in seconds. Recover its exact frame boundary
            // before flooring, which otherwise turns a rounded-down floating-point 1800 into 1799.
            let ticks = MediaTime(seconds: time)
            let frame = exactRate.frameIndex(at: ticks)
            frames = Double(duration && ticks > .zero && exactRate.time(ofFrame: frame) < ticks ? frame + 1 : frame)
        } else {
            frames = duration && unrounded > 0 ? ceil(unrounded) : floor(unrounded)
        }
        guard frames.isFinite else { throw error("The frame count is out of range.") }
        if name == "timeToFrames" { return .number(frames) }
        guard abs(frames) <= 1e12 else { throw error("The timecode is out of range.") }
        if name == "timeToCurrentFormat", settings.displaysFrames { return .string(numberText(frames)) }
        if name == "timeToFeetAndFrames" {
            let framesPerFoot = try finiteArgument(args, 2, fallback: 16)
            guard let perFoot = Int(exactly: framesPerFoot), perFoot > 0, perFoot <= 1_000_000 else {
                throw error("Frames per foot must be a positive integer.")
            }
            let magnitude = Int(abs(frames))
            return .string((frames < 0 ? "-" : "") + String(magnitude / perFoot) + "+" + String(magnitude % perFoot))
        }
        let drop: Bool
        if name == "timeToNTSCTimecode" { drop = try truth(args.at(1)) }
        else if name == "timeToCurrentFormat" {
            drop = args.isUndefined(3) ? settings.dropFrame : try truth(args[3])
        } else { drop = false }
        let frameRate = exactRate ?? (name == "timeToTimecode" ? FrameRate(Int(rate)) : FrameRate(approximating: rate))
        return .string(Timecode.string(forFrame: Int(frames), rate: frameRate, dropFrame: drop))
    }

    // Hue/saturation/lightness conversion follows the CSS Color 4 HSL definitions.
    func colorCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        if name == "hexToRgb" {
            var text = try string(args.at(0))
            if text.hasPrefix("#") { text.removeFirst() }
            if text.hasPrefix("0x") || text.hasPrefix("0X") { text.removeFirst(2) }
            guard text.utf8.count == 6 || text.utf8.count == 8, let code = UInt32(text, radix: 16) else {
                throw error("Hex colour needs six or eight hexadecimal digits.")
            }
            let rgba = text.utf8.count == 6 ? (code << 8) | 255 : code
            return try numericArray([24, 16, 8, 0].map { Double((rgba >> $0) & 255) / 255 })
        }
        let input = try components(args.at(0), strict: true)
        guard (3...4).contains(input.count), input.allSatisfy(\.isFinite) else {
            throw error("Colour conversion needs three or four finite components.")
        }
        let alpha = input.count == 4 ? input[3] : 1
        if name == "rgbToHsl" {
            let r = input[0], g = input[1], b = input[2]
            let high = max(r, g, b)
            let low = min(r, g, b)
            let lightness = (high + low) / 2
            let delta = high - low
            if delta == 0 { return try numericArray([0, 0, lightness, alpha]) }
            let saturation = delta / (1 - abs(2 * lightness - 1))
            let hue: Double
            if high == r { hue = (g - b) / delta }
            else if high == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            return try numericArray([(hue < 0 ? hue + 6 : hue) / 6, saturation, lightness, alpha])
        }
        let hue = input[0] - floor(input[0])
        let saturation = input[1]
        let lightness = input[2]
        let amount = saturation * min(lightness, 1 - lightness)
        func rgb(_ channel: Double) -> Double {
            let wave = (channel + 12 * hue).truncatingRemainder(dividingBy: 12)
            return lightness - amount * max(-1, min(wave - 3, 9 - wave, 1))
        }
        return try numericArray([rgb(0), rgb(8), rgb(4), alpha])
    }
}
