import Foundation
import PhasmaAudio
import PhasmaCore

/// Playback waits on composition frame boundaries. Tests can advance this clock one frame at a time.
protocol PreviewClock: Sendable {
    var time: MediaTime { get }
    func start(at time: MediaTime) throws
    func waitForFirstFrame() async throws
    func wait(until time: MediaTime) async throws
    /// Lets a controlled clock step after a look-ahead picture is ready for this deadline.
    func didPrepareFrame(for deadline: MediaTime)
    func stop()
}

extension PreviewClock {
    func waitForFirstFrame() async throws {}
    func didPrepareFrame(for deadline: MediaTime) {}
}

struct OutputClock: PreviewClock {
    let output: AudioOutput
    var time: MediaTime { output.currentTime }
    func start(at time: MediaTime) throws { try output.start(at: time) }
    func stop() { output.stop() }

    func waitForFirstFrame() async throws {
        let target = time
        while !output.isPresenting {
            try await Task.sleep(for: .milliseconds(1))
        }
        try await wait(until: target)
    }

    func wait(until target: MediaTime) async throws {
        while time < target {
            let remaining = target - time
            try await Task.sleep(for: .seconds(min(remaining.seconds, 0.05)))
        }
    }
}
