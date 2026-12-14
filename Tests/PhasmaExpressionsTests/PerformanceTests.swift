import Darwin
import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing

@Suite struct ExpressionPerformance {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_EXPRESSION_BENCH"] == "1"))
    func releaseMeasurements() throws {
        let thirtyLines = (["let x = value;"] + (1...28).map { "x += Math.sin(time * \($0));" } + ["x"]).joined(separator: "\n")
        let host = ScriptedHost()
        let clock = ContinuousClock()
        let compileCount = 1_000
        let compileStart = clock.now
        for _ in 0..<compileCount { _ = try ExpressionProgram(source: thirtyLines) }
        let compileSeconds = seconds(compileStart.duration(to: clock.now))
        print("W7 compile 30 lines: \(compileSeconds * 1_000_000 / Double(compileCount)) µs/compile")

        try measure("time * 90", source: "time * 90", count: 1_000_000, host: host)
        try measure("wiggle(2, 30)", source: "wiggle(2, 30)", count: 1_000_000, host: host)
        try measure("bounce", source: """
        let n = nearestKey(time).index;
        if (key(n).time > time) n--;
        if (n > 0) {
            let t = time - key(n).time;
            let v = velocityAtTime(key(n).time - 0.001);
            value + v * Math.sin(2 * Math.PI * t) * Math.exp(-2*t)
        } else { value }
        """, count: 30_000, host: host)
        try measure("100-iteration loop", source: """
        let s = 0;
        for (let i = 0; i < 100; ++i) s += i;
        s
        """, count: 3_000, host: host)

        let allocating = try ExpressionProgram(source: """
        const captured = 3;
        const functions = [1,2,3].map(x => () => x + captured);
        functions.map(f => f()).reduce((a,b) => a+b)
        """)
        let context = ExpressionContext(address: ScriptedHost.rotation, time: 0, value: .number(0))
        for _ in 0..<10_000 { _ = try allocating.evaluate(context, host: host) }
        let memoryBefore = allocatedBytes()
        var sum = 0.0
        for _ in 0..<1_000_000 { sum += try allocating.evaluate(context, host: host).number ?? .nan }
        let memoryAfter = allocatedBytes()
        let retained = memoryAfter - memoryBefore
        print("W7 retained malloc bytes across one million closure/array runs after warmup: \(retained)")
        #expect(sum == 15_000_000)
        #expect(retained < 1_048_576)
    }

    private func measure(_ label: String, source: String, count: Int, host: ScriptedHost) throws {
        let program = try ExpressionProgram(source: source)
        var context = ExpressionContext(address: ScriptedHost.rotation, time: 0, value: .number(15))
        for _ in 0..<1_000 { _ = try program.evaluate(context, host: host) }
        let clock = ContinuousClock()
        let start = clock.now
        var checksum = 0.0
        for i in 0..<count {
            context.time = Double(i % 181) / 59.94
            checksum += try program.evaluate(context, host: host).number ?? .nan
        }
        let elapsed = seconds(start.duration(to: clock.now))
        print("W7 \(label): \(Int(Double(count) / elapsed)) evaluations/s (\(count) calls, checksum \(checksum))")
        #expect(checksum.isFinite && checksum != 0)
    }

    private func allocatedBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}
