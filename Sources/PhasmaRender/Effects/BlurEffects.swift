import Foundation
import Metal
import PhasmaCore

private let blurCategory = "Blur & Sharpen"

struct SeparableBlurEffect: LayerBoundsEffect {
    static let all = [
        Self("blur.gaussian", "Gaussian Blur", box: false),
        Self("blur.fastBox", "Fast Box Blur", box: true),
    ]

    let descriptor: EffectDescriptor
    let box: Bool
    var prefersLinearInput: Bool { true }

    private init(_ id: String, _ name: String, box: Bool) {
        self.box = box
        var specs: [PropertySpec] = [
            .px("radius", box ? "Blur Radius" : "Blurriness", 0, 0...512, slider: 0...100),
            .mode("axis", "Blur Dimensions", ["Horizontal and Vertical", "Horizontal", "Vertical"]),
            .flag("repeatEdge", "Repeat Edge Pixels", false),
        ]
        if box { specs.append(.fx("iterations", "Iterations", 3, 1...8)) }
        descriptor = .init(id: id, name: name, category: blurCategory, parameters: specs)
    }

    func isIdentity(_ params: EffectValues) -> Bool { bounded("radius", params) == 0 }

    private func iterations(_ params: EffectValues) -> Int { box ? Int(bounded("iterations", params).rounded()) : 1 }

    func expansion(_ params: EffectValues) -> Double {
        let radius = bounded("radius", params)
        guard radius > 0, !bool("repeatEdge", in: params) else { return 0 }
        return BlurKernel.expansion(radius: radius, box: box, iterations: iterations(params))
    }

    func expansion(_ params: EffectValues, sourceBounds: Rect) -> Double { expansion(params) }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        try render(input, params: params, sourceBounds: context.layerRect, in: context)
    }

    func render(_ input: any MTLTexture, params: EffectValues, sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture {
        let edge = context.layerRect.width > 0 && context.layerRect.height > 0 ? context.effectBoundsUV(sourceBounds) : BlurKernel.fullBounds
        return try BlurKernel.apply(input, radius: context.texels(bounded("radius", params)), axis: choice("axis", in: params),
                                    repeatEdge: bool("repeatEdge", in: params), box: box, iterations: iterations(params),
                                    edge: edge, in: context)
    }
}

enum BlurKernel {
    static let fullBounds = SIMD4<Float>(0,0,1,1)
    struct Taps {
        var step: SIMD2<Float>
        var count: UInt32 = 1
        var repeatEdge: UInt32
        var edge: SIMD4<Float>
        var weights: InlineArray<17, SIMD2<Float>> = .init(repeating: .zero)
    }

    static let fragments = ["phasma_fx_blur_separable", "phasma_fx_blur_reduce", "phasma_fx_blur_reconstruct", "phasma_fx_blur_mix"]

    static func expansion(radius: Double, box: Bool = false, iterations: Int = 1) -> Double {
        guard radius > 0 else { return 0 }
        let limit = box ? 24.0 : 6.0
        let radiusInLayerPixels = radius * (box ? Double(iterations) : 3)
        guard radius > limit else { return ceil(radiusInLayerPixels) }
        // A dyadic level can approach twice the desired step. Include reduction and
        // reconstruction footprints, coarse tap rounding, and up to four layer pixels per
        // preview texel at quarter resolution.
        let coarseStep = max(4,2*radius/limit)
        return ceil(radiusInLayerPixels + (Double(iterations)+2)*coarseStep)
    }
    static func pipeline(_ fragment: String, _ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: fragment, source: shader)
    }

    /// Kinema's paired bilinear taps, with radius expressed as sigma for Gaussian and half-width
    /// for box. Large kernels reduce only the axes in use, then reconstruct at the input size.
    static func apply(_ input: any MTLTexture, radius: Float, axis: Int = 0,
                      repeatEdge: Bool = false, box: Bool = false, iterations: Int = 1,
                      edge: SIMD4<Float> = fullBounds, in context: EffectContext, countPass: () -> Void = {}) throws -> any MTLTexture {
        guard radius > 0 else { return input }
        let horizontal = axis != 2, vertical = axis != 1
        var image = input
        var factorX: Float = 1, factorY: Float = 1
        let limit: Float = box ? 24 : 6
        while radius / min(horizontal ? factorX : .infinity, vertical ? factorY : .infinity) > limit {
            let w = horizontal ? (image.width + 1) / 2 : image.width
            let h = vertical ? (image.height + 1) / 2 : image.height
            if w == image.width && h == image.height { break }
            let delta = SIMD2(w < image.width ? 0.5 / Float(image.width) : 0,
                              h < image.height ? 0.5 / Float(image.height) : 0)
            countPass()
            image = try context.run(pipeline("phasma_fx_blur_reduce", context.device), inputs: [image],
                                    uniforms: Reduction(edge: repeatEdge ? edge : fullBounds, delta: delta), width: w, height: h)
            factorX = Float(input.width) / Float(w)
            factorY = Float(input.height) / Float(h)
        }

        let blur = try pipeline("phasma_fx_blur_separable", context.device)
        let width = image.width, height = image.height
        let xTaps = taps(radius / factorX, step: SIMD2(1 / Float(width), 0), box: box, repeatEdge: repeatEdge, edge: edge)
        let yTaps = taps(radius / factorY, step: SIMD2(0, 1 / Float(height)), box: box, repeatEdge: repeatEdge, edge: edge)
        // Ping-pong between two textures for repeated box passes.
        let first = try context.makeTexture(width: width, height: height)
        let second = horizontal && vertical || iterations > 1 ? try context.makeTexture(width: width, height: height) : nil
        for _ in 0..<iterations {
            if horizontal {
                let target = image === first ? second ?? first : first
                countPass()
                try context.draw(blur, inputs: [image], uniforms: xTaps, into: target)
                image = target
            }
            if vertical {
                let target = image === first ? second ?? first : first
                countPass()
                try context.draw(blur, inputs: [image], uniforms: yTaps, into: target)
                image = target
            }
        }
        if repeatEdge && edge != fullBounds {
            countPass()
            return try context.run(pipeline("phasma_fx_blur_reconstruct",context.device), inputs: [image],
                                   uniforms: edge, width: input.width, height: input.height)
        }
        if width == input.width && height == input.height { return image }
        countPass()
        let upsample = try context.device.pipeline(fragment: "phasma_copy_fragment", source: "")
        return try context.run(upsample, inputs: [image], width: input.width, height: input.height)
    }

    private struct Reduction {
        var edge: SIMD4<Float>
        var delta: SIMD2<Float>
    }

    static func taps(_ radius: Float, step: SIMD2<Float>, box: Bool, repeatEdge: Bool, edge: SIMD4<Float>) -> Taps {
        let extent = max(1, Int(ceil(min(32, box ? radius : 3 * radius))))
        func weight(_ offset: Int) -> Float {
            if box { return min(max(radius + 0.5 - Float(offset), 0), 1) }
            let x = Float(offset) / max(radius, 0.001)
            return exp(-0.5 * x * x)
        }
        var norm = weight(0)
        for i in 1...extent { norm += 2 * weight(i) }
        var result = Taps(step: step, count: UInt32(1 + (extent + 1) / 2), repeatEdge: repeatEdge ? 1 : 0, edge: edge)
        result.weights[0] = SIMD2(0, weight(0) / norm)
        for pair in 1..<Int(result.count) {
            let offset = pair * 2 - 1
            let a = weight(offset), b = offset < extent ? weight(offset + 1) : 0
            result.weights[pair] = SIMD2(Float(offset) + b / max(a + b, 1e-20), (a + b) / norm)
        }
        return result
    }

    private static let shader = """
    constexpr sampler blur_zero(address::clamp_to_zero, filter::linear);
    struct BlurTaps { float2 step; uint count, repeatEdge; float4 edge; float2 weights[17]; };
    static inline float2 blur_edge(float2 p, float4 edge, float2 size) {
        float2 inset=min(0.5/size,0.5*(edge.zw-edge.xy));
        return clamp(p,edge.xy+inset,edge.zw-inset);
    }
    fragment float4 phasma_fx_blur_separable(PhasmaVertex in [[stage_in]], texture2d<half> src [[texture(0)]],
        sampler s [[sampler(0)]], constant BlurTaps &u [[buffer(0)]]) {
        float2 size=float2(src.get_width(),src.get_height());
        float2 p=u.repeatEdge ? blur_edge(in.uv,u.edge,size) : in.uv;
        float4 sum = float4(src.sample(s,p)) * u.weights[0].y;
        for (uint i = 1; i < u.count; ++i) {
            float2 d = u.weights[i].x*u.step;
            half4 a = u.repeatEdge ? src.sample(s,blur_edge(in.uv-d,u.edge,size)) : src.sample(blur_zero,in.uv-d);
            half4 b = u.repeatEdge ? src.sample(s,blur_edge(in.uv+d,u.edge,size)) : src.sample(blur_zero,in.uv+d);
            sum += (float4(a)+float4(b))*u.weights[i].y;
        }
        return sum;
    }
    struct BlurReduction { float4 edge; float2 delta; };
    fragment float4 phasma_fx_blur_reduce(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        sampler s [[sampler(0)]], constant BlurReduction &u [[buffer(0)]]) {
        float2 d=u.delta, size=float2(src.get_width(),src.get_height());
        return 0.25*(src.sample(s,blur_edge(in.uv-d,u.edge,size)) + src.sample(s,blur_edge(in.uv+d,u.edge,size))
            + src.sample(s,blur_edge(in.uv+float2(d.x,-d.y),u.edge,size)) + src.sample(s,blur_edge(in.uv+float2(-d.x,d.y),u.edge,size)));
    }
    fragment float4 phasma_fx_blur_reconstruct(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        sampler s [[sampler(0)]], constant float4 &edge [[buffer(0)]]) {
        return all(in.uv>=edge.xy) && all(in.uv<=edge.zw) ? src.sample(s,in.uv) : float4(0.0);
    }
    fragment float4 phasma_fx_blur_mix(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        texture2d<float> blurred [[texture(1)]], sampler s [[sampler(0)]], constant float2 &u [[buffer(0)]]) {
        float4 base = phasma_unpremultiply(src.sample(s,in.uv));
        float4 low = phasma_unpremultiply(blurred.sample(s,in.uv));
        float3 detail = base.rgb-low.rgb;
        float peak = max(abs(detail.r),max(abs(detail.g),abs(detail.b)));
        base.rgb += detail*u.x*step(u.y,peak);
        return phasma_premultiply(base);
    }
    """
}

struct UnsharpMaskEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "blur.unsharpMask", name: "Unsharp Mask", category: blurCategory, parameters: [
        .pct("amount", "Amount", 50, 0...500), .px("radius", "Radius", 2, 0...200, slider: 0...40),
        .pct("threshold", "Threshold", 0),
    ])
    func isIdentity(_ params: EffectValues) -> Bool { bounded("amount", params) == 0 || bounded("radius", params) == 0 }
    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let blurred = try BlurKernel.apply(input, radius: context.texels(bounded("radius", params)), repeatEdge: true, in: context)
        return try context.run(BlurKernel.pipeline("phasma_fx_blur_mix", context.device), inputs: [input, blurred],
                               uniforms: SIMD2(Float(bounded("amount", params) / 100), Float(bounded("threshold", params) / 100)))
    }
}

enum BlurEffects {
    static let fragments: [FragmentEffect] = [
        .init("blur.vector", "Vector Blur", blurCategory, [
            .px("radius", "Length", 12, 0...256), .pct("strength", "Vector Sensitivity", 50, 0...200),
            .mode("field", "Vector Field", ["Follow Edges", "Across Edges", "Red and Green"]),
        ], identity: { $0.bounded("radius", $1) == 0 || $0.bounded("strength", $1) == 0 },
           expansion: { ceil($0.bounded("radius", $1)) + 1 }, body: """
            float2 stepUV = 1.0 / dimensions;
            float2 d = 0.0;
            if (p_field == 2) {
                d = 2.0 * phasma_unpremultiply(original).rg - 1.0;
            } else {
                float x = phasma_luma(src.sample(s, uv + float2(stepUV.x, 0)).rgb) -
                          phasma_luma(src.sample(s, uv - float2(stepUV.x, 0)).rgb);
                float y = phasma_luma(src.sample(s, uv + float2(0, stepUV.y)).rgb) -
                          phasma_luma(src.sample(s, uv - float2(0, stepUV.y)).rgb);
                d = p_field == 0 ? float2(-y, x) : float2(x, y);
            }
            d *= p_strength / max(1.0, length(d) * p_strength);
            float reach = length(d) * p_radius / pixel;
            if (reach > 0.01) {
                int n = clamp(int(ceil(reach)), 2, 24);
                float4 sum = original;
                for (int i = 1; i <= n; ++i) {
                    float2 offset = d * (p_radius * float(i) / float(n)) / span;
                    sum += src.sample(fx_zero, uv + offset) + src.sample(fx_zero, uv - offset);
                }
                result = sum / float(2 * n + 1);
            }
            """),
        .init("blur.directional", "Directional Blur", blurCategory,
              [.px("length", "Blur Length", 0, 0...512, slider: 0...100), .angle("direction", "Direction"),
               .flag("repeatEdge", "Repeat Edge Pixels", false)],
              identity: { $0.bounded("length", $1) == 0 }, expansion: { $0.bool("repeatEdge",in:$1) ? 0 : ceil($0.bounded("length",$1)/2)+1 }, body: """
              float2 delta = float2(sin(p_direction),-cos(p_direction))*p_length/span;
              int count = clamp(int(ceil(p_length/pixel)), 2, 64);
              result = float4(0);
              for (int i=0; i<count; ++i) {
                  float2 q = uv + delta*((float(i)+0.5)/float(count)-0.5);
                  result += p_repeatEdge ? src.sample(s,fx_edge(q,u.bounds,dimensions)) : src.sample(fx_zero,q);
              }
              result /= float(count);
              if (p_repeatEdge && !fx_inside(uv,u.bounds)) result = float4(0);
              """),
        .init("blur.radial", "Radial Blur", blurCategory,
              [.pct("amount", "Amount", 0), .point("center", "Center", 320, 240),
               .mode("type", "Type", ["Spin", "Zoom"])],
              identity: { $0.bounded("amount", $1) == 0 }, boundsExpansion: { e,p,bounds in
                let center = e.vec2("center",in:p)
                let dx = max(abs(center.x-bounds.x),abs(center.x-bounds.x-bounds.width))
                let dy = max(abs(center.y-bounds.y),abs(center.y-bounds.y-bounds.height))
                let half = e.bounded("amount",p)/200
                let relative = e.choice("type",in:p) == 0 ? 2*sin(half/2) : 1/(1-half)-1
                return ceil(hypot(dx,dy)*relative)+2
              }, body: """
              float2 d = (uv-p_center)*span;
              int count = clamp(int(ceil(length(d)*p_amount/pixel)), 2, 40);
              result = float4(0);
              for (int i=0; i<count; ++i) {
                  float t = (float(i)+0.5)/float(count)-0.5;
                  float2 q = p_type == 0 ? fx_rotate(d,t*p_amount) : d*(1.0+t*p_amount);
                  result += src.sample(fx_zero,p_center+q/span);
              }
              result /= float(count);
              """),
        .init("blur.sharpen", "Sharpen", blurCategory,
              [.pct("amount", "Sharpen Amount", 0, 0...500), .px("radius", "Radius", 1, 0...12)],
              identity: { $0.bounded("amount", $1) == 0 || $0.bounded("radius", $1) == 0 }, body: """
              float2 d = p_radius/span;
              float4 low = 0.25*(src.sample(s,uv+float2(d.x,0)) + src.sample(s,uv-float2(d.x,0))
                               + src.sample(s,uv+float2(0,d.y)) + src.sample(s,uv-float2(0,d.y)));
              float3 detail = phasma_unpremultiply(original).rgb - phasma_unpremultiply(low).rgb;
              result.rgb += p_amount*detail*original.a;
              """),
        .init("blur.bilateral", "Bilateral Blur", blurCategory,
              [.px("radius", "Radius", 5, 0...40), .pct("threshold", "Color Sigma", 15, 1...100)],
              identity: { $0.bounded("radius", $1) == 0 }, expansion: { ceil($0.bounded("radius", $1)) }, body: """
              // Tomasi and Manduchi (ICCV 1998), spatial and range Gaussian weights.
              float3 center = phasma_unpremultiply(original).rgb;
              float4 total = float4(0);
              float weights = 0;
              for (int y=-2; y<=2; ++y) for (int x=-2; x<=2; ++x) {
                  float2 d = float2(x,y)*0.5;
                  if (dot(d,d) > 1.0) continue;
                  float4 v = src.sample(fx_zero,uv+d*p_radius/span);
                  float3 diff = phasma_unpremultiply(v).rgb-center;
                  float w = exp(-2.0*dot(d,d)-0.5*dot(diff,diff)/(p_threshold*p_threshold));
                  total += w*v; weights += w;
              }
              result = total/weights;
              """),
    ]
}

struct CameraLensBlurEffect: LayerBoundsEffect {
    var prefersLinearInput: Bool { true }
    let descriptor = EffectDescriptor(id:"blur.cameraLens",name:"Camera Lens Blur",category:blurCategory,parameters:[
        .px("radius","Blur Radius",0,0...128,slider:0...40),
        .fx("blades","Iris Blades",6,3...12), .angle("rotation","Iris Rotation"), .pct("roundness","Iris Roundness",20),
        .pct("gain","Highlight Gain",0,0...400), .pct("threshold","Highlight Threshold",80),
        .flag("repeatEdge","Repeat Edge Pixels",false),
    ])

    private struct Iris {
        var edge: SIMD4<Float>
        var highlights: SIMD2<Float>
        var count: UInt32
        var repeatEdge: UInt32
        var taps: InlineArray<48, SIMD2<Float>> = .init(repeating:.zero)
    }

    func isIdentity(_ params: EffectValues) -> Bool { bounded("radius",params) == 0 }

    func expansion(_ params: EffectValues) -> Double {
        if isIdentity(params) || bool("repeatEdge",in:params) { return 0 }
        return ceil(bounded("radius",params))+1
    }

    func expansion(_ params: EffectValues, sourceBounds: Rect) -> Double { expansion(params) }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        try render(input,params:params,sourceBounds:context.layerRect,in:context)
    }

    func render(_ input: any MTLTexture, params: EffectValues, sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let radius = context.texels(bounded("radius",params))
        let count = min(48,max(8,Int(ceil(radius*radius*2))))
        let edge = context.layerRect.width > 0 && context.layerRect.height > 0 ? context.effectBoundsUV(sourceBounds) : BlurKernel.fullBounds
        var iris = Iris(edge:edge, highlights:SIMD2(Float(bounded("gain",params)/100),(context.usesLinearInput ? WorkingColor.light(Float(bounded("threshold",params)/100)) : Float(bounded("threshold",params)/100))),
                        count:UInt32(count),repeatEdge:bool("repeatEdge",in:params) ? 1 : 0)
        let sector = 2 * .pi / bounded("blades",params).rounded()
        let apothem = cos(sector*0.5)
        let rotation = bounded("rotation",params) * .pi/180
        let roundness = bounded("roundness",params)/100
        let grid = SIMD2(Float(input.width),Float(input.height))
        // Equal-area spiral over the polygonal pupil. Compute trigonometry once per frame,
        // leaving each GPU thread with fixed offsets, samples and sums.
        for i in 0..<count {
            let a = Double(i)*2.399963229728653
            let phase = a/sector - floor(a/sector)
            let edge = apothem/cos((phase-0.5)*sector)
            let r = Float(sqrt((Double(i)+0.5)/Double(count))*(edge+(1-edge)*roundness))*radius
            iris.taps[i] = SIMD2(Float(cos(a+rotation)),Float(sin(a+rotation)))*r/grid
        }
        return try context.run(Self.pipeline(context.device),inputs:[input],uniforms:iris)
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment:"phasma_fx_lens_iris",source:"""
        constexpr sampler lens_zero(address::clamp_to_zero,filter::linear);
        struct LensIris { float4 edge; float2 highlights; uint count, repeatEdge; float2 taps[48]; };
        fragment float4 phasma_fx_lens_iris(PhasmaVertex in [[stage_in]],texture2d<half> src [[texture(0)]],
            sampler s [[sampler(0)]],constant LensIris &u [[buffer(0)]]) {
            float2 p = in.uv;
            bool repeat = u.repeatEdge != 0;
            if (repeat && (any(p<u.edge.xy) || any(p>u.edge.zw))) return float4(0);
            float2 inset = min(0.5/float2(src.get_width(),src.get_height()),(u.edge.zw-u.edge.xy)*0.5);
            float4 sum = float4(0);
            if (u.highlights.x == 0 && !repeat) {
                for (uint i=0; i<u.count; ++i) sum += float4(src.sample(lens_zero,p+u.taps[i]));
            } else {
                for (uint i=0; i<u.count; ++i) {
                    float2 q = p+u.taps[i];
                    float4 c = repeat ? float4(src.sample(s,clamp(q,u.edge.xy+inset,u.edge.zw-inset)))
                                      : float4(src.sample(lens_zero,q));
                    float y = phasma_luma(phasma_unpremultiply(c).rgb);
                    sum += float4(c.rgb*(1.0+u.highlights.x*max(0.0,y-u.highlights.y)),c.a);
                }
            }
            return sum/float(u.count);
        }
        """)
    }
}
