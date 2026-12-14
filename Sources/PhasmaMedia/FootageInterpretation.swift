import CoreVideo
import Metal
import Foundation
import PhasmaCore

/// Decode overrides that can be saved with a footage asset when the Core model gains
/// interpretation fields. A nil rate preserves the source's original cadence.
public struct FootageInterpretation: Hashable, Codable, Sendable {
    public enum Alpha: Hashable, Codable, Sendable {
        case source
        case straight
        /// RGB was premultiplied against this matte before it was stored.
        case premultiplied(matte: RGBAColor)
    }

    public var alpha: Alpha
    public var frameRate: FrameRate?
    public var loopCount: Int

    public init(alpha: Alpha = .source, frameRate: FrameRate? = nil, loopCount: Int = 1) {
        self.alpha = alpha
        self.frameRate = frameRate
        self.loopCount = max(loopCount, 1)
    }

    /// Source time after interpreting cadence and applying finite repeats.
    public func sourceTime(_ time: MediaTime, for asset: MediaAsset) -> MediaTime {
        let speed: Double
        if let frameRate, let original = asset.info.video?.frameRate {
            speed = frameRate.fps / original.fps
        } else {
            speed = 1
        }
        let scaled = MediaTime(seconds: max(0, time.seconds) * speed)
        let duration = asset.info.duration.ticks
        guard duration > 0 else { return .zero }
        let iteration = scaled.ticks / duration
        return iteration < max(loopCount, 1) ? MediaTime(ticks: scaled.ticks % duration) : MediaTime(ticks: duration - 1)
    }
}

extension MediaLibrary {
    /// Reads footage using an explicit interpretation. For ordinary project playback, the
    /// evaluator maps source time and the decoder reads the interpretation stored on the asset.
    public func frame(for asset: MediaAsset, at time: MediaTime, access: FrameAccess,
                      interpretation: FootageInterpretation) async throws -> VideoFrame {
        var interpreted = asset
        switch interpretation.alpha {
        case .source: interpreted.interpretation.alpha = .automatic
        case .straight: interpreted.interpretation.alpha = .straight
        case .premultiplied(let matte): interpreted.interpretation.alpha = .premultiplied(matte: matte)
        }
        return try await frame(for: interpreted, at: interpretation.sourceTime(time, for: asset), access: access)
    }

    /// Lets the engine submit footage conversions to its existing Metal command queue.
    package func setFootageCommandQueue(_ queue: any MTLCommandQueue) {
        pictures.setFootageCommandQueue(queue)
    }
}

/// A single GPU pass for interpreted alpha. The output surfaces become the decoder cache entries.
final class AlphaConversion: @unchecked Sendable {
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    private let textures: CVMetalTextureCache

    init(queue: any MTLCommandQueue) throws {
        self.queue = queue
        let device = queue.device
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        guard let function = library.makeFunction(name: "interpretAlpha") else {
            throw PhasmaError("The footage alpha shader is unavailable.")
        }
        pipeline = try device.makeComputePipelineState(function: function)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw PhasmaError("The footage texture cache could not be made.")
        }
        textures = cache
    }

    static let standalone = Result<AlphaConversion, any Error> {
        guard let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else {
            throw PhasmaError("Footage alpha interpretation requires a Metal device.")
        }
        return try AlphaConversion(queue: queue)
    }

    static func apply(_ frame: VideoFrame, mode: AlphaInterpretation, imageIO: Bool,
                      queue: (any MTLCommandQueue)?) async throws -> VideoFrame {
        guard mode != .automatic, frame.pixelFormat == PixelFormats.bgra8 || frame.pixelFormat == PixelFormats.rgba16Float else {
            return frame
        }
        let conversion = try queue.map(conversion(for:)) ?? standalone.get()
        return try await conversion.apply(frame, mode: mode, imageIO: imageIO)
    }

    // Errors from pipeline creation are retained along with successful results. Creation is rare,
    // and never happens on a caller that simply wants a cache hit.
    private static let shared = NSLock()
    nonisolated(unsafe) private static weak var savedQueue: (any MTLCommandQueue)?
    nonisolated(unsafe) private static var saved: Result<AlphaConversion, any Error>?

    private static func conversion(for queue: any MTLCommandQueue) throws -> AlphaConversion {
        try shared.withLock {
            if savedQueue !== queue {
                savedQueue = queue
                saved = Result { try AlphaConversion(queue: queue) }
            }
            guard let saved else { throw PhasmaError("The footage alpha pipeline was not initialized.") }
            return try saved.get()
        }
    }

    private func apply(_ frame: VideoFrame, mode: AlphaInterpretation, imageIO: Bool) async throws -> VideoFrame {
        let size = frame.size
        let format: MTLPixelFormat = frame.pixelFormat == PixelFormats.bgra8 ? .bgra8Unorm : .rgba16Float
        let destination = try PixelBuffers.make(size: size, format: frame.pixelFormat)
        let source = try texture(frame.pixelBuffer, size: size, format: format, usage: .shaderRead)
        let output = try texture(destination, size: size, format: format, usage: .shaderWrite)
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw PhasmaError("The footage alpha conversion could not be encoded.")
        }
        let modeTag: Float
        var matte = SIMD4<Float>(repeating: 0)
        switch mode {
        case .automatic: return frame
        case .straight: modeTag = 0
        case .premultiplied(let color):
            modeTag = 1
            matte = SIMD4(Float(color.red), Float(color.green), Float(color.blue), 0)
        case .ignore: modeTag = 2
        }
        let straightTag = kCVImageBufferAlphaChannelMode_StraightAlpha as String
        let sourceAlpha = CVBufferCopyAttachment(frame.pixelBuffer, kCVImageBufferAlphaChannelModeKey, nil) as? String
        var flags = SIMD2<Float>(modeTag, imageIO || (mode == .ignore && sourceAlpha != straightTag) ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source.texture, index: 0)
        encoder.setTexture(output.texture, index: 1)
        encoder.setBytes(&matte, length: MemoryLayout.size(ofValue: matte), index: 0)
        encoder.setBytes(&flags, length: MemoryLayout.size(ofValue: flags), index: 1)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1))
        encoder.endEncoding()
        let success: Bool = await withCheckedContinuation { continuation in
            command.addCompletedHandler { continuation.resume(returning: $0.status == .completed) }
            ActivityCounters.record(.mediaSubmission)
            command.commit()
        }
        withExtendedLifetime((source.bridge, output.bridge)) {}
        guard success else { throw PhasmaError("The footage alpha conversion did not finish.") }
        CVBufferPropagateAttachments(frame.pixelBuffer, destination)
        CVBufferSetAttachment(destination, kCVImageBufferAlphaChannelModeKey, mode == .straight
                              ? kCVImageBufferAlphaChannelMode_StraightAlpha
                              : kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        return VideoFrame(pixelBuffer: destination, time: frame.time, color: frame.color,
                          rotationDegrees: frame.rotationDegrees)
    }

    private func texture(_ buffer: CVPixelBuffer, size: PixelSize, format: MTLPixelFormat,
                         usage: MTLTextureUsage) throws -> (texture: any MTLTexture, bridge: CVMetalTexture) {
        var bridge: CVMetalTexture?
        let attributes = [kCVMetalTextureUsage: NSNumber(value: usage.rawValue)] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(nil, textures, buffer, attributes, format,
                                                        size.width, size.height, 0, &bridge) == kCVReturnSuccess,
              let bridge, let texture = CVMetalTextureGetTexture(bridge) else {
            throw PhasmaError("A footage alpha texture could not be made.")
        }
        return (texture, bridge)
    }

    // ImageIO has associated the stored samples already. First recover those samples where
    // possible, then reverse C = A × F + (1 − A) × M for footage composited over a matte.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void interpretAlpha(texture2d<float, access::read> source [[texture(0)]],
                               texture2d<float, access::write> destination [[texture(1)]],
                               constant float4& matte [[buffer(0)]],
                               constant float2& flags [[buffer(1)]],
                               uint2 at [[thread_position_in_grid]]) {
        if (at.x >= destination.get_width() || at.y >= destination.get_height()) return;
        float4 pixel = source.read(at);
        float3 rgb = flags.y > 0.0f ? (pixel.a > 0.0f ? pixel.rgb / pixel.a : float3(0)) : pixel.rgb;
        if (flags.x == 1.0f) rgb = pixel.a > 0.0f ? rgb - (1.0f - pixel.a) * matte.rgb : float3(0);
        destination.write(float4(rgb, flags.x == 2.0f ? 1.0f : pixel.a), at);
    }
    """
}
