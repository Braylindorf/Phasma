// OWNER: Viewer workstream. A headless viewer for tests: a session with one composition, the
// composition viewer laid out at a known size, and helpers that drive its tools with synthetic
// pointer events in composition pixels.
import AppKit
import Foundation
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
final class ViewerHarness {
    let session: EditorSession
    let view: CompositionViewerView
    /// The end of the responder chain, as in the window.
    let actions: WorkspaceActions
    var controller: ViewerController { view.controller }
    static let menu = MainMenu.build()

    init(size: PixelSize = PixelSize(width: 400, height: 200), viewSize: CGSize = CGSize(width: 1000, height: 632)) throws {
        session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Main", size: size, duration: MediaTime(seconds: 4)))
        session.isSnappingEnabled = false
        view = CompositionViewerView(session: session)
        actions = WorkspaceActions(session: session)
        view.nextResponder = actions
        view.frame = NSRect(origin: .zero, size: viewSize)
        view.layout()
    }

    var composition: Composition { session.composition! }

    @discardableResult
    func add(_ layer: Layer) -> UUID {
        session.addLayer(layer)
        view.projectDidChange(session.project)
        return layer.id
    }

    func layer(_ id: UUID) -> Layer { composition.layer(id)! }

    func point(_ p: Vec2) -> CGPoint { controller.mapping.view(p) }

    func event(_ p: Vec2, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) -> PointerEvent {
        PointerEvent(location: point(p), modifiers: modifiers, clickCount: clicks)
    }

    func click(_ p: Vec2, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        controller.mouseDown(event(p, modifiers, clicks: clicks))
        controller.mouseUp(event(p, modifiers, clicks: clicks))
    }

    /// Presses at `a`, moves to `b` in `steps` equal steps (each a mouse-dragged event), and releases
    /// unless `release` is false.
    func drag(_ a: Vec2, _ b: Vec2, steps: Int = 6, _ modifiers: NSEvent.ModifierFlags = [], release: Bool = true) {
        controller.mouseDown(event(a, modifiers))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            controller.mouseDragged(event(a + (b - a) * t, modifiers))
        }
        if release { controller.mouseUp(event(b, modifiers)) }
    }

    /// Sends a key as the app receives it with the viewer focused: the menu bar's key equivalent first,
    /// through the responder chain from the overlay, else the overlay's `keyDown`. Returns the menu action.
    @discardableResult
    func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) -> Selector? {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        let action = KeyRouting.send(event, to: view.overlay, menu: Self.menu)
        // The viewer follows the session's tool through observation (a main-queue hop in the app).
        view.sessionDidChangeForTests()
        return action
    }

    func value(_ path: PropertyPath, _ id: UUID) -> PropertyValue? { session.value(of: path, layer: id) }

    func vec(_ path: PropertyPath, _ id: UUID) -> Vec2 { value(path, id)?.vec2 ?? Vec2(.nan, .nan) }

    /// A layer point's place in the composition, from the evaluator the renderer uses.
    func world(_ id: UUID, _ p: Vec2) -> Vec2 {
        Affine2(session.preview.evaluator.worldMatrix(of: id, in: composition.id, at: session.currentTime)).apply(p)
    }

    func solid(_ name: String, size: PixelSize, at position: Vec2, color: RGBAColor = .white) -> Layer {
        var layer = Layer.solid(name: name, color: color, size: size, in: composition)
        layer.transform.position = .vec2(position.x, position.y, spatial: true)
        return layer
    }
}

func near(_ a: Vec2, _ b: Vec2, _ tolerance: Double = 1e-9) -> Bool {
    abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }
