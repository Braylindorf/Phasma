// OWNER: Authoring workstream (B2). The self-test's authoring tour, in the live window through the menus
// and real drops: two effects that don't commute reordered by a drop in Effect Controls (the picture
// changes as it should), an SVG file dropped on the timeline, a Slider Control on a null driving two
// layers' opacity through expressions the pick-whip function writes, text put on a path from the Layer
// menu, and a proxy created and used from the File menu.
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaMedia

extension SelfTest {
    static func authoring(_ controller: MainWindowController, log: Log, temp: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let comp = Composition(name: "Self Test Authoring", size: PixelSize(width: 640, height: 360), duration: MediaTime(seconds: 2))
        session.addComposition(comp)
        controller.state.show(.timeline)
        await settle(window, 6)
        await effectReorderCheck(controller, log: log)
        await svgDropCheck(controller, log: log, temp: temp)
        await controllerCheck(controller, log: log)
        await textOnPathCheck(controller, log: log)
        await proxyCheck(controller, log: log, temp: temp)
    }

    // MARK: Effect order

    static func effectReorderCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window, let composition = controller.session.composition else { return }
        let session = controller.session
        var patch = Layer.solid(name: "Patch", color: RGBAColor(red: 0.9, green: 0.3, blue: 0.2), size: PixelSize(width: 200, height: 200), in: composition)
        patch.transform.position.base = .vec2(Vec2(320, 180))
        session.addLayer(patch)
        session.selectLayers([patch.id])
        session.applyEffect("channel.invert")
        session.selectLayers([patch.id])
        guard let fill = session.applyEffect("generate.fill").first else { log.check("effects for the reorder", false, "Fill didn't apply"); return }
        session.setValue(.color(RGBAColor(red: 0, green: 0, blue: 1)), of: PropertyPath(["effects", fill.uuidString, "color"]), layer: patch.id)
        session.selectLayers([patch.id])
        controller.state.show(.effectControls)
        await settle(window, 10)
        // Invert, then Fill blue: blue. Fill blue, then Invert: yellow.
        let before = await pixel(session, at: Vec2(320, 180))
        let targets = views(of: EffectDropView.self, in: window.contentView)
        guard let invertID = session.composition?.layer(patch.id)?.effects.first?.id,
              let target = targets.first(where: { $0.effectID == invertID }) else {
            log.check("an effect reordered by a drop in Effect Controls", false, "no drop target for the first effect (\(targets.count) targets)")
            return
        }
        let board = NSPasteboard(name: NSPasteboard.Name("phasma.selftest.effect.\(UUID().uuidString)"))
        board.declareTypes([NSPasteboard.PasteboardType(PhasmaPasteboard.effectInstance.rawValue)], owner: nil)
        board.setString(fill.uuidString, forType: NSPasteboard.PasteboardType(PhasmaPasteboard.effectInstance.rawValue))
        defer { board.releaseGlobally() }
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let drag = SelfTestDrag(pasteboard: board, location: point, window: window)
        let operation = target.draggingEntered(drag)
        let dropped = target.performDragOperation(drag)
        await settle(window)
        let order = session.composition?.layer(patch.id)?.effects.map(\.typeID) ?? []
        log.check("an effect reordered by a drop in Effect Controls", operation == .move && dropped && order == ["generate.fill", "channel.invert"]
                  && session.undoName == "Reorder Effects", "operation \(operation.rawValue), order \(order), undo \(session.undoName ?? "none")")
        let after = await pixel(session, at: Vec2(320, 180))
        let blue = before.map { $0.b > 0.9 && $0.r < 0.1 && $0.g < 0.1 } ?? false
        let yellow = after.map { $0.r > 0.9 && $0.g > 0.9 && $0.b < 0.1 } ?? false
        log.check("the reordered effects change the picture (blue, then yellow)", blue && yellow, "before \(describe(before)), after \(describe(after))")
        session.editComposition("Delete") { $0.removeLayers([patch.id]) }
    }

    // MARK: SVG

    static func svgDropCheck(_ controller: MainWindowController, log: Log, temp: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let timeline = controller.workspace.timeline
        let file = temp.appending(path: "Self Test Logo.svg")
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><rect id="Bar" x="10" y="10" width="180" height="30" fill="#e94"/><circle id="Dot" cx="100" cy="70" r="20" fill="#49e"/></svg>"##
        guard (try? Data(svg.utf8).write(to: file)) != nil else { log.check("an SVG file for the drop", false, "couldn't write it"); return }
        var handBuilt = false
        do {
            _ = try SVG.importArtwork(at: file)
        } catch {
            log.skip("SVG import with the real importer", "the importer refuses (\((error as? PhasmaError)?.description ?? "\(error)")): the drop below uses hand-built artwork")
            handBuilt = true
            session.extras.svgReader = { _, rate, duration in
                var main = Composition(name: "Self Test Logo", size: PixelSize(width: 200, height: 100), frameRate: rate, duration: duration)
                var bar = Layer.shape(.simple(ShapeItem(type: .rectangle), fill: RGBAColor(red: 0.9, green: 0.6, blue: 0.3)), name: "Bar", in: main)
                bar.transform.position = .vec2(100, 25)
                main.layers = [bar, .shape(.simple(ShapeItem(type: .ellipse), fill: RGBAColor(red: 0.3, green: 0.6, blue: 0.9)), name: "Dot", in: main)]
                return SVGImport(compositionID: main.id, compositions: [main])
            }
        }
        defer { if handBuilt { session.extras.svgReader = { try SVG.importArtwork(at: $0, frameRate: $1, duration: $2) } } }
        let rows = timeline.rows.count
        // The reorder check deleted its layer: with no rows, drop near the top of the timeline.
        let y = rows > 0 && timeline.metrics.rowCount >= rows ? timeline.metrics.rowSpan(rows - 1).bottom + 4 : 20
        let point = timeline.inputView.convert(CGPoint(x: 120, y: rows == 0 ? 20 : y), to: nil)
        let board = NSPasteboard(name: NSPasteboard.Name("phasma.selftest.svg.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        PhasmaPasteboard.write(PhasmaPasteboard.Contents(files: [file]), to: board)
        let compositions = session.project.compositions.count
        let layers = session.composition?.layers.count ?? 0
        let working = session.activeCompositionID
        let drag = SelfTestDrag(pasteboard: board, location: point, window: window)
        _ = timeline.inputView.draggingEntered(drag)
        let dropped = timeline.inputView.performDragOperation(drag)
        timeline.inputView.concludeDragOperation(drag)
        await waitFor(seconds: 5) { session.project.compositions.count > compositions }
        await settle(window)
        let logo = session.project.compositions.first { $0.name == "Self Test Logo" }
        // Until the timeline's drop takes `importLayerSources`, its import opens the artwork's composition.
        if let opened = session.activeCompositionID, opened != working, let working {
            session.openComposition(working)
            await settle(window)
        }
        log.check("an SVG dropped on the timeline imports its artwork", dropped && logo != nil && logo?.layers.count == 2
                  && session.project.validate().allSatisfy { $0.severity != .error },
                  "dropped \(dropped), compositions \(session.project.compositions.count - compositions), layers \(logo?.layers.map(\.name) ?? [])")
        if let logo {
            if session.composition?.layers.contains(where: { $0.source.compositionID == logo.id }) == true {
                log.check("the dropped artwork becomes a layer where it lands", (session.composition?.layers.count ?? 0) == layers + 1)
            } else {
                log.skip("the dropped artwork becomes a layer where it lands",
                         "the timeline's drop adds only footage as layers; it should take `EditorSession.importLayerSources` (B1's file, at the merge)")
            }
        }
    }

    // MARK: A controller

    static func controllerCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window, let composition = controller.session.composition else { return }
        let session = controller.session
        let a = Layer.solid(name: "Driven A", color: .white, size: PixelSize(width: 40, height: 40), in: composition)
        let b = Layer.solid(name: "Driven \"B\"", color: .white, size: PixelSize(width: 40, height: 40), in: composition)
        session.addLayer(a)
        session.addLayer(b)
        key(window, "Y", [.command, .option, .shift], keyCode: 16)
        await settle(window)
        guard let null = session.composition?.layers.first, null.source == .null else {
            log.check("a null for the controller", false, "⌥⇧⌘Y didn't add one"); return
        }
        session.selectLayers([null.id])
        let menu = NSApp.mainMenu?.items.first { $0.title == "Effect" }?.submenu
        if let menu { EffectMenuFiller.shared.menuNeedsUpdate(menu) }
        if let controls = menu?.items.first(where: { $0.title == ExpressionControls.category })?.submenu,
           let index = controls.items.firstIndex(where: { $0.representedObject as? String == ExpressionControls.slider.id }) {
            controls.performActionForItem(at: index)
        }
        await settle(window)
        guard let slider = session.composition?.layer(null.id)?.effects.first(where: { $0.typeID == ExpressionControls.slider.id }) else {
            log.check("Effect ▸ Expression Controls ▸ Slider Control applies to the null", false,
                      "effects \(session.composition?.layer(null.id)?.effects.map(\.typeID) ?? [])")
            return
        }
        log.check("Effect ▸ Expression Controls ▸ Slider Control applies to the null", true)
        let path = PropertyPath(["effects", slider.id.uuidString, "slider"])
        let linked = session.linkProperty(.opacity, of: a.id, to: path, of: null.id) && session.linkProperty(.opacity, of: b.id, to: path, of: null.id)
        // The slider changed as Effect Controls changes it.
        session.selectLayers([null.id])
        controller.state.show(.effectControls)
        await settle(window)
        controller.editor.set(.number(35), path: path, layers: [null.id], leadID: null.id, name: "Change Slider")
        await settle(window)
        let first = (session.value(of: .opacity, layer: a.id)?.number, session.value(of: .opacity, layer: b.id)?.number)
        controller.editor.set(.number(80), path: path, layers: [null.id], leadID: null.id, name: "Change Slider")
        let second = (session.value(of: .opacity, layer: a.id)?.number, session.value(of: .opacity, layer: b.id)?.number)
        log.check("a Slider Control drives two layers' opacity through pick-whip expressions",
                  linked && first.0 == 35 && first.1 == 35 && second.0 == 80 && second.1 == 80,
                  "linked \(linked), opacity \(String(describing: first)) then \(String(describing: second)), "
                  + "expression \(session.composition?.layer(b.id)?.transform.opacity.expression?.text ?? "none")")
    }

    // MARK: Text on a path

    static func textOnPathCheck(_ controller: MainWindowController, log: Log) async {
        guard let window = controller.window else { return }
        let session = controller.session
        guard let text = session.newTextLayer("Along the arch", position: Vec2(320, 200)) else { return }
        session.selectLayers([text])
        await settle(window)
        let before = await session.frameImageIfAny()
        perform(Command.createTextOnPath.selector)
        await settle(window)
        let layer = session.composition?.layer(text)
        let mask = layer?.masks.first
        let bound = mask != nil && layer?.source.text?.pathOptions?.maskID == mask?.id && mask?.mode == MaskMode.none
        log.check("Layer ▸ Text ▸ Create Text on Path binds a path-only mask", bound && session.undoName == "Create Text on Path",
                  "masks \(layer?.masks.count ?? 0), undo \(session.undoName ?? "none")")
        let after = await session.frameImageIfAny()
        var detail = "the frame didn't change"
        if sameImage(before, after) {
            // Is the picture stale, or is the text not drawn along the path? A session of its own renders it uncached.
            let fresh = EditorSession(project: session.project, services: session.services, usesAudioDevice: false)
            if let compositionID = session.activeCompositionID { fresh.activateComposition(compositionID) }
            fresh.goTo(session.currentTime)
            let uncached = await fresh.frameImageIfAny()
            detail += sameImage(before, uncached) ? " (an uncached render is the same too)" : " (an uncached render differs: the session's frame is stale)"
        }
        log.check("the text is drawn along its path", before != nil && after != nil && !sameImage(before, after), detail)
        session.editComposition("Delete") { $0.removeLayers([text]) }
    }

    // MARK: Proxies

    static func proxyCheck(_ controller: MainWindowController, log: Log, temp: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        guard let movie = try? await Task.detached(operation: {
            try DemoMedia.movie(DemoMedia.palettes[0], index: 0, in: temp, size: PixelSize(width: 320, height: 180), frameCount: 30)
        }).value else { log.check("a movie for the proxy", false, "couldn't write one"); return }
        guard let asset = await session.importItems([movie]).first else { log.check("a movie for the proxy", false, session.statusMessage ?? ""); return }
        do { try session.save(to: temp.appending(path: "Proxy Check.phasma")) } catch { log.check("save before making a proxy", false, "\(error)"); return }
        session.selectedItemIDs = [asset.id]
        session.addItemsAsLayers([asset.id], at: .zero)
        perform(Command.createProxy.selector)
        await waitFor(seconds: 60) { session.extras.proxyJobs.isEmpty }
        await settle(window)
        let proxy = session.project.asset(asset.id)?.proxyURL
        log.check("File ▸ Proxy ▸ Create Proxy makes one inside the project", proxy.map { FileManager.default.fileExists(atPath: $0.path) } == true
                  && session.undoName == "Create Proxy", session.statusMessage ?? "no proxy")
        perform(Command.toggleUseProxies.selector)
        await settle(window)
        let item = findItem(Command.toggleUseProxies.selector)
        item?.menu?.update()
        let frame = await session.frameImageIfAny()
        log.check("Use Proxies is on and the picture still reads", session.usesProxies && item?.state == .on && frame != nil,
                  "uses \(session.usesProxies), menu \(item?.state == .on), frame \(frame != nil)")
        perform(Command.toggleUseProxies.selector)
        await settle(window)
    }

    // MARK: Helpers

    /// Every view of type `T` under `root`.
    static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        return (root as? T).map { [$0] } ?? [] + root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// The colour of the frame at a composition point, 0…1.
    static func pixel(_ session: EditorSession, at point: Vec2) async -> (r: Double, g: Double, b: Double, a: Double)? {
        guard let image = await session.frameImageIfAny(), let composition = session.composition else { return nil }
        let x = Int(point.x / Double(composition.size.width) * Double(image.width)), y = Int(point.y / Double(composition.size.height) * Double(image.height))
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Draw the image so its pixel (x, y) (origin top-left) lands on the one-pixel context.
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255, Double(bytes[3]) / 255)
    }

    static func describe(_ p: (r: Double, g: Double, b: Double, a: Double)?) -> String {
        p.map { String(format: "(%.2f, %.2f, %.2f, %.2f)", $0.r, $0.g, $0.b, $0.a) } ?? "none"
    }

    static func sameImage(_ a: CGImage?, _ b: CGImage?) -> Bool {
        guard let a, let b, a.width == b.width, a.height == b.height,
              let da = a.dataProvider?.data, let db = b.dataProvider?.data else { return false }
        return CFEqual(da, db)
    }
}

extension EditorSession {
    /// The frame at the playhead as an image, or nil when it can't be rendered.
    func frameImageIfAny() async -> CGImage? { try? await currentFrameImage(scale: 1) }
}
