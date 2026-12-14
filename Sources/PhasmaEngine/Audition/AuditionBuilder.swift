import Foundation
import PhasmaCore
import PhasmaEval

extension TextRecipeAudition {
    static func buildProject(for recipe: TextRecipe, document: TextDocument, size: PixelSize) throws -> (project: Project, compositionID: UUID) {
        guard !size.isEmpty else {
            throw PhasmaError("The text recipe preview size must be positive.")
        }
        let duration = max(recipe.previewDuration, frameRate.frameDuration)
        var composition = Composition(name: recipe.name, size: size, frameRate: frameRate, duration: duration)
        let layer = makeFittedTextLayer(document: document, size: size, in: composition)
        composition.layers = [layer]
        try composition.applyTextRecipe(recipe, to: layer.id, at: .zero)
        var project = Project(name: "Audition")
        project.compositions = [composition]
        return (project, composition.id)
    }

    static func buildProject(forEffect typeID: String, document: TextDocument, size: PixelSize) throws -> (project: Project, compositionID: UUID) {
        guard !size.isEmpty else {
            throw PhasmaError("The effect preview size must be positive.")
        }
        guard let descriptor = EffectCatalog.descriptor(for: typeID) else {
            throw PhasmaError("The effect “\(typeID)” is not registered.")
        }
        let duration = max(effectPreviewDuration, effectFrameRate.frameDuration)
        var composition = Composition(name: descriptor.name, size: size, frameRate: effectFrameRate, duration: duration)
        var layer = makeFittedTextLayer(document: document, size: size, in: composition)
        layer.effects = [descriptor.makeInstance()]
        composition.layers = [layer]
        var project = Project(name: "Audition")
        project.compositions = [composition]
        return (project, composition.id)
    }

    static func buildRestProject(document: TextDocument, size: PixelSize) throws -> (project: Project, compositionID: UUID) {
        guard !size.isEmpty else {
            throw PhasmaError("The effect preview size must be positive.")
        }
        let duration = max(effectPreviewDuration, effectFrameRate.frameDuration)
        var composition = Composition(name: "Rest", size: size, frameRate: effectFrameRate, duration: duration)
        let layer = makeFittedTextLayer(document: document, size: size, in: composition)
        composition.layers = [layer]
        var project = Project(name: "Audition")
        project.compositions = [composition]
        return (project, composition.id)
    }

    private static func makeFittedTextLayer(document: TextDocument, size: PixelSize, in composition: Composition) -> Layer {
        var layer = Layer.text(document, name: "Preview", position: .zero, in: composition)

        // Measure the plain document's bounds with the evaluator so point and box text both fit
        // cleanly with a margin while keeping box text's original boxSize intact.
        var probeComposition = composition
        probeComposition.layers = [layer]
        var probeProject = Project(name: "Audition")
        probeProject.compositions = [probeComposition]
        let measured = Evaluator(project: probeProject).contentBounds(of: layer.id, in: probeComposition.id, at: .zero)

        let fitBounds: Rect
        if !measured.isEmpty {
            fitBounds = measured
        } else if let box = document.boxSize, box.x > 0, box.y > 0 {
            fitBounds = Rect(x: 0, y: 0, width: box.x, height: box.y)
        } else {
            fitBounds = .zero
        }

        let center = Vec2(Double(size.width) / 2, Double(size.height) / 2)
        if !fitBounds.isEmpty {
            let margin = 0.12
            let availableWidth = Double(size.width) * (1 - 2 * margin)
            let availableHeight = Double(size.height) * (1 - 2 * margin)
            let scaleX = fitBounds.width > 1e-6 ? availableWidth / fitBounds.width : Double.infinity
            let scaleY = fitBounds.height > 1e-6 ? availableHeight / fitBounds.height : Double.infinity
            let raw = min(scaleX, scaleY)
            let fitScale = raw.isFinite && raw > 0 ? min(raw, 4.0) : 1.0
            layer.transform.anchorPoint = .vec2(fitBounds.x + fitBounds.width / 2, fitBounds.y + fitBounds.height / 2, spatial: true)
            layer.transform.position = .vec2(center.x, center.y, spatial: true)
            layer.transform.scale = .vec2(fitScale * 100, fitScale * 100)
        } else {
            layer.transform.anchorPoint = .vec2(0, 0, spatial: true)
            layer.transform.position = .vec2(center.x, center.y, spatial: true)
            layer.transform.scale = .vec2(100, 100)
        }
        return layer
    }

    static func snap(_ time: MediaTime, duration: MediaTime, rate: FrameRate = frameRate) -> MediaTime {
        let last = max(.zero, duration - MediaTime(ticks: 1))
        return rate.floor(min(max(time, .zero), last))
    }
}
