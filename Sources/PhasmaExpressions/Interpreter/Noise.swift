import Foundation
import PhasmaCore

// SplitMix64's published mixer, Steele, Lea and Flood, OOPSLA 2014.
@inline(__always)
func mixBits(_ value: UInt64) -> UInt64 {
    var bits = value
    bits = (bits ^ (bits >> 30)) &* 0xbf58476d1ce4e5b9
    bits = (bits ^ (bits >> 27)) &* 0x94d049bb133111eb
    return bits ^ (bits >> 31)
}

func stableSeed(_ address: PropertyAddress) -> UInt64 {
    let id = address.layerID.uuid
    var hash = withUnsafeBytes(of: id) { bytes in
        mixBits(bytes.loadUnaligned(as: UInt64.self))
            ^ mixBits(bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self) &+ 5)
    }
    let composition = address.compositionID.uuid
    hash ^= withUnsafeBytes(of: composition) { bytes in
        mixBits(bytes.loadUnaligned(as: UInt64.self) &+ 1)
            ^ mixBits(bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self) &+ 3)
    }
    for step in address.path.components {
        for byte in step.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        hash = (hash ^ 0xff) &* 1_099_511_628_211
    }
    return mixBits(hash)
}

func channelSeed(_ seed: UInt64, _ channel: Int) -> UInt64 {
    seed &+ UInt64(channel) &* 0x9e3779b97f4a7c15
}

func unitInterval(_ bits: UInt64) -> Double { Double(bits >> 11) * 0x1p-53 }

struct NoiseCoordinate {
    let cell: Int64
    let fraction: Double
}

func noiseCoordinate(_ x: Double) -> NoiseCoordinate? {
    guard x.isFinite else { return nil }
    let lower = floor(x)
    // The lattice repeats every 2^32 cells. Reduce before converting to an integer.
    let cell = lower.truncatingRemainder(dividingBy: 4_294_967_296)
    return NoiseCoordinate(cell: Int64(cell), fraction: x - lower)
}

// Quintic fade and interpolated lattice gradients follow Ken Perlin, Improving Noise, SIGGRAPH 2002.
private func fade(_ x: Double) -> Double { x * x * x * (x * (x * 6 - 15) + 10) }

private func interpolate(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

private func lattice(_ cell: Int64, seed: UInt64) -> UInt64 {
    mixBits(seed &+ UInt64(UInt32(truncatingIfNeeded: cell)) &* 0x9e3779b97f4a7c15)
}

// Keep wiggle from sampling only lattice zeros when frequency matches the frame rate.
func wigglePhase(_ seed: UInt64) -> Double {
    0.125 + 0.75 * unitInterval(mixBits(seed ^ 0xd1b54a32d192ed03))
}

func gradientNoise1D(_ point: NoiseCoordinate, seed: UInt64) -> Double {
    let f = point.fraction
    let g0 = unitInterval(lattice(point.cell, seed: seed)) * 2 - 1
    let g1 = unitInterval(lattice(point.cell + 1, seed: seed)) * 2 - 1
    return 2 * interpolate(g0 * f, g1 * (f - 1), fade(f))
}

private func gradientNoise(_ x: NoiseCoordinate, _ y: NoiseCoordinate, _ z: NoiseCoordinate,
                           dimensions: Int, seed: UInt64) -> Double {
    func contribution(_ i: Int64, _ j: Int64, _ k: Int64) -> Double {
        let bits = lattice(x.cell + i, seed: lattice(y.cell + j, seed: lattice(z.cell + k, seed: seed)))
        let a = x.fraction - Double(i)
        let b = y.fraction - Double(j)
        let c = z.fraction - Double(k)
        if dimensions == 2 {
            let p = (bits & 1 == 0 ? a : -a) + (bits & 2 == 0 ? b : -b)
            return p
        }
        let permutation = bits & 15
        let u = permutation < 8 ? a : b
        let v = permutation < 4 ? b : (permutation == 12 || permutation == 14 ? a : c)
        return (permutation & 1 == 0 ? u : -u) + (permutation & 2 == 0 ? v : -v)
    }
    // Blend first along x, then y, then z.
    let u = fade(x.fraction)
    let v = fade(y.fraction)
    func plane(_ k: Int64) -> Double {
        let a = interpolate(contribution(0, 0, k), contribution(1, 0, k), u)
        let b = interpolate(contribution(0, 1, k), contribution(1, 1, k), u)
        return interpolate(a, b, v)
    }
    return dimensions == 2 ? plane(0) : interpolate(plane(0), plane(1), fade(z.fraction))
}

extension Runtime {
    private func seed() -> UInt64 {
        if let identitySeed { return identitySeed }
        let seed = stableSeed(context.address)
        identitySeed = seed
        return seed
    }

    func nextRandom() -> Double {
        let time = context.time == 0 ? 0 : context.time.bitPattern
        let state = (randomState ?? mixBits(seed() ^ mixBits(time))) &+ 0x9e3779b97f4a7c15
        randomState = state
        return unitInterval(mixBits(state))
    }

    func randomCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        if name == "seedRandom" {
            let offset = try finiteArgument(args, 0)
            let timeless = try truth(args.at(1))
            let time = timeless || context.time == 0 ? 0 : context.time.bitPattern
            let adjusted = mixBits(seed() ^ mixBits(offset == 0 ? 0 : offset.bitPattern))
            noiseSeed = offset == 0 ? seed() : adjusted
            randomState = mixBits((noiseSeed ?? seed()) ^ mixBits(time))
            return .undefined
        }
        if name == "noise" {
            let values = try components(args.at(0))
            guard (1...3).contains(values.count), let x = noiseCoordinate(values[0]) else {
                throw error("Noise needs one to three finite coordinates.")
            }
            if values.count == 1 { return .number(gradientNoise1D(x, seed: 0)) }
            guard let y = noiseCoordinate(values[1]), let z = noiseCoordinate(values.count == 3 ? values[2] : 0) else {
                throw error("Noise needs one to three finite coordinates.")
            }
            return .number(max(-1, min(1, gradientNoise(x, y, z, dimensions: values.count, seed: 0))))
        }

        let gaussian = name == "gaussRandom"
        func sample() -> Double {
            if !gaussian { return nextRandom() }
            // Box–Muller, with the documented bounds at approximately the fifth and 95th percentiles.
            let magnitude = sqrt(-2 * log(max(nextRandom(), 0x1p-53)))
            let normal = magnitude * cos(2 * .pi * nextRandom())
            return 0.5 + normal / 3.289707253902945
        }
        if args.isEmpty { return .number(sample()) }
        let a = try read(args.at(0))
        let b = args.count == 1 ? .number(0) : try read(args.at(1))
        let low = try components(args.count == 1 ? b : a)
        let high = try components(args.count == 1 ? a : b)
        if !isArray(a), !isArray(b) { return .number(interpolate(low[0], high[0], sample())) }
        let count = max(isArray(a) ? (args.count == 1 ? high.count : low.count) : 0, isArray(b) ? high.count : 0)
        try charge(count)
        return try numericArray((0..<count).map { i in
            let l = (args.count == 1 ? !isArray(b) : !isArray(a)) ? low[0] : (i < low.count ? low[i] : 0)
            let h = (args.count == 1 ? !isArray(a) : !isArray(b)) ? high[0] : (i < high.count ? high[i] : 1)
            return interpolate(l, h, sample())
        })
    }

    func wiggle(_ proxy: PropertyProxy, _ args: [JSValue], temporal: Bool) throws -> JSValue {
        let frequency = try finiteArgument(args, 0)
        let amplitude = try finiteArgument(args, 1)
        let octaves = try finiteArgument(args, 2, fallback: 1).rounded(.towardZero)
        let multiplier = try finiteArgument(args, 3, fallback: 0.5)
        let time = try finiteArgument(args, 4, fallback: context.time)
        guard frequency >= 0, octaves >= 0 else { throw error("Wiggle needs a nonnegative frequency and octave count.") }
        guard octaves <= 32 else { try limit("Wiggle exceeded the octave limit.") }
        let address = try resolve(proxy)
        let seed = (address == context.address ? noiseSeed : nil) ?? (address == context.address ? self.seed() : stableSeed(address))
        let phase = wigglePhase(seed)
        func offset(_ channel: Int) throws -> Double {
            if frequency == 0 || amplitude == 0 { return 0 }
            var sum = 0.0
            var x = time * frequency
            var scale = amplitude
            for _ in 0..<Int(octaves) {
                try charge()
                guard let point = noiseCoordinate(x + phase), scale.isFinite else { throw error("Wiggle parameters are out of range.") }
                sum += scale * gradientNoise1D(point, seed: channelSeed(seed, channel))
                x *= 2
                scale *= multiplier
            }
            return sum
        }
        if temporal {
            return try propertyValue(proxy, time: time + offset(0), forcePreExpression: true)
        }
        let value = try propertyValue(proxy, time: time, forcePreExpression: true)
        if case .array = value {
            let base = try components(value, strict: true)
            return try numericArray(base.enumerated().map { try $0.element + offset($0.offset) })
        }
        guard case .number(let base) = value else { throw error("Wiggle needs a numeric property.") }
        return .number(try base + offset(0))
    }
}
