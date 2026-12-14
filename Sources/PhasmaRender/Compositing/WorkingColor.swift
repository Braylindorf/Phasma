import PrismColorCore
import Foundation
import Metal
import PhasmaCore

enum WorkingColor {
    // ITU-R BT.709, extended sign-symmetrically outside the nominal display interval.
    static func light(_ encoded: Float) -> Float {
        copysign(Float(PrismColorCore.TransferFunction.bt709.decode(Double(abs(encoded)))), encoded)
    }

    static func light(_ straight: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(light(straight.x), light(straight.y), light(straight.z), straight.w)
    }

    static func convert(_ texture: any MTLTexture, from source: BlendDomain, to destination: BlendDomain,
                        in context: EffectContext, rasterSize: PixelSize? = nil) throws -> any MTLTexture {
        guard source != destination else { return texture }
        let pipeline = try context.pipeline("phasma_transfer")
        let uniforms = UInt32(destination == .linear ? 1 : 0)
        guard let rasterSize else { return try context.run(pipeline, inputs: [texture], uniforms: uniforms) }
        let result = try context.makeTexture(width: texture.width, height: texture.height)
        try context.drawRaster(pipeline, inputs: [texture], uniforms: uniforms, into: result, extent: rasterSize)
        return result
    }
}
