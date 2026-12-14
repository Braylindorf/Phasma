import Foundation
import Metal
import PhasmaCore

extension EffectContext {
    /// `texture` area-filtered down in steps of at most 2× until it is no larger than `size` (times
    /// `limit`), so a big source drawn small doesn't shimmer. Returns `texture` itself when it is
    /// already small enough.
    func reduce(_ texture: any MTLTexture, toward size: PixelSize, limit: Double = 1.01,
                rasterSize: PixelSize? = nil) throws -> any MTLTexture {
        var input = texture
        var source = rasterSize ?? PixelSize(width: input.width, height: input.height)
        while Double(source.width) > Double(size.width) * limit || Double(source.height) > Double(size.height) * limit {
            let width = min(source.width, max(size.width, (source.width + 1) / 2))
            let height = min(source.height, max(size.height, (source.height + 1) / 2))
            let uniforms = SIMD4(Float(source.width) / Float(width), Float(source.height) / Float(height),
                                 Float(source.width), Float(source.height))
            let area = try device.pipeline(fragment: "phasma_area", source: LayerShaders.source)
            input = try run(area, inputs: [input], uniforms: uniforms, width: width, height: height)
            source = PixelSize(width: width, height: height)
        }
        return input
    }
}
