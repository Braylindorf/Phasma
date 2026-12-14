// OWNER: Interface workstream (A1; from the Shell's W8). Release measurements of the interface (pattern
// from Kinema's Bench): launch to a usable window; the main thread's time per input event, every panel up,
// for a value scrub in Effect Controls (the `ParameterEditor` calls the scrub field makes), a keyframe drag
// in the timeline and a layer drag in the viewer (their gesture handlers, fed pointer events), each beside
// the model edit alone; idle CPU with nothing playing; and how many views each panel puts in the window.
// Writes bench.txt and quits.
//
//   PHASMA_BENCH=<folder> build/Phasma.app/Contents/MacOS/Phasma      (from `scripts/bundle.sh release`)
import AppKit
import Darwin
import PhasmaCore
import PhasmaEngine

@MainActor
enum Bench {
    static func startIfRequested() -> Bool {
        guard let folder = ProcessInfo.processInfo.environment["PHASMA_BENCH"] else { return false }
        NSApp.setActivationPolicy(.accessory)
        Task {
            let dir = URL(fileURLWithPath: folder)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let report = await run()
            try? report.write(to: dir.appendingPathComponent("bench.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        return true
    }

    static var eventCount: Int { ProcessInfo.processInfo.environment["PHASMA_BENCH_EVENTS"].flatMap(Int.init).map { max($0, 1) } ?? 240 }

    static func run() async -> String {
        var lines: [String] = ["Phasma shell bench (\(ProcessInfo.processInfo.processorCount) cores)"]
        func add(_ name: String, _ value: Double, _ unit: String) { lines.append("\(name): \(String(format: "%.3f", value)) \(unit)") }

        guard let services = try? LaunchStages.measure("engine_services", { try EngineServices() }) else { return "no engine services" }
        let session = LaunchStages.measure("session") { EditorSession(services: services, usesAudioDevice: false) }
        let scratch = "phasma.diagnostics.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratch) ?? .standard
        defer { UserDefaults.standard.removePersistentDomain(forName: scratch) }
        session.useSettingsStore(defaults)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("phasma-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        // The timeline's Metal renderer compiles its shaders and pipelines when first asked for; asking
        // here, before the window, times it as a stage of its own rather than inside the first display.
        LaunchStages.measure("timeline_renderer") { _ = TimelineRenderer.shared() }
        // The probe's sections (each panel's hosting view, the workspace's layout) during construction
        // and the first layout and display, so the launch stages can be broken down by panel.
        BenchProbe.reset()
        BenchProbe.isEnabled = true
        let controller = LaunchStages.measure("window_and_workspace") {
            MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900),
                                 layoutDefaults: defaults, recoveryDirectory: temp.appending(path: "Recovery"), autosaves: false)
        }
        guard let window = controller.window else { return "no window" }
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        LaunchStages.measure("first_layout") { window.contentView?.layoutSubtreeIfNeeded() }
        LaunchStages.measure("order_front") { window.orderFrontRegardless() }
        LaunchStages.measure("first_display") { window.displayIfNeeded() }
        BenchProbe.isEnabled = false
        add("launch_to_window_s", Date().timeIntervalSince(PhasmaLauncher.processStart), "s (process start to a laid-out, displayed main window)")
        lines += LaunchStages.report()
        lines.append("  window construction, first layout and first display by section (exclusive, main-thread CPU):")
        for (name, total) in BenchProbe.exclusive.sorted(by: { $0.value > $1.value }).prefix(10) {
            lines.append("    \(name): \(String(format: "%.1f", total * 1000)) ms")
        }
        BenchProbe.reset()

        let urls = (try? await Task.detached { try DemoMedia.make(in: temp, seconds: 3) }.value) ?? []
        await DemoProject.build(session: session, urls: urls)
        controller.state.show(.effectControls)
        controller.state.show(.character)
        guard let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }) else { return lines.joined(separator: "\n") }
        session.selectLayers([title.id])
        session.applyEffect(DemoProject.probeDescriptor.id)
        session.selectLayers([title.id])
        for _ in 0..<20 { await pump(window) }

        func count(_ view: NSView) -> Int { 1 + view.subviews.reduce(0) { $0 + count($1) } }
        let workspace = controller.workspace!
        let groups = PanelSlot.allCases.compactMap { slot in workspace.groups[slot].map { "\(slot.rawValue) \(count($0))" } }
        lines.append("views: \(window.contentView.map(count) ?? 0) in the window (" + groups.joined(separator: ", ") + ", status bar \(count(workspace.status)))")
        lines.append("layers: \(session.composition?.layers.count ?? 0); shown panels: " + PanelSlot.allCases.compactMap { controller.state.layout.shown(in: $0)?.title }.joined(separator: ", "))

        // The loop's own cost: the same 120 Hz cadence with nothing changing. Taken only once the
        // engine has settled after the edits above, and as the least of three runs: Round 5B found
        // this baseline swallowing whatever the panels, the viewer and the engine were still doing
        // (0.15 to 1.1 ms from run to run on one binary), which made the three "beyond the loop"
        // rows below swing by as much and pass or miss by accident.
        await waitUntilEngineSettles(session)
        var baseline = Double.infinity
        for _ in 0..<3 {
            let (idleLoop, idleEvents) = await paced(window, events: 240) { _ in }
            baseline = min(baseline, idleLoop / Double(idleEvents))
        }
        add("pacing_baseline_per_event_ms", baseline * 1000, "ms (the loop alone, nothing changing)")

        // A scrub of the probe effect's Amount: the model edit alone, then the whole path.
        let lead = session.composition?.layer(title.id)
        if let lead, let effect = lead.effects.first(where: { $0.typeID == DemoProject.probeDescriptor.id }), let base = session.composition {
            let path = PropertyPath(["effects", effect.id.uuidString, "amount"])
            let start = BenchProbe.threadCPU()
            let time = session.currentTime
            for step in 1...240 {
                var changed = base
                changed.setValue(.number(Double(step % 100)), of: path, layer: lead.id, at: time)
                _ = changed.validateCheap()
            }
            let model = (BenchProbe.threadCPU() - start) / 240
            add("scrub_model_edit_per_event_ms", model * 1000, "ms (the value change on a copy of the composition)")
            let editor = controller.editor
            editor.beginScrub()
            BenchProbe.isEnabled = true
            BenchProbe.reset()
            let (cpu, events) = await paced(window, events: eventCount) { step in
                editor.scrub(path, layers: [lead.id], leadID: lead.id, component: nil, by: Double(step % 50))
            }
            BenchProbe.isEnabled = false
            editor.endScrub(name: "Change Amount")
            let perEvent = cpu / Double(events)
            add("scrub_main_thread_per_event_ms", perEvent * 1000, "ms (everything the main thread did per scrub event, every panel up)")
            add("scrub_beyond_model_per_event_ms", max(perEvent - baseline - model, 0) * 1000,
                "ms (minus the loop's own cost and the model edit; goal ≤ 1)")
            lines += breakdown(events: events, top: 8)
            lines.append("  undo after the scrub: \(session.undoName ?? "none")")

        }

        // A keyframe drag in the timeline: the model edit alone, then the whole path, the opacity key of
        // the title moving one frame per event and back.
        let timeline = controller.workspace.timeline
        if let lead, let base = session.composition, lead.transform.opacity.keyframes.count >= 2 {
            session.selectLayers([lead.id])
            timeline.outline.expandedLayers.insert(lead.id)
            timeline.outline.expandedGroups.insert(GroupKey(layerID: lead.id, path: PropertyPath(["transform"])))
            timeline.outlineDidChange()
            for _ in 0..<5 { await pump(window) }
            let key = lead.transform.opacity.keyframes[1]
            let locator = KeyframeLocator(layerID: lead.id, path: .opacity, keyframeID: key.id)
            let rate = base.frameRate
            let start = BenchProbe.threadCPU()
            for step in 1...240 {
                var changed = base
                _ = changed.moveKeyframes([locator], by: rate.time(ofFrame: step % 12 - 6))
                _ = changed.validateCheap()
            }
            let model = (BenchProbe.threadCPU() - start) / 240
            add("keyframe_drag_model_edit_per_event_ms", model * 1000, "ms (moving the key on a copy of the composition)")
            if let row = timeline.rows.firstIndex(where: { $0.layerID == lead.id && $0.path == .opacity }) {
                timeline.scrollToReveal(row: row)
                for _ in 0..<3 { await pump(window) }
                let span = timeline.metrics.rowSpan(row)
                let keyX = timeline.timeFrame.minX + timeline.metrics.x(for: lead.startTime + key.time)
                let y = (span.top + span.bottom) / 2
                func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                lines.append("  key hit: \(timeline.hit(CGPoint(x: keyX, y: y)))")
                timeline.inputMouseDown(at: CGPoint(x: keyX, y: y), event: event(.leftMouseDown, keyX))
                BenchProbe.isEnabled = true
                BenchProbe.reset()
                resetGestureCosts([timeline])
                let frame = timeline.metrics.width(of: rate.frameDuration)
                let (cpu, events) = await paced(window, events: eventCount) { step in
                    let x = keyX + CGFloat(step % 12 - 6) * frame + 0.25
                    timeline.inputMouseDragged(to: CGPoint(x: x, y: y), event: event(.leftMouseDragged, x))
                }
                BenchProbe.isEnabled = false
                timeline.inputMouseUp(at: CGPoint(x: keyX, y: y), event: event(.leftMouseUp, keyX))
                let perEvent = cpu / Double(events)
                add("keyframe_drag_main_thread_per_event_ms", perEvent * 1000, "ms (everything the main thread did per drag event, every panel up)")
                add("keyframe_drag_beyond_model_per_event_ms", max(perEvent - baseline - model, 0) * 1000, "ms (goal ≤ 1)")
                lines += breakdown(events: events, top: 8)
                lines += gestureCostLines([timeline], events: events)
                lines.append("  undo after the drag: \(session.undoName ?? "none")")
            }
        }

        // A layer drag in the viewer: the title moved about its place, one pointer event per frame.
        let viewer = controller.workspace.viewerPanel.viewer
        if let lead = session.composition?.layer(title.id), let base = session.composition {
            session.selectLayers([lead.id])
            for _ in 0..<5 { await pump(window) }
            let poses = viewer.controller.poses(for: [lead.id], in: base)
            let time = session.currentTime
            let start = BenchProbe.threadCPU()
            for step in 1...240 {
                let changed = TransformDrag.move([lead.id], by: Vec2(Double(step % 40), 0), in: base, poses: poses, at: time)
                _ = changed.validateCheap()
            }
            let model = (BenchProbe.threadCPU() - start) / 240
            add("layer_drag_model_edit_per_event_ms", model * 1000, "ms (moving the layer on a copy of the composition)")
            if let pose = poses[lead.id] {
                let box = pose.compositionBox
                let origin = viewer.controller.mapping.view(Vec2(box.x + box.width / 2, box.y + box.height / 2))
                viewer.controller.mouseDown(PointerEvent(location: origin))
                BenchProbe.isEnabled = true
                BenchProbe.reset()
                resetGestureCosts([viewer.controller])
                let (cpu, events) = await paced(window, events: eventCount) { step in
                    viewer.controller.mouseDragged(PointerEvent(location: CGPoint(x: origin.x + CGFloat(step % 40) + 4, y: origin.y)))
                }
                BenchProbe.isEnabled = false
                viewer.controller.mouseUp(PointerEvent(location: origin))
                let perEvent = cpu / Double(events)
                add("layer_drag_main_thread_per_event_ms", perEvent * 1000, "ms (everything the main thread did per drag event, every panel up)")
                add("layer_drag_beyond_model_per_event_ms", max(perEvent - baseline - model, 0) * 1000, "ms (goal ≤ 1)")
                lines += breakdown(events: events, top: 8)
                lines += gestureCostLines([viewer.controller], events: events)
                lines.append("  undo after the drag: \(session.undoName ?? "none")")
            }
        }

        // Idle: nothing playing, nothing changing, for three seconds, once the preview has settled
        // (after edits the engine re-checks and fills the cache at utility QoS: that is not idle).
        for _ in 0..<20 { await pump(window) }
        let settle = await waitUntilEngineSettles(session)
        lines.append("idle_settle_s: \(String(format: "%.3f", settle)) s (until nothing played, cached or rendered and the process used under 2% for 0.5 s)")
        let idle = await IdleSample.take(seconds: 3)
        add("idle_cpu_percent", idle.processCPU / idle.wall * 100, "% of one core (3 s, nothing playing, the whole process)")
        add("idle_main_thread_cpu_percent", idle.mainCPU / idle.wall * 100, "% of one core (the main thread alone)")
        lines.append("idle_gpu_commands: \(idle.activity.submissions) command buffers (3 s idle; goal 0)")
        for activity in Activity.allCases {
            lines.append("  \(activity): \(idle.activity[activity])")
        }
        lines.append("idle_main_thread_wakeups: \(idle.mainWakeups) (the main run loop woke this many times in 3 s: timers, display links, events)")
        if let wakeups = idle.processWakeups {
            lines.append("idle_process_wakeups: \(wakeups) (package idle exits and interrupt wakeups for the whole process in 3 s)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Runs `body` `events` times at 120 Hz with the run loop turning between, and returns the main
    /// thread's CPU over the whole span (so work coalesced between events is counted).
    static func paced(_ window: NSWindow, events: Int, _ body: (Int) -> Void) async -> (Double, Int) {
        let start = BenchProbe.threadCPU()
        for step in 0..<events {
            BenchProbe.measure("event (model change, session, engine)") { body(step) }
            BenchProbe.measure("pass: layout") { window.contentView?.layoutSubtreeIfNeeded() }
            BenchProbe.measure("pass: display") { window.displayIfNeeded() }
            try? await Task.sleep(for: .microseconds(8_333))
        }
        for _ in 0..<3 { await pump(window) }
        return (BenchProbe.threadCPU() - start, events)
    }

    /// Waits (up to ten seconds) until nothing plays, fills the cache or renders, and then until the
    /// process uses under 2% of a core for half a second: the engine's background revalidation after
    /// the edits above has finished. Returns how long it waited.
    @discardableResult
    static func waitUntilEngineSettles(_ session: EditorSession) async -> Double {
        let begin = CACurrentMediaTime(), deadline = begin + 10
        let extras = session.extras
        while CACurrentMediaTime() < deadline, extras.isPlaying || extras.isCaching || extras.renderQueue.isRendering || !session.allJobs.isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // The engine says when its own queues are empty: preview and revalidation, decoders, analysis.
        _ = await session.preview.waitUntilQuiescent(timeout: .seconds(5))
        _ = await session.services.waitUntilQuiescent(timeout: .seconds(5))
        // The cache-size readout is read half a second after activity stops.
        while CACurrentMediaTime() < deadline, extras.cacheReadingPending { try? await Task.sleep(for: .milliseconds(50)) }
        while CACurrentMediaTime() < deadline {
            let start = BenchProbe.processCPU(), wall = CACurrentMediaTime()
            try? await Task.sleep(for: .milliseconds(500))
            if (BenchProbe.processCPU() - start) / (CACurrentMediaTime() - wall) < 0.02 { break }
        }
        return CACurrentMediaTime() - begin
    }

    /// The probe's sections by exclusive time (nested sections left out, so the rows add up), most first.
    static func breakdown(events: Int, top: Int) -> [String] {
        let rows = BenchProbe.exclusive.sorted { $0.value > $1.value }.prefix(top).map { name, total in
            "  \(name): \(String(format: "%.3f", total / Double(events) * 1000)) ms/event"
        }
        return ["  exclusive time per section (sum \(String(format: "%.3f", BenchProbe.outermost / Double(events) * 1000)) ms/event):"] + rows
    }

    static func pump(_ window: NSWindow) async {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(16))
    }
}

private extension Composition {
    /// The part of validation a value change can affect (keeps the model figure honest without the
    /// whole project's validation, which the session runs once per commit, not per preview).
    func validateCheap() -> Bool { layers.allSatisfy { $0.inPoint < $0.outPoint } }
}
