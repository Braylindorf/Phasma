// OWNER: Timeline workstream. The timeline canvases' Metal shaders, compiled once at first use (Metal source
// in a Swift string, like every Phasma shader). Adapted from Kinema's timeline shaders. Two instanced
// pipelines draw a whole frame:
//   shapes  — rounded rects (rows, bars, fields, outlines), capsule segments (curves, lines, handles),
//             half-plane wedges, diamonds (linear keys), hourglasses (Bézier keys) and hatched rects
//             (the slip region, unverified cache), anti-aliased by signed distance;
//   sprites — textured quads from the label atlas (an alpha mask, tinted): text and SF Symbols.
// Every instance carries a clip rectangle (device pixels), which also draws the two halves of a key whose
// sides differ.
import simd

/// Swift mirrors of the shader structs. Field order and sizes match the Metal declarations exactly (a
/// test checks the strides).
struct TimelineUniforms {
    var size: SIMD2<Float>
    var pad: SIMD2<Float> = .zero
}

struct ShapeInstance {
    /// Bounding box x0 y0 x1 y1 in device pixels.
    var rect: SIMD4<Float>
    /// Premultiplied colours.
    var fill: SIMD4<Float>
    var stroke: SIMD4<Float>
    var clip: SIMD4<Float>
    /// Segment / wedge endpoints (x0 y0 x1 y1); for hatching, `line.x` is the stripe period.
    var line: SIMD4<Float> = .zero
    var radius: Float = 0
    var strokeWidth: Float = 0
    var kind: Int32 = 0
    var halfWidth: Float = 0

    enum Kind: Int32 {
        case roundedRect = 0, segment = 1, wedge = 2, diamond = 3, hourglass = 4, hatched = 5
    }
}

struct SpriteInstance {
    var rect: SIMD4<Float>
    /// Texture coordinates u0 v0 u1 v1.
    var uv: SIMD4<Float>
    /// Premultiplied tint.
    var color: SIMD4<Float>
    var clip: SIMD4<Float>
}

enum TimelineShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms { float2 size; float2 pad; };

    struct Shape {
        float4 rect; float4 fill; float4 stroke; float4 clip; float4 line;
        float radius; float strokeWidth; int kind; float halfWidth;
    };
    struct Sprite { float4 rect; float4 uv; float4 color; float4 clip; };

    struct ShapeOut { float4 position [[position]]; float2 pixel; uint instance [[flat]]; };
    struct SpriteOut { float4 position [[position]]; float2 uv; uint instance [[flat]]; };

    static float2 corner(float4 rect, uint vid, float grow) {
        float2 a = rect.xy - grow; float2 b = rect.zw + grow;
        return float2((vid & 1) ? b.x : a.x, (vid & 2) ? b.y : a.y);
    }
    static float4 ndc(float2 pixel, constant Uniforms& u) {
        return float4(pixel.x / u.size.x * 2.0 - 1.0, 1.0 - pixel.y / u.size.y * 2.0, 0, 1);
    }
    static bool outside(float2 p, float4 clip) {
        return p.x < clip.x || p.y < clip.y || p.x >= clip.z || p.y >= clip.w;
    }
    static float4 fillAndStroke(float d, float strokeWidth, float4 fill, float4 stroke) {
        float total = clamp(0.5 - d, 0.0, 1.0);
        float inner = strokeWidth > 0 ? clamp(0.5 - (d + strokeWidth), 0.0, 1.0) : total;
        return fill * inner + stroke * (total - inner);
    }

    vertex ShapeOut timeline_shape_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                          const device Shape* shapes [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
        Shape s = shapes[iid];
        float2 p = corner(s.rect, vid, 1.0 + s.halfWidth);
        ShapeOut out; out.position = ndc(p, u); out.pixel = p; out.instance = iid; return out;
    }

    fragment float4 timeline_shape_fragment(ShapeOut in [[stage_in]], const device Shape* shapes [[buffer(0)]]) {
        Shape s = shapes[in.instance];
        float2 p = in.pixel;
        if (outside(p, s.clip)) discard_fragment();
        if (s.kind == 1) {
            float2 a = s.line.xy; float2 b = s.line.zw; float2 pa = p - a; float2 ba = b - a;
            float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
            float d = length(pa - ba * h) - s.halfWidth;
            return s.fill * clamp(0.5 - d, 0.0, 1.0);
        }
        float2 c = (s.rect.xy + s.rect.zw) * 0.5;
        float2 half_ = (s.rect.zw - s.rect.xy) * 0.5;
        if (s.kind == 3) {
            float2 q = abs(p - c);
            float d = (q.x + q.y - half_.x) * 0.70710678;
            return fillAndStroke(d, s.strokeWidth, s.fill, s.stroke);
        }
        if (s.kind == 4) {
            // Hourglass: two triangles meeting at a narrow waist (`radius` wide), |x| <= |y| + waist.
            float2 q = abs(p - c);
            float side = (q.x - q.y - s.radius) * 0.70710678;
            float d = max(side, max(q.y - half_.y, q.x - half_.x));
            return fillAndStroke(d, s.strokeWidth, s.fill, s.stroke);
        }
        float2 q = abs(p - c) - (half_ - s.radius);
        float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - s.radius;
        if (s.kind == 2) {
            float total = clamp(0.5 - d, 0.0, 1.0);
            float2 a = s.line.xy; float2 b = s.line.zw;
            float side = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / max(length(b - a), 1e-4);
            return s.fill * total * clamp(0.5 - side, 0.0, 1.0);
        }
        if (s.kind == 5) {
            float total = clamp(0.5 - d, 0.0, 1.0);
            float period = max(s.line.x, 2.0);
            float phase = fract((p.x + p.y) / period);
            float stripe = clamp((abs(phase - 0.5) - 0.25) * period + 0.5, 0.0, 1.0);
            return (s.fill * (1.0 - stripe) + s.stroke * stripe) * total;
        }
        return fillAndStroke(d, s.strokeWidth, s.fill, s.stroke);
    }

    vertex SpriteOut timeline_sprite_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                            const device Sprite* sprites [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
        Sprite s = sprites[iid];
        float2 p = corner(s.rect, vid, 0.0);
        SpriteOut out; out.position = ndc(p, u);
        out.uv = float2((vid & 1) ? s.uv.z : s.uv.x, (vid & 2) ? s.uv.w : s.uv.y);
        out.instance = iid; return out;
    }

    fragment float4 timeline_label_fragment(SpriteOut in [[stage_in]], const device Sprite* sprites [[buffer(0)]],
                                            texture2d<float> atlas [[texture(0)]]) {
        Sprite s = sprites[in.instance];
        if (outside(in.position.xy, s.clip)) discard_fragment();
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        return s.color * atlas.sample(nearest, in.uv).r;
    }
    """
}
