// OWNER: Timeline workstream. The timeline's offscreen drawing path for the Shell's snapshot runner and for
// the design pass: a realistic demo composition, named panel states (collapsed, expanded, keys selected,
// the graph editor, a drag in progress, empty) and a renderer that draws each to PNG in light and dark.
// Also the large composition the bench scrolls (1,000 layers, 20,000 keys).
import AppKit
import ImageIO
import PhasmaCore
import PhasmaEngine
import UniformTypeIdentifiers

/// Demo content for snapshots, the bench and tests. Needs no media files.
public enum TimelineDemo {
    /// A ten-second 1080p motion-typography composition: titles, shapes, solids, a null parent, a mask,
    /// a matte, an effect, an expression, eases of every kind, markers and a work area.
    public static func makeComposition() -> Composition {
        var c = Composition(name: "Main Title", size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 10))
        c.workArea = TimeRange(start: MediaTime(seconds: 0.5), end: MediaTime(seconds: 8))
        c.markers = [Marker(time: MediaTime(seconds: 1), comment: "Intro", label: .teal), Marker(time: MediaTime(seconds: 4.5), comment: "Hit", label: .mango)]
        func t(_ s: Double) -> MediaTime { c.frameRate.round(MediaTime(seconds: s)) }

        var title = Layer.text(TextDocument(text: "PHASMA"), name: "Title", in: c)
        title.transform.position = animated(.vec2(Vec2(960, 640)), [(0.5, .vec2(Vec2(960, 640))), (1.5, .vec2(Vec2(960, 520))), (6, .vec2(Vec2(960, 500)))],
                                            ease: .easyEase, spatial: true)
        title.transform.opacity = animated(.number(0), [(0.5, .number(0)), (1.2, .number(100)), (7.5, .number(100)), (8, .number(0))], ease: .linear)
        title.transform.scale = animated(.vec2(Vec2(80, 80)), [(0.5, .vec2(Vec2(80, 80))), (2, .vec2(Vec2(100, 100)))], ease: .easyEase)
        title.markers = [Marker(time: MediaTime(seconds: 3), comment: "beat", label: .yellow)]

        var subtitle = Layer.text(TextDocument(text: "motion, natively"), name: "Subtitle", in: c)
        subtitle.inPoint = t(1)
        subtitle.transform.opacity = animated(.number(0), [(1, .number(0)), (2, .number(100)), (5, .number(40))], ease: .hold)

        var shape = Layer.shape(.simple(ShapeItem(type: .ellipse), fill: RGBAColor(red: 0.95, green: 0.45, blue: 0.2, alpha: 1)), name: "Orbit", in: c)
        shape.transform.rotation = animated(.number(0), [(0, .number(0)), (2.5, .number(180)), (5, .number(90)), (9, .number(360))], ease: .autoBezier)
        shape.transform.position = AnimatedProperty(.vec2(Vec2(1200, 540)), isSpatial: true)

        var null = Layer.null(name: "Rig", in: c)
        null.transform.position = animated(.vec2(Vec2(960, 540)), [(0, .vec2(Vec2(900, 540))), (10, .vec2(Vec2(1020, 540)))], ease: .linear, spatial: true)
        shape.parentID = null.id

        var spinner = Layer.shape(.simple(ShapeItem(type: .rectangle), fill: RGBAColor(red: 0.3, green: 0.6, blue: 1, alpha: 1)), name: "Spinner", in: c)
        spinner.transform.rotation.expression = ExpressionSource("time * 90")
        spinner.inPoint = t(2)
        spinner.outPoint = t(9)
        spinner.switches.hasMotionBlur = true

        var matte = Layer.text(TextDocument(text: "MATTE"), name: "Matte Text", in: c)
        matte.switches.isVisible = false
        var gradient = Layer.solid(name: "Gradient", color: RGBAColor(red: 0.2, green: 0.7, blue: 0.6, alpha: 1), in: c)
        gradient.matte = TrackMatte(layerID: matte.id)
        gradient.blendMode = .screen

        var background = Layer.solid(name: "Background", color: RGBAColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1), in: c)
        var mask = Mask(name: "Vignette", path: .ellipse(in: Rect(x: 100, y: 60, width: 1720, height: 960)))
        mask.feather = animated(.vec2(Vec2(200, 200)), [(0, .vec2(Vec2(200, 200))), (4, .vec2(Vec2(400, 400)))], ease: .easyEase)
        background.masks = [mask]
        background.effects = [EffectInstance(typeID: "generate.fill", name: "Fill")]
        background.switches.isLocked = true

        var bars: [Layer] = []
        for i in 1...4 {
            var bar = Layer.solid(name: "Bar \(i)", color: RGBAColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1), size: PixelSize(width: 400, height: 24), in: c)
            bar.inPoint = t(Double(i) * 0.4)
            bar.outPoint = t(6 + Double(i) * 0.5)
            bar.label = [.iris, .rose, .forest, .yellow][i - 1]
            bar.transform.position = animated(.vec2(Vec2(-200, 300 + Double(i) * 60)),
                                              [(Double(i) * 0.4, .vec2(Vec2(-200, 300 + Double(i) * 60))), (Double(i) * 0.4 + 1, .vec2(Vec2(700, 300 + Double(i) * 60)))],
                                              ease: .easyEaseOut, spatial: true)
            bar.switches.isShy = i == 4
            bars.append(bar)
        }
        c.layers = [title, subtitle, shape, null, spinner] + bars + [matte, gradient, background]
        return c
    }

    /// `layers` animated solids with `keysPerLayer` position and opacity keys each (the bench's 1,000
    /// layers and 20,000 keyframes).
    public static func makeLargeComposition(layers: Int = 1000, keysPerLayer: Int = 20) -> Composition {
        var c = Composition(name: "Bench", size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 60))
        var made: [Layer] = []
        made.reserveCapacity(layers)
        let labels = LabelColor.allCases
        for i in 0..<layers {
            var layer = Layer.solid(name: "Solid \(i + 1)", color: .white, size: PixelSize(width: 64, height: 64), in: c)
            layer.label = labels[i % labels.count]
            let start = Double(i % 30) * 0.5
            layer.inPoint = c.frameRate.round(MediaTime(seconds: start))
            layer.outPoint = c.frameRate.round(MediaTime(seconds: min(start + 30, 60)))
            let half = max(keysPerLayer / 2, 1)
            var position: [(Double, PropertyValue)] = [], opacity: [(Double, PropertyValue)] = []
            for k in 0..<half {
                position.append((start + Double(k) * 1.5, .vec2(Vec2(Double(k * 40), Double(i % 1000)))))
                opacity.append((start + Double(k) * 1.5 + 0.5, .number(Double((k * 37) % 100))))
            }
            layer.transform.position = animated(.vec2(Vec2(0, 0)), position, ease: .easyEase, spatial: true)
            layer.transform.opacity = animated(.number(100), opacity, ease: .linear)
            made.append(layer)
        }
        c.layers = made
        return c
    }

    /// A property with keys at (seconds, value), every key eased by `ease`.
    static func animated(_ base: PropertyValue, _ keys: [(Double, PropertyValue)], ease: EaseKind, spatial: Bool = false) -> AnimatedProperty {
        var property = AnimatedProperty(base, isSpatial: spatial)
        for (seconds, value) in keys { property.insertKeyframe(Keyframe(time: FrameRate.fps30.round(MediaTime(seconds: seconds)), value: value)) }
        var composition = Composition()
        var layer = Layer.null(in: composition)
        layer.transform.opacity = property
        composition.layers = [layer]
        composition.applyEase(ease, to: property.keyframes.map { KeyframeLocator(layerID: layer.id, path: .opacity, keyframeID: $0.id) })
        var eased = composition.layers[0].transform.opacity
        eased.isSpatial = spatial
        if spatial {
            // Spatial properties carry one ease entry.
            for i in eased.keyframes.indices {
                eased.keyframes[i].easeIn = Array(eased.keyframes[i].easeIn.prefix(1))
                eased.keyframes[i].easeOut = Array(eased.keyframes[i].easeOut.prefix(1))
            }
        }
        return eased
    }
}

extension TimelinePanelView {
    /// Panel states the snapshot runner draws.
    public enum SnapshotState: String, CaseIterable, Sendable {
        case empty, collapsed, expanded, keysSelected, graphValue, graphSpeed, dragging
        /// Title's Position separated (Separate Dimensions), X and Y selected in the value graph.
        case graphSeparated
    }

    /// Puts the panel (and its session) into `state` for a snapshot. Call `endSnapshot` afterwards.
    public func prepareSnapshot(_ state: SnapshotState) {
        endSnapshot()
        rendersOffscreen = true
        guard let composition = session.composition, state != .empty else { refresh(); return }
        func row(_ name: String) -> Int? { rows.firstIndex { $0.kind == .layer && $0.name == name } }
        func layerID(_ name: String) -> UUID? { composition.layers.first { $0.name == name }?.id }
        session.preview.seek(to: MediaTime(seconds: 2.2))
        var selection = Selection()
        if let id = layerID("Title") { selection.layerIDs = [id] }
        setSelection(selection)
        refresh()
        switch state {
        case .empty, .collapsed:
            break
        case .expanded, .keysSelected, .dragging:
            if let title = layerID("Title"), let orbit = layerID("Orbit"), let background = layerID("Background"), let spinner = layerID("Spinner") {
                outline.expandedLayers = [title, background, spinner]
                outline.expandedGroups = [GroupKey(layerID: title, path: PropertyPath(["transform"])), GroupKey(layerID: background, path: PropertyPath(["masks"])),
                                          GroupKey(layerID: spinner, path: PropertyPath(["transform"]))]
                outline.reveal[orbit] = RevealFilter(paths: Set(composition.layer(orbit)?.animatedProperties().map(\.path) ?? []), flat: false)
                outline.expandedLayers.insert(orbit)
                rebuildRows()
                if let index = rows.firstIndex(where: { $0.layerID == title && $0.path == .position }) { selectRow(index, flags: []) }
            }
            if state != .expanded, let composition = shownComposition {
                var selection = shownSelection
                for layer in composition.layers where layer.name == "Title" || layer.name == "Orbit" {
                    for (path, property) in layer.animatedProperties() {
                        for key in property.keyframes where (layer.startTime + key.time) < MediaTime(seconds: 3) {
                            selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: layer.id, path: path), keyframeID: key.id))
                        }
                    }
                }
                setSelection(selection)
                refresh()
            }
            if state == .dragging, let composition = shownComposition, let base = session.beginInteractiveEdit() {
                var moved = base
                let keys = selectedLocators
                moved.moveKeyframes(keys, by: composition.frameRate.time(ofFrame: 9))
                session.previewInteractiveEdit(moved)
                refresh()
                let x = metrics.x(for: MediaTime(seconds: 1.5))
                overlay.readout = .init(text: "+0:00:00:09", point: CGPoint(x: x, y: metrics.rowsTop + 60))
                overlay.snapX = metrics.x(for: composition.markers[0].time)
            }
        case .graphSeparated:
            guard let title = layerID("Title") else { break }
            // A path that moves both ways, so both curves have a shape, then Separate Dimensions.
            session.editComposition("Move Title") { c in
                c.updateLayer(title) { layer in
                    layer.transform.position = TimelineDemo.animated(.vec2(Vec2(760, 640)),
                        [(0.5, .vec2(Vec2(760, 640))), (1.5, .vec2(Vec2(960, 520))), (4, .vec2(Vec2(1160, 560))), (6, .vec2(Vec2(1060, 500)))],
                        ease: .easyEase, spatial: true)
                }
            }
            session.setPositionSeparated(true, layers: [title])
            outline.expandedLayers = [title]
            outline.expandedGroups = [GroupKey(layerID: title, path: PropertyPath(["transform"]))]
            rebuildRows()
            var selection = Selection()
            selection.layerIDs = [title]
            let paths: [PropertyPath] = [.xPosition, .yPosition]
            selection.properties = Set(paths.map { PropertyAddress(compositionID: composition.id, layerID: title, path: $0) })
            if let layer = session.composition?.layer(title) {
                for path in paths {
                    for key in layer.property(at: path)?.keyframes.dropFirst().prefix(1) ?? [] {
                        selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: title, path: path), keyframeID: key.id))
                    }
                }
            }
            setSelection(selection)
            graphMode = .auto
            showsGraphEditor = true
            fitGraph(selectionOnly: false)
            refresh()
        case .graphValue, .graphSpeed:
            if let title = layerID("Title") {
                outline.expandedLayers = [title]
                outline.expandedGroups = [GroupKey(layerID: title, path: PropertyPath(["transform"]))]
                rebuildRows()
                var selection = Selection()
                selection.layerIDs = [title]
                let paths: [PropertyPath] = state == .graphValue ? [.scale, .opacity] : [.position]
                selection.properties = Set(paths.map { PropertyAddress(compositionID: composition.id, layerID: title, path: $0) })
                if let layer = composition.layer(title) {
                    for path in paths {
                        for key in layer.property(at: path)?.keyframes.prefix(2) ?? [] {
                            selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: title, path: path), keyframeID: key.id))
                        }
                    }
                }
                setSelection(selection)
                graphMode = state == .graphValue ? .value : .auto
                showsGraphEditor = true
                refresh()
            }
        }
        layoutSubtreeIfNeeded()
    }

    /// Undoes what `prepareSnapshot` changed in the session.
    public func endSnapshot() {
        if session.isEditingInteractively { session.cancelInteractiveEdit() }
        overlay = TimelineOverlay()
        showsGraphEditor = false
        graphMode = .auto
        outline = OutlineState()
        rebuildRows()
    }
}

public enum TimelineSnapshots {
    /// Draws every `TimelinePanelView.SnapshotState` of a demo session in light and dark, at `size`, to
    /// PNGs in `directory` (`timeline-<state>-<light|dark>.png`). Returns the files written.
    @discardableResult
    public static func render(to directory: URL, size: CGSize = CGSize(width: 1440, height: 460), services: EngineServices,
                              composition: Composition = TimelineDemo.makeComposition()) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written: [URL] = []
        for appearanceName in [NSAppearance.Name.darkAqua, .aqua] {
            for state in TimelinePanelView.SnapshotState.allCases {
                let session = EditorSession(services: services, usesAudioDevice: false)
                if state != .empty { session.addComposition(composition) }
                let panel = TimelinePanelView(session: session)
                panel.appearance = NSAppearance(named: appearanceName)
                panel.frame = CGRect(origin: .zero, size: size)
                panel.layoutSubtreeIfNeeded()
                panel.prepareSnapshot(state)
                guard let image = panel.snapshotImage(scale: 2) else { throw PhasmaError("The timeline couldn't be drawn offscreen.") }
                panel.endSnapshot()
                let url = directory.appendingPathComponent("timeline-\(state.rawValue)-\(appearanceName == .darkAqua ? "dark" : "light").png")
                try writePNG(image, to: url)
                written.append(url)
            }
        }
        return written
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw PhasmaError("Couldn't write \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw PhasmaError("Couldn't write \(url.lastPathComponent).") }
    }
}
