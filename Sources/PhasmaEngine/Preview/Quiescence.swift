import Foundation

extension EngineServices {
    /// Waits for engine-owned renders, decoders, and analyses to finish without issuing GPU work.
    public func waitUntilQuiescent(timeout: Duration) async -> Bool {
        await waitUntilIdle(timeout: timeout) { await self.isQuiescent() }
    }

    func isQuiescent() async -> Bool {
        // Gate slots are freed after the compositor has awaited its Metal completion handlers.
        let renderingIdle = await renderGate.isIdle
        return renderingIdle && analysis.isIdle && media.isQuiescent
    }
}

extension PreviewEngine {
    /// Waits for preview delivery, playback, cache filling and revalidation, then for shared engine
    /// work. Returns false on timeout or cancellation, including while active playback keeps working.
    public func waitUntilQuiescent(timeout: Duration) async -> Bool {
        await waitUntilIdle(timeout: timeout) {
            let servicesIdle = await self.services.isQuiescent()
            return servicesIdle && self.mediaWatch.isIdle && self.activity.wait(timeout: .now()) == .success
        }
    }
}

private func waitUntilIdle(timeout: Duration, check: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: max(timeout, .zero))
    while !Task.isCancelled {
        if await check() { return true }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return false }
        do { try await Task.sleep(for: min(remaining, .milliseconds(5)), tolerance: .milliseconds(1)) }
        catch { return false }
    }
    return false
}
