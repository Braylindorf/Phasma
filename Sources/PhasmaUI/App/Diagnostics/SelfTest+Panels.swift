// OWNER: Interface workstream (A1). The self-test's tour of the real panels in the live window, every
// action a real AppKit event sent through `NSApp.sendEvent` (mouse downs, drags and ups at window points;
// key downs that the menu bar or the focused view takes) or a real drop on the view that takes it:
// keyframes dragged in the timeline, a graph handle dragged, a layer bar trimmed, a parent pick whip, a
// layer moved and scaled in the viewer, a mask drawn with the pen, a shape drawn, text typed in place,
// an effect dropped on a layer, both Metal panels presenting frames, and a ProRes 4444 render read back
// with its alpha. Checks that need a visible window skip, saying why, when it is covered.
@preconcurrency import AVFoundation
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaVector
import ImageIO

extension SelfTest {
    static func panels(_ controller: MainWindowController, log: Log, temp: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let workspace = controller.workspace!
        let timeline = workspace.timeline
        let viewerView = workspace.viewerPanel.viewer

        // A composition of our own, so the geometry is known: a backdrop, a card and a title.
        let comp = Composition(name: "Self Test Panels", size: PixelSize(width: 1280, height: 720), duration: MediaTime(seconds: 4))
        session.addComposition(comp)
        guard let composition = session.composition else { log.check("a composition for the panels", false, "none"); return }
        var card = Layer.solid(name: "Card", color: RGBAColor(red: 0.9, green: 0.3, blue: 0.2), size: PixelSize(width: 320, height: 180), in: composition)
        card.transform.position.base = .vec2(Vec2(640, 360))
        let backdrop = Layer.solid(name: "Backdrop", color: RGBAColor(red: 0.1, green: 0.12, blue: 0.2), size: composition.size, in: composition)
        session.addLayer(backdrop)
        session.addLayer(card)
        session.editComposition("Animate Card") { c in
            c.updateLayer(card.id) { layer in
                layer.transform.opacity.insertKeyframe(Keyframe(time: MediaTime(seconds: 1), value: .number(0)))
                layer.transform.opacity.insertKeyframe(Keyframe(time: MediaTime(seconds: 2), value: .number(100)))
            }
        }
        session.selectLayers([card.id])
        session.goTo(.zero)
        controller.state.show(.timeline)
        await settle(window, 10)

        await timelineChecks(controller, card: card.id, backdrop: backdrop.id, log: log)
        await viewerChecks(controller, card: card.id, log: log)
        await dropChecks(controller, card: card.id, log: log)
        await presentationChecks(controller, timeline: timeline, viewer: viewerView, log: log)
        await alphaRenderCheck(session, log: log, temp: temp)
    }

    // MARK: Timeline

    static func timelineChecks(_ controller: MainWindowController, card: UUID, backdrop: UUID, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let timeline = controller.workspace.timeline
        let rate = session.composition?.frameRate ?? .fps30
        func windowPoint(_ p: CGPoint) -> NSPoint { timeline.inputView.convert(p, to: nil) }

        // Reveal the card's animated property with U (the menu bar's key, through to the timeline).
        session.selectLayers([card])
        key(window, "u", [], keyCode: 32)
        await settle(window, 6)
        guard let row = timeline.rows.firstIndex(where: { $0.layerID == card && $0.path == .opacity }) else {
            log.check("U reveals the animated property in the timeline", false, "rows: \(timeline.rows.map(\.name))")
            return
        }
        log.check("U reveals the animated property in the timeline", true)

        // Drag the second key 10 frames later.
        let span = timeline.metrics.rowSpan(row)
        let keyTime = MediaTime(seconds: 2)
        let from = CGPoint(x: timeline.timeFrame.minX + timeline.metrics.x(for: keyTime), y: (span.top + span.bottom) / 2)
        let target = keyTime + rate.time(ofFrame: 10)
        let to = CGPoint(x: timeline.timeFrame.minX + timeline.metrics.x(for: target), y: from.y)
        drag(window, from: windowPoint(from), to: windowPoint(to))
        await settle(window)
        let keys = session.composition?.layer(card)?.transform.opacity.keyframes.map(\.time) ?? []
        log.check("a keyframe dragged in the timeline", keys == [MediaTime(seconds: 1), target] && session.undoName?.hasPrefix("Move Keyframe") == true,
                  "keys at \(keys.map(\.seconds)), undo \(session.undoName ?? "none")")

        // Trim the backdrop's out point by dragging its bar's end.
        if let barRow = timeline.rows.firstIndex(where: { $0.kind == .layer && $0.layerID == backdrop }), let layer = session.composition?.layer(backdrop) {
            let rect = timeline.barRect(for: layer, in: timeline.metrics.rowRect(barRow, width: timeline.timeWidth))
            let end = CGPoint(x: timeline.timeFrame.minX + rect.maxX - 1, y: rect.midY)
            let newOut = MediaTime(seconds: 3)
            drag(window, from: windowPoint(end), to: windowPoint(CGPoint(x: timeline.timeFrame.minX + timeline.metrics.x(for: newOut), y: rect.midY)))
            await settle(window)
            let out = session.composition?.layer(backdrop)?.outPoint
            log.check("a layer bar trimmed in the timeline", out == newOut, "out point \(out?.seconds ?? -1) s")
        }

        // The card's parent pick whip dragged onto the backdrop's row.
        if let cardRow = timeline.rows.firstIndex(where: { $0.kind == .layer && $0.layerID == card }),
           let backdropRow = timeline.rows.firstIndex(where: { $0.kind == .layer && $0.layerID == backdrop }),
           let whip = timeline.columns.parentRange {
            let a = timeline.metrics.rowSpan(cardRow), b = timeline.metrics.rowSpan(backdropRow)
            drag(window, from: windowPoint(CGPoint(x: whip.lowerBound + 8, y: (a.top + a.bottom) / 2)),
                 to: windowPoint(CGPoint(x: 300, y: (b.top + b.bottom) / 2)))
            await settle(window)
            log.check("a parent pick whip in the timeline", session.composition?.layer(card)?.parentID == backdrop,
                      "parent \(String(describing: session.composition?.layer(card)?.parentID))")
            session.undo()
        } else {
            log.skip("a parent pick whip in the timeline", "the Parent column isn't showing")
        }

        // A graph handle dragged: ⇧F3, then the first key's outgoing handle.
        var selection = session.selection
        if let compositionID = session.activeCompositionID, let property = session.composition?.layer(card)?.transform.opacity {
            selection.properties = [PropertyAddress(compositionID: compositionID, layerID: card, path: .opacity)]
            selection.keyframes = Set(property.keyframes.map { KeyframeRef(address: PropertyAddress(compositionID: compositionID, layerID: card, path: .opacity), keyframeID: $0.id) })
            session.selection = selection
        }
        await settle(window)
        // F9 (the menu bar's Easy Ease) gives the keys Bézier sides, which have handles.
        key(window, String(Character(UnicodeScalar(UInt32(NSF9FunctionKey))!)), [.function], keyCode: 101)
        await settle(window)
        log.check("F9 eases the selected keys", session.undoName == "Easy Ease", "undo \(session.undoName ?? "none")")
        key(window, String(Character(UnicodeScalar(UInt32(NSF3FunctionKey))!)), [.shift, .function], keyCode: 99)
        await settle(window, 6)
        if timeline.showsGraphEditor, let content = timeline.graphContent(),
           let handle = GraphModel.handles(content.items, geometry: content.geometry, onlyFor: nil).first(where: { $0.keyIndex == 0 && $0.side == .outgoing }) {
            let before = session.composition?.layer(card)?.transform.opacity.keyframes.first?.easeOut
            let start = CGPoint(x: timeline.timeFrame.minX + handle.point.x, y: handle.point.y)
            drag(window, from: windowPoint(start), to: windowPoint(CGPoint(x: start.x + 24, y: start.y - 20)))
            await settle(window)
            let after = session.composition?.layer(card)?.transform.opacity.keyframes.first?.easeOut
            log.check("a graph editor handle dragged", after != before && session.undoName == "Change Ease", "ease \(String(describing: after)), undo \(session.undoName ?? "none")")
        } else {
            log.check("a graph editor handle dragged", false, timeline.showsGraphEditor ? "no handle to drag" : "⇧F3 didn't show the graph editor")
        }
        key(window, String(Character(UnicodeScalar(UInt32(NSF3FunctionKey))!)), [.shift, .function], keyCode: 99)
        await settle(window)
    }

    // MARK: Viewer

    static func viewerChecks(_ controller: MainWindowController, card: UUID, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let viewer = controller.workspace.viewerPanel.viewer
        func windowPoint(_ p: Vec2) -> NSPoint { viewer.overlay.convert(viewer.controller.mapping.view(p), to: nil) }
        session.selectLayers([card])
        key(window, "v", [], keyCode: 9)
        await settle(window)

        // Move the card 100 px right by dragging its body.
        let start = session.value(of: .position, layer: card)?.vec2 ?? Vec2(640, 360)
        drag(window, from: windowPoint(start + Vec2(20, 20)), to: windowPoint(start + Vec2(120, 20)))
        await settle(window)
        let moved = session.value(of: .position, layer: card)?.vec2 ?? .zero
        log.check("a layer moved in the viewer", abs(moved.x - (start.x + 100)) < 0.5 && abs(moved.y - start.y) < 0.5 && session.undoName == "Move",
                  "position \(moved), undo \(session.undoName ?? "none")")

        // Scale it by dragging its bottom-right corner handle outwards.
        let corner = moved + Vec2(160, 90)
        drag(window, from: windowPoint(corner), to: windowPoint(corner + Vec2(80, 45)))
        await settle(window)
        let scale = session.value(of: .scale, layer: card)?.vec2 ?? Vec2(100, 100)
        log.check("a layer scaled in the viewer", scale.x > 120 && session.undoName == "Scale", "scale \(scale), undo \(session.undoName ?? "none")")

        // A mask on the card with the pen: four corner clicks, then a click on the first point closes it.
        key(window, "g", [], keyCode: 5)
        await settle(window)
        let centre = session.value(of: .position, layer: card)?.vec2 ?? moved
        let corners = [Vec2(-60, -40), Vec2(60, -40), Vec2(60, 40), Vec2(-60, 40), Vec2(-60, -40)].map { centre + $0 }
        let masksBefore = session.composition?.layer(card)?.masks.count ?? 0
        for p in corners { click(window, at: windowPoint(p)); await settle(window, 2) }
        await settle(window)
        let masks = session.composition?.layer(card)?.masks ?? []
        log.check("a mask drawn with the pen", masks.count == masksBefore + 1 && masks.last?.path.base.path?.contours.first?.isClosed == true,
                  "\(masks.count) masks, undo \(session.undoName ?? "none")")

        // A shape layer drawn with the rectangle tool, nothing selected.
        session.deselectAll()
        key(window, "q", [], keyCode: 12)
        await settle(window)
        let layersBefore = session.composition?.layers.count ?? 0
        drag(window, from: windowPoint(Vec2(100, 100)), to: windowPoint(Vec2(260, 200)))
        await settle(window)
        let top = session.composition?.layers.first
        log.check("a shape drawn with the rectangle tool", (session.composition?.layers.count ?? 0) == layersBefore + 1 && top?.source.shape != nil,
                  "top layer \(top?.name ?? "none"), undo \(session.undoName ?? "none")")

        // Text typed in place: ⌘T, a click, keys, then Escape commits.
        key(window, "t", [.command], keyCode: 17)
        await settle(window)
        click(window, at: windowPoint(Vec2(200, 600)))
        await settle(window)
        for (character, code) in [("L", UInt16(37)), ("o", 31), ("w", 13), ("e", 14), ("r", 15)] {
            key(window, character, character == "L" ? [.shift] : [], keyCode: code)
        }
        await settle(window)
        key(window, "\u{1B}", [], keyCode: 53)
        await settle(window)
        let typed = session.composition?.layers.first { $0.source.text != nil }?.property(at: .sourceText)?.base.text?.text
        log.check("text typed in place in the viewer", typed == "Lower", "text \(typed ?? "none"), tool \(session.tool)")
        key(window, "v", [], keyCode: 9)
        await settle(window)
    }

    // MARK: Drops

    static func dropChecks(_ controller: MainWindowController, card: UUID, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let timeline = controller.workspace.timeline
        guard let row = timeline.rows.firstIndex(where: { $0.kind == .layer && $0.layerID == card }) else { return }
        let span = timeline.metrics.rowSpan(row)
        let point = timeline.inputView.convert(CGPoint(x: 120, y: (span.top + span.bottom) / 2), to: nil)
        let board = NSPasteboard(name: NSPasteboard.Name("phasma.selftest.drag.\(UUID().uuidString)"))
        PhasmaPasteboard.write(PhasmaPasteboard.Contents(effects: ["channel.invert"]), to: board)
        let effectDrag = SelfTestDrag(pasteboard: board, location: point, window: window)
        let before = session.composition?.layer(card)?.effects.count ?? 0
        let operation = timeline.inputView.draggingEntered(effectDrag)
        let dropped = timeline.inputView.performDragOperation(effectDrag)
        timeline.inputView.concludeDragOperation(effectDrag)
        await settle(window)
        log.check("an effect dragged onto a layer in the timeline", operation == .copy && dropped && session.composition?.layer(card)?.effects.count == before + 1,
                  "operation \(operation.rawValue), effects \(session.composition?.layer(card)?.effects.count ?? 0)")
        board.releaseGlobally()

        // A still from the Project panel, dropped on the timeline, becomes a layer.
        let temp = FileManager.default.temporaryDirectory.appending(path: "phasma-selftest-drop-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let stills = [temp.appending(path: "Drop A.png"), temp.appending(path: "Drop B.png")]
        for url in stills { writeStill(to: url) }
        let imported = await session.importItems([stills[0]])
        if let asset = imported.first {
            let assetBoard = NSPasteboard(name: NSPasteboard.Name("phasma.selftest.asset.\(UUID().uuidString)"))
            PhasmaPasteboard.write(PhasmaPasteboard.Contents(assets: [asset.id]), to: assetBoard)
            let layersBefore = session.composition?.layers.count ?? 0
            let assetDrag = SelfTestDrag(pasteboard: assetBoard, location: point, window: window)
            _ = timeline.inputView.draggingEntered(assetDrag)
            let ok = timeline.inputView.performDragOperation(assetDrag)
            timeline.inputView.concludeDragOperation(assetDrag)
            await settle(window)
            log.check("a Project panel item dropped on the timeline becomes a layer",
                      ok && session.composition?.layers.count == layersBefore + 1 && session.composition?.layers.contains { $0.source.assetID == asset.id } == true,
                      "layers \(session.composition?.layers.count ?? 0)")
            assetBoard.releaseGlobally()
        } else {
            log.check("a Project panel item dropped on the timeline becomes a layer", false, "the still didn't import")
        }

        // A file from the Finder dropped on the timeline is imported and added.
        let finderBoard = NSPasteboard(name: NSPasteboard.Name("phasma.selftest.finder.\(UUID().uuidString)"))
        PhasmaPasteboard.write(PhasmaPasteboard.Contents(files: [stills[1]]), to: finderBoard)
        let layersBefore = session.composition?.layers.count ?? 0
        let finderDrag = SelfTestDrag(pasteboard: finderBoard, location: point, window: window)
        _ = timeline.inputView.draggingEntered(finderDrag)
        let finderOK = timeline.inputView.performDragOperation(finderDrag)
        timeline.inputView.concludeDragOperation(finderDrag)
        await waitFor(seconds: 5) { (session.composition?.layers.count ?? 0) > layersBefore }
        log.check("a Finder file dropped on the timeline is imported as a layer", finderOK && (session.composition?.layers.count ?? 0) == layersBefore + 1,
                  "layers \(session.composition?.layers.count ?? 0)")
        finderBoard.releaseGlobally()

        // The left divider dragged 40 points right widens the left column.
        let workspace = controller.workspace!
        if let divider = workspace.dividerViews[.left] {
            let before = controller.state.layout.leftWidth
            let mid = NSPoint(x: divider.bounds.midX, y: divider.bounds.midY)
            let start = divider.convert(mid, to: nil)
            drag(window, from: start, to: NSPoint(x: start.x + 40, y: start.y))
            await settle(window)
            log.check("a divider dragged resizes the panels", abs(controller.state.layout.leftWidth - before - 40) < 1,
                      "left width \(before) → \(controller.state.layout.leftWidth)")
        } else {
            log.skip("a divider dragged resizes the panels", "the left column isn't showing")
        }
    }

    /// A small opaque PNG still.
    static func writeStill(to url: URL) {
        guard let context = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    // MARK: Live presentation

    static func presentationChecks(_ controller: MainWindowController, timeline: TimelinePanelView, viewer: CompositionViewerView, log: Log) async {
        guard let window = controller.window else { return }
        guard window.occlusionState.contains(.visible) else {
            log.skip("the timeline and the viewer present frames in the live window", "the window is covered or the screen is locked, so nothing is drawn")
            return
        }
        let timelineBefore = timeline.presentedFrameCount, viewerBefore = viewer.viewer.presentedFrameCount
        controller.session.step(frames: 5)
        await waitFor(seconds: 3) { timeline.presentedFrameCount > timelineBefore && viewer.viewer.presentedFrameCount > viewerBefore }
        log.check("the timeline presents frames in the live window", timeline.presentedFrameCount > timelineBefore,
                  "\(timeline.presentedFrameCount - timelineBefore) frames")
        log.check("the viewer presents frames in the live window", viewer.viewer.presentedFrameCount > viewerBefore,
                  "\(viewer.viewer.presentedFrameCount - viewerBefore) frames")
    }

    // MARK: ProRes 4444 with alpha

    static func alphaRenderCheck(_ session: EditorSession, log: Log, temp: URL) async {
        // A small composition: one opaque square in the middle of a transparent frame.
        var small = Composition(name: "Alpha Check", size: PixelSize(width: 128, height: 72), duration: MediaTime(seconds: 0.5))
        var square = Layer.solid(name: "Square", color: RGBAColor(red: 1, green: 1, blue: 1), size: PixelSize(width: 32, height: 32), in: small)
        square.transform.position.base = .vec2(Vec2(64, 36))
        small.layers = [square]
        session.addComposition(small)
        let url = temp.appending(path: "Alpha Check.mov")
        guard let id = session.addToRenderQueue(small.id, range: .wholeComposition, settings: RenderPresets.proRes4444, to: url) else {
            log.check("a ProRes 4444 render keeps alpha", false, "couldn't queue it")
            return
        }
        let queue = session.extras.renderQueue
        queue.render()
        await queue.waitUntilIdle()
        guard let job = queue.jobs.first(where: { $0.id == id }), job.state == .completed else {
            log.check("a ProRes 4444 render keeps alpha", false, queue.jobs.first { $0.id == id }?.error ?? "it didn't finish")
            return
        }
        let (corner, centre) = await readAlpha(url, corner: (2, 2), centre: (64, 36))
        log.check("a ProRes 4444 render keeps alpha", corner == 0 && centre == 255, "alpha at the corner \(corner.map(String.init) ?? "?"), centre \(centre.map(String.init) ?? "?")")
    }

    /// The alpha of two pixels of the movie's first frame, decoded to BGRA.
    static func readAlpha(_ url: URL, corner: (Int, Int), centre: (Int, Int)) async -> (Int?, Int?) {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else { return (nil, nil) }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else { return (nil, nil) }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return (nil, nil) }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        func alpha(_ p: (Int, Int)) -> Int { Int(base.load(fromByteOffset: p.1 * row + p.0 * 4 + 3, as: UInt8.self)) }
        return (alpha(corner), alpha(centre))
    }

    // MARK: Driving AppKit

    /// A press at `from`, mouse-dragged events along the way, a release at `to` (window points).
    static func drag(_ window: NSWindow, from: NSPoint, to: NSPoint, steps: Int = 8, modifiers: NSEvent.ModifierFlags = []) {
        func send(_ type: NSEvent.EventType, _ point: NSPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseUp ? 0 : 1) else { return }
            NSApp.sendEvent(event)
        }
        send(.leftMouseDown, from)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            send(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        }
        send(.leftMouseUp, to)
    }
}

/// A drop as AppKit hands it to the view under the pointer.
@MainActor
final class SelfTestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
    }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
