import CoreVideo
import Metal
import PhasmaCore

/// Reads one inspection sample on demand, outside the monitor's presentation path.
enum ViewerPixel {
    private struct Uniforms {
        var source: SourceConversion.Uniforms
        var uv: SIMD2<Float>
    }

    static func warmUp(_ device: RenderDevice) throws { _ = try pipeline(device) }

    private static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_inspect", source: shader)
    }

    @concurrent
    static func read(_ frame: VideoFrame, uv: SIMD2<Float>) async throws -> RGBAColor? {
        let size = frame.viewerDisplaySize
        let x = min(size.width - 1, Int(uv.x * Float(size.width)))
        let y = min(size.height - 1, Int(uv.y * Float(size.height)))
        if frame.rotationDegrees == 0, frame.color == .rec709,
           (CVBufferCopyAttachment(frame.pixelBuffer, kCVImageBufferAlphaChannelModeKey, nil) as? String)
            != (kCVImageBufferAlphaChannelMode_StraightAlpha as String) {
            switch frame.pixelFormat {
            case PixelFormats.bgra8:
                let p = PixelBuffers.pixel(in: frame.pixelBuffer, x: x, y: y)
                return p.map { straight(SIMD4(Double($0.r), Double($0.g), Double($0.b), Double($0.a)) / 255) }
            case PixelFormats.rgba16Float: return floatPixel(frame.pixelBuffer, x: x, y: y)
            default: break
            }
        }
        let device = try RenderDevice.shared()
        let source = try SourceConversion(frame, device: device)
        let sample = SIMD2((Float(x) + 0.5) / Float(size.width), (Float(y) + 0.5) / Float(size.height))
        let one = PixelSize(width: 1, height: 1)
        let output = try PixelBuffers.make(size: one, format: PixelFormats.rgba16Float)
        let texture = try device.texture(for: output, format: .rgba16Float, renderTarget: true)
        let pipeline = try self.pipeline(device)
        guard let command = device.queue.makeCommandBuffer() else { throw PhasmaError("Couldn't start pixel inspection.") }
        let context = EffectContext(device: device, commandBuffer: command, frameSize: one, renderScale: 1, time: frame.time)
        let prepared = try source.prepared(in: context)
        try context.draw(pipeline, inputs: prepared.planes, uniforms: Uniforms(source: prepared.uniforms, uv: sample), into: texture)
        context.submissionActivity = .viewerSubmission
        await context.commitAndWait()
        withExtendedLifetime(frame) {}
        guard command.status == .completed else { throw PhasmaError("Couldn't read the monitor pixel.") }
        return floatPixel(output, x: 0, y: 0)
    }

    private static func floatPixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> RGBAColor? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let p = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 8)
            .assumingMemoryBound(to: Float16.self)
        return straight(SIMD4(Double(p[0]), Double(p[1]), Double(p[2]), Double(p[3])))
    }

    private static func straight(_ p: SIMD4<Double>) -> RGBAColor {
        guard p.w > 0 else { return RGBAColor(red: 0, green: 0, blue: 0, alpha: 0) }
        return RGBAColor(red: p.x / p.w, green: p.y / p.w, blue: p.z / p.w, alpha: p.w)
    }

    private static let shader = SourceConversion.shader + """
    struct Inspection { SourceUniforms source; float2 uv; };
    fragment float4 phasma_inspect(PhasmaVertex in [[stage_in]], texture2d<float,access::read> picture [[texture(0)]],
                                  texture2d<float,access::read> chroma [[texture(1)]],
                                  constant Inspection &u [[buffer(0)]]) {
        return sourceColor(u.uv, picture, chroma, u.source);
    }
    """
}
