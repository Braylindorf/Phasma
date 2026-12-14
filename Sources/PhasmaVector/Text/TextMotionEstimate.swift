import PhasmaCore
import simd

/// Approximates the shutter travel from five sampled text placements in screen space.
package enum TextMotionEstimate {
    package struct Sample {
        package let text: SampledText
        package let transform: Matrix4
        package let opacity: Double

        package init(text: SampledText, transform: Matrix4, opacity: Double) {
            self.text = text
            self.transform = transform
            self.opacity = opacity
        }
    }

    /// Returns nil when glyph identity changes or its motion cannot be measured.
    package static func measure(_ samples: [Sample], scale: Double) -> (travel: Double, appearanceChanged: Bool)? {
        guard let first = samples.first else { return (0, false) }
        guard samples.allSatisfy({ $0.text.document == first.text.document }) else { return nil }
        if samples.allSatisfy({ $0.text == first.text && $0.transform == first.transform && $0.opacity == first.opacity }) {
            return (0, false)
        }
        // The regular text plan warms this cache. On its first miss, shape the document once
        // for both this estimate and the frames themselves. No transformed outlines are built here.
        let data = TextLayout.cached(first.text.document)
        let glyphs = data.layout.glyphs
        guard !glyphs.isEmpty else { return (0, false) }
        var appearance = false
        var travel = [SIMD4<Double>](repeating: .zero, count: glyphs.count)
        var previous = first
        var (priorPlacements, priorClips) = place(first.text, data: data)
        for i in 1..<samples.count {
            let sample = samples[i]
            let (placements, clipped) = place(sample.text, data: data)
            appearance = appearance || sample.opacity != previous.opacity || sample.text.outline != previous.text.outline
                || clipped != priorClips
            for i in glyphs.indices {
                let r = glyphs[i].inkBounds
                guard !r.isEmpty else { continue }
                let old = priorPlacements[i], current = placements[i]
                if old.opacity != current.opacity || old.blur != current.blur || old.fill != current.fill
                    || old.stroke != current.stroke || old.strokeWidth != current.strokeWidth {
                    appearance = true
                }
                for corner in 0..<4 {
                    let point = Vec2(corner & 1 == 0 ? r.minX : r.maxX, corner & 2 == 0 ? r.minY : r.maxY)
                    let a = previous.transform.apply(old.matrix.point(point))
                    let b = sample.transform.apply(current.matrix.point(point))
                    let distance = simd_length(b - a) * scale
                    guard distance.isFinite else { return nil }
                    travel[i][corner] += distance
                }
            }
            previous = sample
            priorPlacements = placements
            priorClips = clipped
        }
        return (travel.map { $0.max() }.max() ?? 0, appearance)
    }

    // The same placement pass the drawing uses (`TextDrawing.computePlacements`), so the estimate
    // can never disagree with what is drawn.
    private static func place(_ text: SampledText, data: CachedTextLayout) -> ([Placement], [Bool]) {
        let result = TextDrawing.computePlacements(text, data: data, trackClips: true)
        return (result.placements, result.clippedLines)
    }
}
