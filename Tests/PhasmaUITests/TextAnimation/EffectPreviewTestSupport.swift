// OWNER: Interface workstream (U1, Round 5B). What the Effects & Presets and Effect Controls tests
// share: preview sources (a CPU stand-in that can hold a frame back or fail, and one that renders with
// the real engine the way the Audition workstream's previews will), a surface without a view, a
// clock the test steps by hand, the sample text effect and, until the Energy workstream's effect is
// on this branch, Energy's descriptor from ROUND5B's parameter table.
import AppKit
import Foundation
import os
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaRender
@testable import PhasmaUI

/// The sample text animation registered on main.
let sampleTextEffectID = "text.entrance.baselineRise"
/// The first row of the first family: on screen when Text Animations opens, whatever the panel's height.
let firstTextEffectID = "text.entrance.fadeIn"
let energyEffectID = "generate.energy"

/// Makes sure the text effects (and Energy's descriptor) are in the catalog.
func registerTestEffects() {
    TextEffects.registerDescriptors()
    if EffectCatalog.descriptor(for: energyEffectID) == nil { EffectCatalog.register([energyDescriptor]) }
}

/// Energy as ROUND5B's table describes it (ids, ranges, defaults, choice order). Registered only when
/// the real one (the Energy workstream's, `PhasmaRender`) isn't.
let energyDescriptor: EffectDescriptor = {
    func n(_ id: String, _ name: String, _ d: Double, _ lo: Double, _ hi: Double, _ unit: PropertyUnit = .none, group: String? = nil) -> PropertySpec {
        var spec = PropertySpec.number(id, name, default: d, min: lo, max: hi, unit: unit)
        spec.group = group
        return spec
    }
    func choice(_ id: String, _ name: String, _ names: [String], group: String? = nil) -> PropertySpec {
        var spec = PropertySpec.choice(id, name, names)
        spec.group = group
        return spec
    }
    func colour(_ id: String, _ name: String, _ c: RGBAColor) -> PropertySpec { .color(id, name, default: c) }
    var start = PropertySpec.vec2("startPoint", "Start Point", default: Vec2(0, 0), unit: .pixels)
    start.group = "Line"
    var end = PropertySpec.vec2("endPoint", "End Point", default: Vec2(256, 0), unit: .pixels)
    end.group = "Line"
    let params: [PropertySpec] = [
        choice("coreSource", "Core Source", ["Text & Shape Paths", "Masks", "Line"]),
        colour("coreColor", "Core Color", .white), colour("glowColor", "Glow Color", RGBAColor(red: 0.25, green: 0.8, blue: 1)),
        start, end,
        n("coreSize", "Core Size", 3, 0, 128, .pixels, group: "Core"),
        n("glowIntensity", "Glow Intensity", 150, 0, 800, .percent, group: "Glow"),
        n("glowSpread", "Glow Spread", 48, 0, 512, .pixels, group: "Glow"),
        n("glowBias", "Glow Falloff", 1.5, 0.25, 4, group: "Glow"),
        n("startOffset", "Start Offset", 0, 0, 100, .percent, group: "Offsets"),
        n("endOffset", "End Offset", 100, 0, 100, .percent, group: "Offsets"),
        n("startTaper", "Start Taper", 0, 0, 100, .percent, group: "Offsets"),
        n("endTaper", "End Taper", 0, 0, 100, .percent, group: "Offsets"),
        choice("trimOrder", "Trim Order", ["Simultaneous", "Sequential"], group: "Offsets"),
        choice("coreNoiseType", "Core Noise", ["Smooth", "Fractal", "Ridge"], group: "Distortion"),
        n("coreDistortion", "Core Distortion", 0, 0, 128, .pixels, group: "Distortion"),
        n("coreNoiseScale", "Core Noise Scale", 32, 1, 1024, .pixels, group: "Distortion"),
        n("coreNoiseSpeed", "Core Noise Speed", 1, -20, 20, group: "Distortion"),
        choice("glowNoiseType", "Glow Noise", ["Smooth", "Fractal", "Ridge"], group: "Distortion"),
        n("glowDistortion", "Glow Distortion", 0, 0, 128, .pixels, group: "Distortion"),
        n("glowNoiseScale", "Glow Noise Scale", 64, 1, 1024, .pixels, group: "Distortion"),
        n("glowNoiseSpeed", "Glow Noise Speed", 0.5, -20, 20, group: "Distortion"),
        n("flickerAmount", "Flicker", 0, 0, 100, .percent, group: "Flicker"),
        n("flickerSpeed", "Flicker Speed", 6, 0, 30, group: "Flicker"),
        n("seed", "Seed", 1, 0, 65535, group: "Flicker"),
        n("glow1Size", "Glow 1 Size", 12.5, 0, 200, .percent, group: "Glow Layers"),
        n("glow2Size", "Glow 2 Size", 25, 0, 200, .percent, group: "Glow Layers"),
        n("glow3Size", "Glow 3 Size", 50, 0, 200, .percent, group: "Glow Layers"),
        n("glow4Size", "Glow 4 Size", 100, 0, 200, .percent, group: "Glow Layers"),
        n("glow1Intensity", "Glow 1 Intensity", 100, 0, 400, .percent, group: "Glow Layers"),
        n("glow2Intensity", "Glow 2 Intensity", 100, 0, 400, .percent, group: "Glow Layers"),
        n("glow3Intensity", "Glow 3 Intensity", 100, 0, 400, .percent, group: "Glow Layers"),
        n("glow4Intensity", "Glow 4 Intensity", 100, 0, 400, .percent, group: "Glow Layers"),
        choice("composite", "Composite", ["Add Over", "Transparent", "Alpha Matte"]),
    ]
    return EffectDescriptor(id: energyEffectID, name: "Energy", category: "Generate", parameters: params, usesTime: true,
                            contourInput: EffectContourInput(sourceParameterID: "coreSource", lineStartParameterID: "startPoint", lineEndParameterID: "endPoint"))
}()

/// Preview frames drawn on the CPU: a dark card with the words and the frame's number. It can fail
/// (the engine can't preview yet), or hold one frame back until released (a slow frame).
final class StandInEffectSource: EffectPreviewSource, @unchecked Sendable {
    let fails: Bool
    private let lock = OSAllocatedUnfairLock(initialState: (posters: 0, frames: 0, heldIndex: -1, held: [CheckedContinuation<Void, Never>]()))
    init(fails: Bool = false) { self.fails = fails }

    var posterCount: Int { lock.withLock { $0.posters } }
    var frameCount: Int { lock.withLock { $0.frames } }

    /// Frame `index` waits until `release()`.
    func hold(_ index: Int) { lock.withLock { $0.heldIndex = index } }
    func release() {
        let waiting = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.heldIndex = -1
            defer { state.held = [] }
            return state.held
        }
        waiting.forEach { $0.resume() }
    }

    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        lock.withLock { $0.posters += 1 }
        if fails { throw PhasmaError("Effect previews aren't available yet.") }
        return try Self.card(document: document, label: nil, size: size, time: .zero)
    }

    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        lock.withLock { $0.frames += 1 }
        try context.checkCancelled()
        if fails { throw PhasmaError("Effect previews aren't available yet.") }
        let index = EffectPreviewPlayer.frameRate.frameIndex(at: time)
        let wait = lock.withLock { $0.heldIndex == index }
        if wait {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { state -> Bool in
                    if state.heldIndex != index { return true }
                    state.held.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        try context.checkCancelled()
        return try Self.card(document: document, label: "\(index)", size: size, time: time)
    }

    static func card(document: TextDocument, label: String?, size: PixelSize, time: MediaTime) throws -> VideoFrame {
        let buffer = try PixelBuffers.make(size: size)
        PixelBuffers.draw(into: buffer) { cg in
            cg.setFillColor(CGColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1))
            cg.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            let ns = NSGraphicsContext(cgContext: cg, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            let words = NSAttributedString(string: document.text, attributes: [
                .font: NSFont.systemFont(ofSize: min(CGFloat(size.height) * 0.3, CGFloat(size.width) * 1.4 / CGFloat(max(document.text.count, 1))), weight: .bold),
                .foregroundColor: NSColor.white,
            ])
            let w = words.size()
            words.draw(at: CGPoint(x: (CGFloat(size.width) - w.width) / 2, y: (CGFloat(size.height) - w.height) / 2))
            if let label {
                NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.gray]).draw(at: CGPoint(x: 4, y: 2))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return VideoFrame(pixelBuffer: buffer, time: time)
    }
}

/// Previews rendered by the real engine, built the way `TextRecipeAudition.project(forEffect:…)` is
/// documented (one text layer holding a copy of the words, scaled and centred to fit with a margin,
/// one instance of the effect at its defaults, 30 fps, two seconds), for pictures and measurements
/// while the Audition workstream's bodies are still stubs on this branch.
final class EnginePreviewSource: EffectPreviewSource, @unchecked Sendable {
    let compositor: Compositor
    private let lock = OSAllocatedUnfairLock(initialState: [String: (Project, UUID, Evaluator)]())
    init(compositor: Compositor) { self.compositor = compositor }

    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        try await frame(effect: typeID, document: document, at: TextRecipeAudition.effectPreviewDuration.scaled(by: 0.35), size: size, context: context)
    }

    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        try context.checkCancelled()
        let (_, compositionID, evaluator) = try prepared(typeID, document: document, size: size)
        let rate = TextRecipeAudition.effectFrameRate
        let request = RenderRequest(time: rate.floor(time), scale: 1, intent: .preview, allowsMotionBlur: false)
        guard let plan = evaluator.plan(compositionID, request) else { throw PhasmaError("No plan.") }
        return try await compositor.render(plan, sources: SourceFrames())
    }

    private func prepared(_ typeID: String, document: TextDocument, size: PixelSize) throws -> (Project, UUID, Evaluator) {
        let key = "\(typeID)|\(document.text)|\(size.width)x\(size.height)"
        if let hit = lock.withLock({ $0[key] }) { return hit }
        guard let descriptor = EffectCatalog.descriptor(for: typeID) else { throw PhasmaError("No such effect.") }
        let rate = TextRecipeAudition.effectFrameRate
        var composition = Composition(name: descriptor.name, size: size, frameRate: rate, duration: TextRecipeAudition.effectPreviewDuration)
        var layer = Layer.text(document, name: "Preview", position: .zero, in: composition)
        var probe = composition
        probe.layers = [layer]
        var probeProject = Project(name: "Probe")
        probeProject.compositions = [probe]
        let bounds = Evaluator(project: probeProject).contentBounds(of: layer.id, in: probe.id, at: .zero)
        let margin = 0.12
        let scale = bounds.isEmpty ? 1 : min(Double(size.width) * (1 - 2 * margin) / bounds.width, Double(size.height) * (1 - 2 * margin) / bounds.height, 4)
        layer.transform.anchorPoint = .vec2(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2, spatial: true)
        layer.transform.position = .vec2(Double(size.width) / 2, Double(size.height) / 2, spatial: true)
        layer.transform.scale = .vec2(scale * 100, scale * 100)
        layer.effects = [descriptor.makeInstance()]
        composition.layers = [layer]
        var project = Project(name: "Preview")
        project.compositions = [composition]
        let made = (project, composition.id, Evaluator(project: project))
        lock.withLock { $0[key] = made }
        return made
    }
}

/// A preview surface without a view: what was shown, and a way to wait for it.
@MainActor
final class RecordingPreviewSurface: EffectPreviewSurface {
    let effectID: String
    var wantsPoster = true
    private(set) var shown: [VideoFrame?] = []
    private(set) var playing = false

    init(_ id: String) { effectID = id }

    func show(_ frame: VideoFrame?) { shown.append(frame) }
    func setPlaying(_ playing: Bool) { self.playing = playing }
    func makeClock() -> (any PreviewClock)? { nil }
}

/// A clock the test steps: `advance(to:)` is one display refresh.
@MainActor
final class ManualClock: PreviewClock {
    private var tick: (@MainActor (CFTimeInterval) -> Void)?
    private(set) var starts = 0
    var isRunning: Bool { tick != nil }

    func start(_ tick: @escaping @MainActor (CFTimeInterval) -> Void) {
        starts += 1
        self.tick = tick
    }

    func stop() { tick = nil }

    func advance(to time: CFTimeInterval) { tick?(time) }
}

/// Turns the main run loop until `condition` holds, for at most `seconds` (other tests may hold the
/// main actor). Returns whether it held.
@MainActor
func waitUntil(seconds: Double = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}
