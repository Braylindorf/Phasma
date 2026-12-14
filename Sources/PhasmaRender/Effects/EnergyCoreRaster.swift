import Metal
import PhasmaCore

/// Renders round-joined segments of an animated centerline directly. A capsule is the
/// Minkowski sum of a segment and a disc (SVG 2, stroke shape). Max blending forms the
/// union of their one-pixel antialiasing ramps without accumulating light at dense joins.
enum EnergyCoreRaster {
    struct Uniforms {
        var origin, viewport: SIMD2<Float>
        var trim: SIMD4<Float>
        var radius, amplitude, wavelength, phase: Float
        var seed, kind, sequential: UInt32
    }

    private static let pipeline = Result {
        let device = try RenderDevice.shared().device
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: EnergyStrokeShaders.source, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Energy displaced stroke"
        descriptor.vertexFunction = library.makeFunction(name: "energy_segment")
        descriptor.fragmentFunction = library.makeFunction(name: "energy_capsule")
        let color = descriptor.colorAttachments[0]
        color?.pixelFormat = .r16Float
        color?.isBlendingEnabled = true
        color?.sourceRGBBlendFactor = .one
        color?.destinationRGBBlendFactor = .one
        color?.rgbBlendOperation = .max
        color?.alphaBlendOperation = .max
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func warmUp() throws { _ = try pipeline.get() }

    static func encode(mesh: EnergyMesh, uniforms: Uniforms, into texture: any MTLTexture,
                       size: PixelSize, extent: PixelSize, context: EffectContext, trace: EnergyStageTrace?) throws {
        let state = try pipeline.get()
        let encoder = try trace?.encoder(in: context, name: "Displaced core", target: texture, size: extent, load: .clear)
            ?? context.renderPass(into: texture, load: .clear, rasterSize: extent)
        encoder.setRenderPipelineState(state)
        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: size.width, height: size.height))
        withMetalUniforms(uniforms) { encoder.setVertexBytes($0, length: $1, index: 0) }
        encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: mesh.count)
        encoder.endEncoding()
    }
}
