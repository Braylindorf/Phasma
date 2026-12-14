// OWNER: lead. The self-test's Round 4 (polish) tour, in the live window: leaving in-place text by
// clicking away (the Type tool stays, nothing new is made, plain keys are shortcuts again), focus rings
// only after keyboard navigation, Animation ▸ Separate Dimensions, and — when PHASMA_SELFTEST_FOOTAGE
// names a movie — that movie played in a composition of its own and in a 1080p30 one, with the
// playback statistics, the viewer's presented frames and the process footprint written to the log.
//
// Pointer presses and keys go through `WindowInput` first, as the app's event monitor does for real
// events (`NSApp.sendEvent` doesn't run local monitors).
import AppKit
import Darwin
import PhasmaCore
import PhasmaEngine

extension SelfTest {
    static func polish(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        session.addComposition(Composition(name: "Self Test Polish", size: PixelSize(width: 640, height: 360), duration: MediaTime(seconds: 2)))
        controller.state.show(.timeline)
        await settle(window, 8)
        await textClickOutCheck(controller, log: log)
        await focusRingCheck(controller, log: log)
        await separateDimensionsCheck(controller, log: log)
        if let path = ProcessInfo.processInfo.environment["PHASMA_SELFTEST_FOOTAGE"], !path.isEmpty {
            await footagePlaybackCheck(controller, log: log, url: URL(fileURLWithPath: path))
        } else {
            log.skip("footage playback", "set PHASMA_SELFTEST_FOOTAGE to a movie to measure it")
        }
    }

    // MARK: Events through the app's monitor

    static func monitoredClick(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            if let passed = WindowInput.willDispatch(event, in: window) { NSApp.sendEvent(passed) }
        }
        TextEditingFocus.clearPendingPress()
    }

    static func monitoredKey(_ window: NSWindow, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { continue }
            if type == .keyDown {
                if let passed = WindowInput.willDispatch(event, in: window) { NSApp.sendEvent(passed) }
            } else {
                NSApp.sendEvent(event)
            }
        }
    }

    /// A point of the composition, in window coordinates.
    static func windowPoint(_ controller: MainWindowController, composition point: Vec2) -> NSPoint? {
        let viewer = controller.workspace.viewerPanel.viewer
        guard let composition = controller.session.composition, composition.size.width > 0 else { return nil }
        let rect = viewer.viewer.pictureRect
        let x = rect.minX + rect.width * point.x / Double(composition.size.width)
        let y = rect.minY + rect.height * point.y / Double(composition.size.height)
        return viewer.viewer.convert(NSPoint(x: x, y: y), to: nil)
    }

    // MARK: Text

    static func textClickOutCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let viewer = controller.workspace.viewerPanel.viewer
        guard let start = windowPoint(controller, composition: Vec2(120, 120)),
              let away = windowPoint(controller, composition: Vec2(520, 300)) else {
            log.check("leaving text by clicking away", false, "no picture to click in")
            return
        }
        let layersBefore = session.composition?.layers.count ?? 0
        session.tool = .text
        await settle(window)
        monitoredClick(window, at: start)
        await settle(window)
        let began = viewer.controller.textController != nil
        monitoredKey(window, "H", [.shift], keyCode: 4)
        monitoredKey(window, "i", keyCode: 34)
        await settle(window)
        monitoredClick(window, at: away)
        await settle(window, 8)
        let text = session.composition?.layers.first?.source.text?.sourceText.value(at: .zero).text?.text
        let layersAfter = session.composition?.layers.count ?? 0
        log.check("a click away ends text editing and makes nothing new",
                  began && viewer.controller.textController == nil && layersAfter == layersBefore + 1
                    && session.undoName == "New Text Layer" && text == "Hi" && session.tool == .text,
                  "began \(began), editing \(viewer.controller.textController != nil), layers \(layersBefore) → \(layersAfter), undo \(session.undoName ?? "none"), text \(text ?? "none"), tool \(session.tool)")
        monitoredKey(window, "v", keyCode: 9)
        await settle(window)
        log.check("after editing, V is the Selection tool again", session.tool == .selection, "tool \(session.tool)")
    }

    // MARK: Focus rings

    static func focusRingCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window else { return }
        let timeline = controller.workspace.timeline
        let point = timeline.convert(NSPoint(x: timeline.bounds.midX, y: timeline.bounds.midY), to: nil)
        monitoredClick(window, at: point)
        await settle(window)
        let afterClick = FocusVisibility.showsRing(in: window)
        monitoredKey(window, "\t", keyCode: 48)
        await settle(window)
        let afterTab = FocusVisibility.showsRing(in: window)
        monitoredClick(window, at: point)
        await settle(window)
        let afterSecondClick = FocusVisibility.showsRing(in: window)
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        log.check("focus rings show after Tab and hide on a click",
                  voiceOver ? afterTab : (!afterClick && afterTab && !afterSecondClick),
                  "after click \(afterClick), after Tab \(afterTab), after a second click \(afterSecondClick), VoiceOver \(voiceOver)")
    }

    // MARK: Separate Dimensions

    static func separateDimensionsCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        guard let layer = session.composition?.layers.first else { log.check("Separate Dimensions", false, "no layer"); return }
        session.selectLayers([layer.id])
        perform(Command.separateDimensions.selector)
        await settle(window)
        let separated = session.composition?.layer(layer.id)?.isPositionSeparated == true
        let checked = findItem(Command.separateDimensions.selector).map { item -> Bool in
            item.menu?.update()
            return item.state == .on
        } ?? false
        perform(Command.separateDimensions.selector)
        await settle(window)
        let joined = session.composition?.layer(layer.id)?.isPositionSeparated == false
        log.check("Animation ▸ Separate Dimensions separates, shows checked, and joins again", separated && checked && joined
                    && session.undoName == "Join Dimensions",
                  "separated \(separated), checked \(checked), joined \(joined), undo \(session.undoName ?? "none")")
    }

    // MARK: Footage playback

    static func footagePlaybackCheck(_ controller: MainWindowController, log: Log, url: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            log.skip("footage playback", "\(url.lastPathComponent) can't be read")
            return
        }
        let imported = await session.importLayerSources([url])
        guard let assetID = imported.first, session.project.asset(assetID) != nil else {
            log.check("footage imports", false, "nothing imported from \(url.lastPathComponent)")
            return
        }
        // The movie's own composition (New Comp from Selection), then the movie in a 1080p30 one.
        session.selectedItemIDs = [assetID]
        if session.newCompositionFromSelection() != nil {
            await playAndMeasure(controller, log: log, label: "own composition")
        }
        session.addComposition(Composition(name: "Self Test 1080p30", size: PixelSize(width: 1920, height: 1080), frameRate: .fps30,
                                           duration: MediaTime(seconds: 30)))
        session.addItemsAsLayers([assetID], at: .zero)
        await settle(window, 8)
        await playAndMeasure(controller, log: log, label: "1080p30 composition")
    }

    static func playAndMeasure(_ controller: MainWindowController, log: Log, label: String, seconds: Double = 20) async {
        guard let window = controller.window, let composition = controller.session.composition else { return }
        let session = controller.session
        let viewer = controller.workspace.viewerPanel.viewer.viewer
        session.goTo(.zero)
        await settle(window, 10)
        let visible = window.occlusionState.contains(.visible)
        let presentedBefore = viewer.presentedFrameCount
        var peak = footprint()
        var windows: [Int] = []
        monitoredKey(window, " ", keyCode: 49)
        let started = CACurrentMediaTime()
        var lastDelivered = 0, nextMark = started + 2
        while CACurrentMediaTime() - started < seconds {
            try? await Task.sleep(for: .milliseconds(250))
            peak = max(peak, footprint())
            if CACurrentMediaTime() >= nextMark {
                let delivered = session.preview.playbackStatistics.deliveredFrames
                windows.append(delivered - lastDelivered)
                lastDelivered = delivered
                nextMark += 2
            }
        }
        let statistics = session.preview.playbackStatistics
        let elapsed = CACurrentMediaTime() - started
        let presented = viewer.presentedFrameCount - presentedBefore
        monitoredKey(window, " ", keyCode: 49)
        await settle(window)
        let target = composition.frameRate.fps
        let presentedRate = Double(presented) / elapsed
        let gb = Double(peak) / 1_000_000_000
        log.write(String(format: "NOTE footage playback (%@): %dx%d at %.3f fps — delivered %d, dropped %d, rolling %.1f fps, presented %.1f fps%@, prepare %.1f ms, RAM hits %.0f%%, scale %.2f, peak footprint %.2f GB, 2 s windows %@",
                         label, composition.size.width, composition.size.height, target, statistics.deliveredFrames, statistics.droppedFrames,
                         statistics.deliveredFramesPerSecond ?? 0, presentedRate, visible ? "" : " (window covered)",
                         statistics.preparationMilliseconds ?? 0, (statistics.cacheHitFraction ?? 0) * 100, statistics.deliveredScale, gb,
                         windows.map(String.init).joined(separator: ",")))
        let total = statistics.deliveredFrames + statistics.droppedFrames
        let dropRate = total > 0 ? Double(statistics.droppedFrames) / Double(total) : 1
        log.check("footage plays in real time (\(label))", total > 0 && dropRate <= 0.01 && statistics.deliveredScale == 1,
                  "dropped \(statistics.droppedFrames) of \(total), scale \(statistics.deliveredScale)")
        if visible {
            log.check("the viewer presents footage in real time (\(label))", presentedRate >= target * 0.95,
                      String(format: "%.1f of %.3f fps", presentedRate, target))
        } else {
            log.skip("the viewer presents footage in real time (\(label))", "the window is covered, so nothing is drawn")
        }
        log.check("footage playback stays within the memory goal (\(label))", gb <= 2.5, String(format: "%.2f GB", gb))
    }

    /// The process's physical footprint, in bytes (what Activity Monitor shows as Memory).
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
