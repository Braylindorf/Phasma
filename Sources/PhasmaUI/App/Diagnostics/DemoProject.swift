// OWNER: Shell workstream (W8). A small, realistic motion-graphics project for the snapshot runner, the
// self-test and the bench, built through the same session commands the menus run: folders of footage, a
// title composition with a nested logo, text, shapes, solids, a null parent, an adjustment layer with an
// effect, keyframes with eases, markers, a work area, and a render job.
import AppKit
import PhasmaCore
import PhasmaEngine

@MainActor
public enum DemoProject {
    /// The diagnostics' probe effect: one parameter of every control kind, so the Effect Controls'
    /// generated layout can be checked. Registered only by diagnostics and tests.
    public static let probeDescriptor = EffectDescriptor(id: "probe.controls", name: "Control Layout Check", category: "Utility", parameters: [
        .number("amount", "Amount", default: 50, min: 0, max: 100, unit: .percent),
        .number("radius", "Radius", default: 12, min: 0, slider: 0...200, unit: .pixels),
        .number("angle", "Angle", default: 30, unit: .degrees),
        .vec2("center", "Center", default: Vec2(960, 540), unit: .pixels, spatial: true),
        .vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent),
        .color("tint", "Tint", default: RGBAColor(red: 0.9, green: 0.5, blue: 0.2), group: "Look"),
        .toggle("invert", "Invert", default: false, group: "Look"),
        .choice("mode", "Mode", ["Soft", "Hard", "Linear"], default: 1, group: "Look"),
        .layer("source", "Source Layer", group: "Look"),
        PropertySpec(id: "curve", name: "Curve", kind: .curve,
                     defaultValue: .curve([CurvePoint(x: 0, y: 0), CurvePoint(x: 0.3, y: 0.2), CurvePoint(x: 0.7, y: 0.85), CurvePoint(x: 1, y: 1)]),
                     group: "Curves"),
        .gradient("ramp", "Ramp", group: "Curves"),
        PropertySpec(id: "label", name: "Label", kind: .string, defaultValue: .string("Shot 12A"), isAnimatable: false, group: "Curves"),
    ])

    /// Builds the demo into `session` (which should be empty). `urls` are media files to import.
    public static func build(session: EditorSession, urls: [URL]) async {
        EffectCatalog.register([probeDescriptor])
        let footageFolder = session.newFolder(named: "Footage")
        let precompFolder = session.newFolder(named: "Precomps")
        let assets = await session.importItems(urls, into: footageFolder)
        let movies = assets.filter { $0.kind == .video }

        // A nested logo composition.
        session.newComposition(CompositionSettings(name: "Logo Animation", size: PixelSize(width: 800, height: 800), frameRate: .fps30,
                                                   duration: MediaTime(seconds: 4), backgroundColor: RGBAColor(red: 0.1, green: 0.1, blue: 0.12)))
        if let logo = session.activeCompositionID { session.moveItems([logo], into: precompFolder) }
        var ring = ShapeItem(type: .ellipse)
        ring.properties["size"] = .vec2(520, 520)
        let ringLayer = session.newShapeLayer(ring, fill: RGBAColor(red: 0.43, green: 0.64, blue: 0.95))
        var star = ShapeItem(type: .polystar)
        star.properties["outerRadius"] = .number(180)
        star.properties["innerRadius"] = .number(80)
        session.newShapeLayer(star, fill: RGBAColor(red: 0.98, green: 0.78, blue: 0.3))
        if let ringLayer {
            session.selectLayers([ringLayer])
            animate(session, path: .rotation, layer: ringLayer, keys: [(0, .number(0)), (4, .number(360))])
        }

        // The main composition.
        session.newComposition(CompositionSettings(name: "Main Title", size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 10),
                                                   backgroundColor: RGBAColor(red: 0.05, green: 0.05, blue: 0.07)))
        guard let mainID = session.activeCompositionID else { return }
        if let movie = movies.first {
            session.addItemsAsLayers([movie.id], at: .zero)
            session.perform(.fitToComp)
        }
        session.newSolid(SolidSettings(name: "Backdrop", size: .hd1080, color: RGBAColor(red: 0.13, green: 0.16, blue: 0.24)))
        session.perform(.sendToBack)
        if let logo = session.project.compositions.first(where: { $0.name == "Logo Animation" }) {
            session.deselectAll()
            let added = session.addItemsAsLayers([logo.id], at: MediaTime(seconds: 1))
            if let id = added.first {
                session.editComposition("Place Logo") { comp in
                    comp.updateLayer(id) { $0.transform.position.base = .vec2(Vec2(1500, 300)); $0.transform.scale.base = .vec2(Vec2(45, 45)) }
                }
            }
        }
        let control = session.newNullObject()
        if let control {
            session.renameLayer(control, to: "Title Control")
            // The animated title keys below are in composition coordinates. Parenting keeps
            // only the playhead pose, so use an identity parent for the entire motion path.
            session.editComposition("Place Title Control") { comp in
                comp.updateLayer(control) { $0.transform.position.base = .vec2(.zero) }
            }
        }
        if let title = session.newTextLayer("PHASMA") {
            session.editComposition("Style Title") { comp in
                comp.updateLayer(title) { layer in
                    layer.transform.position.base = .vec2(Vec2(960, 600))
                    if case .text(var data) = layer.source, var document = data.sourceText.base.text {
                        document.style.fontName = "HelveticaNeue-Bold"
                        document.style.fontSize = 180
                        document.style.tracking = 120
                        data.sourceText.base = .text(document)
                        layer.source = .text(data)
                    }
                }
            }
            animate(session, path: .opacity, layer: title, keys: [(0.5, .number(0)), (1.5, .number(100))])
            animate(session, path: .position, layer: title, keys: [(0.5, .vec2(Vec2(960, 680))), (1.5, .vec2(Vec2(960, 600)))])
            if let control {
                session.selectLayers([title])
                session.setParent(control)
            }
        }
        if let subtitle = session.newTextLayer("Motion that moves at the speed of thought") {
            session.editComposition("Style Subtitle") { comp in
                comp.updateLayer(subtitle) { layer in
                    layer.transform.position.base = .vec2(Vec2(960, 720))
                    if case .text(var data) = layer.source, var document = data.sourceText.base.text {
                        document.style.fontSize = 44
                        document.style.fillColor = RGBAColor(red: 0.8, green: 0.84, blue: 0.92)
                        data.sourceText.base = .text(document)
                        layer.source = .text(data)
                    }
                }
            }
        }
        var bar = ShapeItem(type: .rectangle)
        bar.properties["size"] = .vec2(900, 6)
        if let barLayer = session.newShapeLayer(bar, fill: RGBAColor(red: 0.43, green: 0.64, blue: 0.95)) {
            session.renameLayer(barLayer, to: "Accent Bar")
            session.editComposition("Place Bar") { $0.updateLayer(barLayer) { $0.transform.position.base = .vec2(Vec2(960, 660)) } }
            animate(session, path: .scale, layer: barLayer, keys: [(0.8, .vec2(Vec2(0, 100))), (1.8, .vec2(Vec2(100, 100)))])
        }
        if let adjustment = session.newAdjustmentLayer() {
            session.renameLayer(adjustment, to: "Grade")
            session.selectLayers([adjustment])
            session.applyEffect("generate.fill")
            session.setEffectEnabled(session.composition?.layer(adjustment)?.effects.first?.id ?? UUID(), of: [adjustment], enabled: false)
        }
        // Labels, markers, a work area.
        session.editComposition("Markers") { comp in
            comp.markers = [Marker(time: MediaTime(seconds: 1.5), comment: "Title lands", label: .mango),
                            Marker(time: MediaTime(seconds: 6), comment: "Outro", label: .cerulean)]
            comp.workArea = TimeRange(start: .zero, duration: MediaTime(seconds: 8))
        }
        // The title selected, its eased keys selected, the playhead inside the animation.
        if let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }) {
            session.selectLayers([title.id])
            var selection = session.selection
            for key in title.transform.opacity.keyframes {
                selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: mainID, layerID: title.id, path: .opacity), keyframeID: key.id))
            }
            session.selection = selection
            session.perform(.easyEase)
            session.selectLayers([title.id])
        }
        session.goTo(MediaTime(seconds: 1.2))
        session.selectedItemIDs = []
        session.addToRenderQueue(mainID, to: FileManager.default.temporaryDirectory.appending(path: "Main Title.mp4"))
        session.statusMessage = "Imported \(assets.count) files"
    }

    /// Keys on `path` of `layer` at the given seconds (composition time), through the session.
    static func animate(_ session: EditorSession, path: PropertyPath, layer: UUID, keys: [(Double, PropertyValue)]) {
        session.editComposition("Animate") { comp in
            guard let index = comp.layerIndex(layer) else { return }
            let start = comp.layers[index].startTime
            comp.layers[index].updateProperty(at: path) { property in
                for (seconds, value) in keys {
                    property.insertKeyframe(Keyframe(time: MediaTime(seconds: seconds) - start, value: value))
                }
            }
        }
    }
}
