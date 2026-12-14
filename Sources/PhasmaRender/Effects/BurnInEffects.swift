import CoreGraphics
import CoreText
import Foundation
import Metal
import PhasmaCore

struct BurnInEffect: LayerEffect {
    static let all = [Self(timecode: true), Self(timecode: false)]
    let descriptor: EffectDescriptor
    let timecode: Bool

    private init(timecode: Bool) {
        self.timecode = timecode
        var specs: [PropertySpec] = [
            .point("position", "Position", 40, 150), .px("size", "Font Size", 28, 0...256, slider: 0...96),
            .color("color", "Color", default: .white), .pct("opacity", "Opacity"),
            .color("box", "Background Color", default: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.65)),
            .px("padding", "Background Padding", 4, 0...32),
        ]
        if timecode {
            specs += [.mode("format", "Display Format", ["Timecode", "Frame Number"]),
                      .fx("offset", "Start Frame", 0, -1_000_000...1_000_000, .frames, slider: -300...300)]
        } else {
            specs += [.fx("value","Value",42.5,-1e12...1e12,slider:-100...100),
                      .fx("decimals","Decimal Places",2,0...8),
                      .init(id:"prefix",name:"Prefix",kind:.string,defaultValue:.string(""))]
        }
        descriptor = .init(id: timecode ? "text.timecode" : "text.numbers", name: timecode ? "Timecode" : "Numbers",
                           category: "Text", parameters: specs, usesTime: timecode)
    }

    func isIdentity(_ params: EffectValues) -> Bool {
        bounded("opacity",params) == 0 || bounded("size",params) == 0
            || (color("color",in:params).alpha == 0 && color("box",in:params).alpha == 0)
    }

    private func content(_ params: EffectValues, _ context: EffectContext) -> String {
        if timecode {
            let frame = context.frameRate.frameIndex(at: context.layerTime) + Int(bounded("offset",params).rounded())
            return choice("format",in:params) == 0 ? Timecode.string(forFrame: frame,rate:context.frameRate) : String(frame)
        }
        let precision = Int(bounded("decimals",params).rounded())
        let format = String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), precision, bounded("value",params))
        return String((params["prefix"]?.string ?? "").prefix(40)) + format
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let font = max(1,context.texels(bounded("size",params)))
        let padding = max(0,context.texels(bounded("padding",params)))
        let label = try Self.labels.texture(for: content(params,context), font: font, padding: padding, device: context.device)
        let size = SIMD2(Float(input.width),Float(input.height))
        let extent = SIMD2(Float(label.width),Float(label.height))/size
        let point = context.uv(for: vec2("position",in:params))
        let ink = color("color",in:params), background = color("box",in:params)
        let opacity = bounded("opacity",params)/100
        let u = Uniforms(rect: SIMD4(point.x,point.y,extent.x,extent.y),
                         ink: SIMD4(Float(ink.red),Float(ink.green),Float(ink.blue),Float(ink.alpha*opacity)),
                         background: SIMD4(Float(background.red),Float(background.green),Float(background.blue),Float(background.alpha*opacity)))
        return try context.run(Self.pipeline(context.device), inputs: [input,label], uniforms: u)
    }

    private struct Uniforms {
        var rect: SIMD4<Float>
        var ink: SIMD4<Float>
        var background: SIMD4<Float>
    }

    // As in Kinema's title burn-in, cache immutably by glyph content and raster size. Cache alpha
    // only so animating color, opacity or position reuses the same Core Text layout and texture.
    private final class Labels: @unchecked Sendable {
        private final class Entry {
            let texture: any MTLTexture
            init(_ texture: any MTLTexture) { self.texture = texture }
        }
        private let cache = NSCache<NSString,Entry>()
        init() {
            cache.totalCostLimit = 8 << 20
            cache.countLimit = 240
        }

        func texture(for text: String, font: Float, padding: Float, device: RenderDevice) throws -> any MTLTexture {
            let fontUnits = Int((font*16).rounded()), pad = Int(ceil(padding))
            let key = "\(fontUnits)/\(pad)/\(text)" as NSString
            if let hit = cache.object(forKey:key) { return hit.texture }
            let typeface = CTFontCreateWithName("Menlo" as CFString,CGFloat(fontUnits)/16,nil)
            let run = NSAttributedString(string: text,attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): typeface,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
            let line = CTLineCreateWithAttributedString(run)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let advance = CTLineGetTypographicBounds(line,&ascent,&descent,nil)
            let glyphs = CTLineGetBoundsWithOptions(line,[.useGlyphPathBounds])
            let left = min(0,glyphs.isNull ? 0 : glyphs.minX)
            let right = max(advance,glyphs.isNull ? 0 : glyphs.maxX)
            let top = max(ascent,glyphs.isNull ? 0 : glyphs.maxY)
            let bottom = max(descent,glyphs.isNull ? 0 : -glyphs.minY)
            let width = min(device.device.maxThreadsPerThreadgroup.width*16,max(1,Int(ceil(right-left))+2*pad))
            let height = max(1,Int(ceil(top+bottom))+2*pad)
            guard let bitmap = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                         space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue),
                  let data = bitmap.data else { throw PhasmaError("Couldn't allocate the text effect's glyph coverage.") }
            bitmap.setFillColor(gray:0,alpha:1)
            bitmap.fill(CGRect(x:0,y:0,width:width,height:height))
            bitmap.setFillColor(gray:1,alpha:1)
            bitmap.setShouldSmoothFonts(false)
            bitmap.textPosition = CGPoint(x:Double(pad)-left,y:Double(height-pad)-top)
            CTLineDraw(line,bitmap)

            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:width,height:height,mipmapped:false)
            desc.storageMode = .shared
            desc.usage = .shaderRead
            guard let texture = device.device.makeTexture(descriptor:desc) else { throw PhasmaError("Couldn't allocate the text effect.") }
            texture.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:data,bytesPerRow:bitmap.bytesPerRow)
            cache.setObject(Entry(texture),forKey:key,cost:width*height)
            return texture
        }
    }

    private static let labels = Labels()
    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment:"phasma_fx_burnIn",source:"""
        constexpr sampler burn_zero(address::clamp_to_zero, filter::linear);
        struct BurnIn { float4 rect,ink,background; };
        fragment float4 phasma_fx_burnIn(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
            texture2d<float> label [[texture(1)]], sampler s [[sampler(0)]], constant BurnIn &u [[buffer(0)]]) {
            float4 c = src.sample(s,in.uv);
            float2 q = (in.uv-u.rect.xy)/u.rect.zw;
            if (any(q<0.0) || any(q>=1.0)) return c;
            float4 box = phasma_premultiply(u.background);
            float4 ink = phasma_premultiply(u.ink)*label.sample(burn_zero,q).r;
            float4 over = ink+box*(1.0-ink.a);
            return over+c*(1.0-over.a);
        }
        """)
    }
}
