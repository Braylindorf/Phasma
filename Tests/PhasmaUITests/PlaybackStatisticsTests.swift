// OWNER: Shell workstream. View ▸ Show Playback Statistics: the readout's words, its timer (only while
// playing or caching), the numbers left after stopping, and the menu item showing and hiding it.
import AppKit
import Foundation
import SwiftUI
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct PlaybackStatisticsTests {
    private func statistics(delivered: Double? = nil, target: Double = 30, dropped: Int = 0, scale: Double = 1) -> PlaybackStatistics {
        var s = PlaybackStatistics()
        s.deliveredFramesPerSecond = delivered
        s.targetFramesPerSecond = target
        s.droppedFrames = dropped
        s.deliveredScale = scale
        return s
    }

    /// Runs the main run loop until `condition` holds (or a generous limit passes).
    private func wait(until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(10)
        while !condition() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func session() throws -> EditorSession {
        let session = EditorSession(services: try TimelineHarness.services(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Main", size: PixelSize(width: 320, height: 180), duration: MediaTime(seconds: 2)))
        return session
    }

    @Test func theReadoutWordsItsNumbers() {
        #expect(PlaybackStatisticsFormat.summary(statistics(delivered: 29.94, dropped: 1)) == "29.9 / 30 fps · 1 dropped · Full")
        #expect(PlaybackStatisticsFormat.summary(statistics(delivered: nil, target: 30000.0 / 1001.0, scale: 0.25)) == "— / 29.97 fps · 0 dropped · Quarter")
        #expect(PlaybackStatisticsFormat.summary(statistics(delivered: 11.96, target: 24000.0 / 1001.0, dropped: 12, scale: 0.5)) == "12.0 / 23.98 fps · 12 dropped · Half")
        #expect(PlaybackStatisticsFormat.summary(statistics(delivered: 59.8, target: 60), shutter: SIMD2(4, 16))
            == "59.8 / 60 fps · 0 dropped · Full · Blur 4/16")
        #expect(PlaybackStatisticsFormat.resolution(1.0 / 3.0) == "Third" && PlaybackStatisticsFormat.resolution(0.75) == "75%")
        #expect(PlaybackStatisticsFormat.rate(0) == "—" && PlaybackStatisticsFormat.rate(60) == "60")
        var caching = statistics()
        caching.isCaching = true
        caching.cachedFrames = 12
        caching.rangeFrames = 60
        #expect(PlaybackStatisticsFormat.summary(caching) == "Caching 12 / 60 · Full")
        // What isn't known yet reads "—" in the detail.
        let rows = Dictionary(uniqueKeysWithValues: PlaybackStatisticsFormat.details(PlaybackStatisticsSnapshot(statistics: statistics())))
        #expect(rows["Delivered"] == "—" && rows["Preparing a frame"] == "—" && rows["From the RAM preview"] == "—" && rows["Presented"] == "—")
        var known = statistics(delivered: 30)
        known.preparationMilliseconds = 8.25
        known.cacheHitFraction = 0.854
        let full = Dictionary(uniqueKeysWithValues: PlaybackStatisticsFormat.details(PlaybackStatisticsSnapshot(statistics: known, presented: .rate(29.84))))
        #expect(full["Delivered"] == "30.0 fps of 30" && full["Presented"] == "29.8 fps")
        #expect(full["Preparing a frame"] == "8.2 ms uncached" || full["Preparing a frame"] == "8.3 ms uncached")
        #expect(full["From the RAM preview"] == "85%")
        let covered = Dictionary(uniqueKeysWithValues: PlaybackStatisticsFormat.details(PlaybackStatisticsSnapshot(statistics: known, presented: .covered)))
        #expect(covered["Presented"]?.contains("covered") == true)
    }

    @Test func theTimerSleepsWhileNothingPlays() throws {
        let session = try session()
        let monitor = PlaybackStatisticsMonitor(session: session)
        var reads = 0
        monitor.read = { reads += 1; return PlaybackStatistics() }
        let owner = NSObject()
        var shown: [PlaybackStatisticsSnapshot] = []
        monitor.addListener(owner) { shown.append($0) }
        // Shown while idle: one reading, no timer.
        #expect(shown.count == 1 && reads == 1)
        #expect(!monitor.isTimerRunning)
        RunLoop.main.run(until: Date().addingTimeInterval(Theme.Statistics.interval * 3))
        #expect(monitor.wakeups == 0 && reads == 1 && !monitor.isTimerRunning)
    }

    @Test func playingTicksAndStoppingLeavesTheFinalNumbers() throws {
        let session = try session()
        let monitor = PlaybackStatisticsMonitor(session: session)
        var playing = statistics(delivered: 29.9, dropped: 1)
        playing.isPlaying = true
        monitor.read = { playing }
        var clock = 0.0
        monitor.now = { clock }
        var count = 0
        monitor.presentedSample = { .init(count: count, isVisible: true) }
        let label = PlaybackStatisticsLabel(monitor: monitor)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(label)
        // Not playing: no timer even with the readout showing.
        #expect(!monitor.isTimerRunning)
        session.extras.isPlaying = true
        monitor.factsDidChange()
        #expect(monitor.isTimerRunning)
        wait { monitor.wakeups >= 2 }
        #expect(monitor.wakeups >= 2)
        #expect(label.text == "29.9 / 30 fps · 1 dropped · Full")
        // The viewer's presented rate over the same second: 30 frames in one second.
        for step in 1...4 {
            clock = Double(step) * 0.25
            count = step * 15 / 2
            monitor.sample(final: false)
        }
        #expect({ if case .rate(let fps) = monitor.snapshot.presented { return abs(fps - 30) < 1.01 } else { return false } }())
        // Stop: the timer stops and the last reading stays, with the stop's own counts.
        var stopped = statistics(delivered: nil, dropped: 3)
        stopped.isPlaying = false
        playing = stopped
        session.extras.isPlaying = false
        monitor.factsDidChange()
        #expect(!monitor.isTimerRunning)
        #expect(label.text == "29.9 / 30 fps · 3 dropped · Full")
        let wakeups = monitor.wakeups
        RunLoop.main.run(until: Date().addingTimeInterval(Theme.Statistics.interval * 3))
        #expect(monitor.wakeups == wakeups)
        // A covered viewer has no presentation sample, and says so.
        monitor.presentedSample = { .init(count: count, isVisible: false) }
        session.extras.isPlaying = true
        monitor.factsDidChange()
        #expect(monitor.snapshot.presented == .covered)
        session.extras.isPlaying = false
        monitor.factsDidChange()
        // Hidden readout: no listener, no timer.
        label.removeFromSuperview()
        session.extras.isPlaying = true
        monitor.factsDidChange()
        #expect(!monitor.isTimerRunning)
    }

    @Test func theMenuItemShowsAndHidesTheReadout() throws {
        let session = try session()
        let suite = "phasma.tests.statistics.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let actions = WorkspaceActions(session: session)
        actions.settings = settings
        let item = try #require(MainMenu.build().items.lazy.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(WorkspaceActions.togglePlaybackStatistics(_:)) })
        #expect(item.title == "Show Playback Statistics")
        #expect(actions.validateMenuItem(item) && item.state == .off)
        let host = NSHostingView(rootView: StatusBar(session: session, observer: SessionObserver(session: session), settings: settings))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: Theme.statusHeight)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func readout() -> PlaybackStatisticsLabel? {
            host.layoutSubtreeIfNeeded()
            var stack: [NSView] = [host]
            while let view = stack.popLast() {
                if let label = view as? PlaybackStatisticsLabel { return label }
                stack.append(contentsOf: view.subviews)
            }
            return nil
        }
        #expect(readout() == nil)
        actions.togglePlaybackStatistics(item)
        #expect(settings.showsPlaybackStatistics && defaults.bool(forKey: "phasma.showsPlaybackStatistics"))
        #expect(actions.validateMenuItem(item) && item.state == .on)
        wait { readout() != nil }
        let label = try #require(readout())
        #expect(label.text == "— / 30 fps · 0 dropped · Full")
        actions.togglePlaybackStatistics(item)
        wait { readout() == nil }
        #expect(readout() == nil && item.state == .on && actions.validateMenuItem(item) && item.state == .off)
        // Persisted: a fresh settings object reads it back.
        #expect(AppSettings(defaults: defaults).showsPlaybackStatistics == false)
    }

    /// With `PHASMA_STATISTICS_SNAPSHOTS=<dir>`, draws the readout and its popover's table, light and
    /// dark, to PNGs for looking at.
    @Test func snapshotsOfTheReadout() throws {
        guard let dir = ProcessInfo.processInfo.environment["PHASMA_STATISTICS_SNAPSHOTS"] else { return }
        let session = try session()
        let monitor = PlaybackStatisticsMonitor(session: session)
        var s = statistics(delivered: 29.94, dropped: 1)
        s.isPlaying = true
        s.deliveredFrames = 287
        s.preparationMilliseconds = 9.4
        s.cacheHitFraction = 0.42
        s.cachedFrames = 120
        s.rangeFrames = 300
        monitor.read = { s }
        monitor.presentedSample = { .init(count: 0, isVisible: false) }
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let label = PlaybackStatisticsLabel(monitor: monitor)
            let detail = PlaybackStatisticsDetailView()
            monitor.sample(final: false)
            detail.show(monitor.snapshot)
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 360))
            box.wantsLayer = true
            box.appearance = NSAppearance(named: appearance)
            box.layer?.backgroundColor = Theme.NS.surface.cgColor(in: box.appearance!)
            label.frame = NSRect(x: 0, y: 330, width: PlaybackStatisticsLabel.width, height: Theme.statusHeight)
            let window = NSWindow(contentRect: box.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = box
            box.addSubview(label)
            detail.frame = NSRect(origin: .zero, size: detail.fittingSize)
            box.addSubview(detail)
            box.layoutSubtreeIfNeeded()
            monitor.sample(final: false)
            let rep = try #require(box.bitmapImageRepForCachingDisplay(in: box.bounds))
            box.cacheDisplay(in: box.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("statistics-\(appearance == .aqua ? "light" : "dark").png"))
            window.close()
        }
    }
}
