import CoreVideo
import PhasmaCore
import Metal
import PrismColorCore
import PrismColorMetal
import PrismColorVideo

/// Source planes stay on the decoder's IOSurface. The native path folds Prism's
/// signal matrix into the source draw. Other encodings use its fused video kernel.
struct SourceConversion {
    struct Uniforms {
        var source: VideoSourceUniforms
        var red: SIMD4<Float> = .zero
        var green: SIMD4<Float> = .zero
        var blue: SIMD4<Float> = .zero
        var rotation: UInt32
        var straight: UInt32
        var linear: UInt32 = 0
        var padding: UInt32 = 0
    }

    let planes: [any MTLTexture]
    let uniforms: Uniforms
    let size: PixelSize
    private let descriptor: VideoSourceDescriptor
    private let convert: Bool
    private let masteringPeak: Double?
    init(_ frame: VideoFrame, device: RenderDevice) throws {
        let format = frame.pixelFormat
        let info = MetalVideoBridge.formatInfo(for: format)
        // BGRA8 is already swizzled to RGBA by Metal and needs no range decode.
        guard format == PixelFormats.bgra8 || info != nil else {
            throw PhasmaError("The picture uses an unsupported pixel format.")
        }
        let rgb = info == nil || info?.layout == .interleavedRGBA
        var signal = frame.color.prismSignal
        let metadata = try? VideoColorBridge.metadata(of: frame.pixelBuffer)
        let tags = metadata?.signal
        masteringPeak = metadata?.masteringDisplay?.maxLuminanceCandelas
        // Resolve coding from the decoded surface. A decoder can change range and
        // packing even when the file metadata says full range.
        signal.range = info?.range ?? .full
        if rgb {
            signal.matrix = .identity
        } else {
            signal.chromaLocation = tags?.chromaLocation
        }
        // Retain CICP distinctions that an older project's ColorInfo cannot store.
        if signal.primaries == .bt601_525, tags?.primaries == .bt601_625 { signal.primaries = .bt601_625 }
        if signal.primaries == .p3D65, tags?.primaries == .dciP3 { signal.primaries = .dciP3 }
        if signal.matrix == .bt2020NonConstant, tags?.matrix == .bt2020Constant { signal.matrix = .bt2020Constant }
        let descriptor = try VideoSourceDescriptor(
            pixelFormat: format, width: frame.size.width, height: frame.size.height,
            layout: info?.layout ?? .interleavedRGBA, chroma: info?.chroma ?? .yuv444,
            packing: info?.packing ?? .native(bits: 8), signal: signal, hasAlpha: info?.hasAlpha ?? true)
        self.descriptor = descriptor
        let turns = (frame.rotationDegrees / 90 % 4 + 4) % 4
        size = turns.isMultiple(of: 2) ? frame.size : PixelSize(width: frame.size.height, height: frame.size.width)
        let alpha = rgb ? CVBufferCopyAttachment(frame.pixelBuffer, kCVImageBufferAlphaChannelModeKey, nil) as? String : nil
        let straight = alpha == (kCVImageBufferAlphaChannelMode_StraightAlpha as String)
        var u = Uniforms(source: VideoSourceUniforms(descriptor), rotation: UInt32(turns), straight: straight ? 1 : 0)
        if rgb {
            let texture = try device.makeTexture(from: frame)
            planes = [texture, texture]
        } else {
            guard let info, info.layout == .biPlanarYCbCr else {
                throw PhasmaError("The decoder must supply a two-plane video picture.")
            }
            planes = try info.planePixelFormats.enumerated().map {
                try device.texture(for: frame.pixelBuffer, plane: $0.offset, format: $0.element)
            }
        }
        let stages = try descriptor.signalStages()
        if stages.count == 1, case let .matrix(r, g, b) = stages[0] {
            u.red = r
            u.green = g
            u.blue = b
        }
        convert = signal.primaries != .bt709 || signal.transfer != .bt709 || stages.count > 1
        uniforms = u
    }

    /// Keep straight RGB unassociated until after the transfer, before any spatial filtering.
    func prepared(in context: EffectContext) throws -> (planes: [any MTLTexture], uniforms: Uniforms) {
        guard convert else { return (planes, uniforms) }
        let rgb = try PrismInput.convert(descriptor, masteringPeak: masteringPeak, planes: planes,
                                         straight: uniforms.straight != 0, in: context)
        var u = uniforms
        u.source = VideoSourceUniforms(try PrismInput.rgba(width: rgb.width, height: rgb.height))
        return ([rgb, rgb], u)
    }

    func texture(at desiredSize: PixelSize, linear: Bool = false, in context: EffectContext) throws -> any MTLTexture {
        let prepared = try prepared(in: context)
        let inputs = prepared.planes
        var u = prepared.uniforms
        if u.source.hasAlpha != 0 && u.rotation == 0 && u.straight == 0 && !linear {
            return try context.reduce(inputs[0], toward: desiredSize)
        }
        u.linear = linear ? 1 : 0
        let picture = try context.run(context.pipeline("phasma_source"), inputs: inputs, uniforms: u,
                                      width: size.width, height: size.height)
        if convert { context.reuseTextureAfterEncoding(inputs[0]) }
        return try context.reduce(picture, toward: desiredSize)
    }

    private struct MixUniforms {
        var first: Uniforms
        var second: Uniforms
        var weight: Float
    }

    func mixed(with second: Self, weight: Float, linear: Bool, in context: EffectContext) throws -> any MTLTexture {
        if size == second.size {
            let a = try prepared(in: context)
            let b = try second.prepared(in: context)
            var uniforms = MixUniforms(first: a.uniforms, second: b.uniforms, weight: weight)
            uniforms.first.linear = linear ? 1 : 0
            uniforms.second.linear = uniforms.first.linear
            let pipeline = try context.pipeline("phasma_source_mix")
            return try context.run(pipeline, inputs: a.planes + b.planes, uniforms: uniforms,
                                   width: size.width, height: size.height)
        }
        // When conversions need different grids, associate alpha and convert on each grid before
        // sampling the two pictures at matching coordinates in layer space.
        let a = try texture(at: size, linear: linear, in: context)
        let b = try second.texture(at: second.size, linear: linear, in: context)
        let pipeline = try context.pipeline("phasma_picture_mix")
        let picture = try context.run(pipeline, inputs: [a, b], uniforms: weight,
                                      width: max(a.width, b.width), height: max(a.height, b.height))
        context.reuseTextureAfterEncoding(a)
        context.reuseTextureAfterEncoding(b)
        return picture
    }

    static let shader = VideoUniforms.mslSource + VideoSourceKernel.fetchSource + """
    struct SourceUniforms {
        PrismVideoSource source;
        float4 red, green, blue;
        uint rotation, straight, linear, padding;
    };
    static uint2 sourcePosition(float2 uv, constant SourceUniforms &u) {
        if (u.rotation == 1) uv = float2(uv.y, 1.0 - uv.x);
        if (u.rotation == 2) uv = 1.0 - uv;
        if (u.rotation == 3) uv = float2(1.0 - uv.y, uv.x);
        return min(uint2(uv * float2(u.source.size)), u.source.size - 1);
    }
    static float4 sourceRGB(float4 v, constant SourceUniforms &u) {
        return float4(dot(u.red, v), dot(u.green, v), dot(u.blue, v), 1);
    }
    static float4 sourceColor(float2 uv, texture2d<float,access::read> picture, texture2d<float,access::read> chroma,
                              constant SourceUniforms &u) {
        uint2 p = sourcePosition(uv, u);
        float4 v = prismFetchSource(picture, chroma, u.source, p);
        if (!u.source.hasAlpha) v = sourceRGB(v, u);
        if (!u.linear) return u.straight ? phasma_premultiply(v) : v;
        if (!u.straight && v.a > 0) v.rgb /= v.a;
        v.rgb = phasma_to_linear(v.rgb);
        return u.straight || v.a > 0 ? phasma_premultiply(v) : v;
    }
    fragment float4 phasma_source(PhasmaVertex in [[stage_in]], texture2d<float,access::read> picture [[texture(0)]],
                                 texture2d<float,access::read> chroma [[texture(1)]],
                                 constant SourceUniforms &u [[buffer(0)]]) {
        return sourceColor(in.uv, picture, chroma, u);
    }

    struct SourceMixUniforms {
        SourceUniforms first, second;
        float weight;
    };

    fragment float4 phasma_source_mix(PhasmaVertex in [[stage_in]],
        texture2d<float,access::read> first [[texture(0)]], texture2d<float,access::read> firstChroma [[texture(1)]],
        texture2d<float,access::read> second [[texture(2)]], texture2d<float,access::read> secondChroma [[texture(3)]],
        constant SourceMixUniforms &u [[buffer(0)]]) {
        float4 a = sourceColor(in.uv, first, firstChroma, u.first);
        float4 b = sourceColor(in.uv, second, secondChroma, u.second);
        return a * (1.0 - u.weight) + b * u.weight;
    }

    fragment float4 phasma_picture_mix(PhasmaVertex in [[stage_in]],
        texture2d<float> first [[texture(0)]], texture2d<float> second [[texture(1)]],
        sampler s [[sampler(0)]], constant float &weight [[buffer(0)]]) {
        return first.sample(s, in.uv) * (1.0 - weight) + second.sample(s, in.uv) * weight;
    }
    """
}
