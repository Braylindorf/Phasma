// Polyphase windowed-sinc resampling follows the KinemaAudio fractional-delay kernel design.
import Foundation

struct SampleKernel: Sendable {
    let radius = 12
    let phases = 256
    var taps: Int { radius * 2 + 1 }
    let table: [Float]

    init(speed: Double) {
        let radius = self.radius
        let phases = self.phases
        let cutoff = min(1, 1 / speed)
        var coefficients: [Float] = []
        coefficients.reserveCapacity((phases + 1) * (2 * radius + 1))
        for phase in 0...phases {
            let fraction = Double(phase) / Double(phases)
            let row: [Double] = (-radius...radius).map {
                let distance = Double($0) - fraction
                let argument = Double.pi * cutoff * distance
                let sinc = argument == 0 ? 1 : sin(argument) / argument
                // Hann window on the fractional support, normalized for unity DC gain.
                let window = abs(distance) <= Double(radius) ? (1 + cos(.pi * distance / Double(radius))) / 2 : 0
                return sinc * window
            }
            let sum = row.reduce(0, +)
            coefficients.append(contentsOf: row.map { Float($0 / sum) })
        }
        table = coefficients
    }
}
