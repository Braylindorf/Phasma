// OWNER: Timeline workstream. The offscreen drawing path: every panel state draws in light and dark, and
// the pixels say what is where (rows under the outline, bars under the time area, the playhead line).
// Set PHASMA_TIMELINE_SNAPSHOTS=<dir> to keep the PNGs for the design pass.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct TimelineSnapshotTests {
    @Test func everyStateDrawsInBothThemes() throws {
        let services = try EngineServices()
        let keep = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_SNAPSHOTS"]
        let directory = keep.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("timeline-snapshots-\(UUID().uuidString)")
        defer { if keep == nil { try? FileManager.default.removeItem(at: directory) } }
        let files = try TimelineSnapshots.render(to: directory, services: services)
        #expect(files.count == TimelinePanelView.SnapshotState.allCases.count * 2)
        for file in files {
            let data = try Data(contentsOf: file)
            #expect(data.count > 10_000, "\(file.lastPathComponent) is suspiciously small")
        }
    }
}
