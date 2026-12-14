import Foundation
import Metal
import PhasmaCore
import PrismColorCore
import PrismColorMetal

struct CurvesEffect: LayerEffect {
    private static let linear = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    private static let ids = ["rgb", "red", "green", "blue"]
    let descriptor = EffectDescriptor(id: "color.curves", name: "Curves", category: "Color Correction",
        parameters: zip(Self.ids, ["RGB", "Red", "Green", "Blue"]).map { id, name in
            PropertySpec(id: id, name: name, kind: .curve, defaultValue: .curve(Self.linear))
        })
    private struct Table { var values: InlineArray<128, SIMD4<Float>> = .init(repeating: .zero) }

    func isIdentity(_ params: EffectValues) -> Bool {
        Self.ids.allSatisfy { params[$0]?.curve.map { $0 == Self.linear || $0.isEmpty } ?? true }
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        var table = Table()
        for (channel, id) in Self.ids.enumerated() {
            guard let data = params[id]?.curve, !data.isEmpty, data != Self.linear else { continue }
            let points = data.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
            var knots: [CurvePoint] = []
            for point in points where (0...1).contains(point.x) {
                if knots.last?.x == point.x { knots.removeLast() }
                knots.append(point)
            }
            guard knots.count >= 2 else { continue }
            // Older files can have more handles than Prism accepts. Sample the render copy only.
            let limit = GradingCurveLimits.maximumControlPoints
            if knots.count > limit {
                knots = (0..<limit).map { knots[$0 * (knots.count - 1) / (limit - 1)] }
            }
            let spline: MonotoneSpline
            do { spline = try MonotoneSpline(points: knots.map { SIMD2($0.x, $0.y) }) }
            catch { throw PhasmaError("The color curve has invalid control points.") }
            for i in 0..<table.values.count {
                let x = Double(i) / Double(table.values.count - 1)
                table.values[i][channel] = Float(spline.evaluate(x) - x)
            }
        }
        return try context.run(Self.pipeline(context.device), inputs: [input], uniforms: table)
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_fx_curves", source: """
        static float curve_sample(float value, int channel, constant float4 *lut) {
            float x = saturate(value)*127.0;
            int i = min(126,int(x));
            return value + mix(lut[i][channel],lut[i+1][channel],x-float(i));
        }
        fragment float4 phasma_fx_curves(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
            sampler s [[sampler(0)]], constant float4 *lut [[buffer(0)]]) {
            float4 c = phasma_unpremultiply(src.sample(s,in.uv));
            c.r = curve_sample(curve_sample(c.r,0,lut),1,lut);
            c.g = curve_sample(curve_sample(c.g,0,lut),2,lut);
            c.b = curve_sample(curve_sample(c.b,0,lut),3,lut);
            return phasma_premultiply(c);
        }
        """)
    }
}

/// Helpers for importing a portable Apply Color LUT parameter into a project.
public enum EffectColorLUT {
    /// Reads and validates a .cube file. Save the returned value to parameter “cube” of
    /// “color.applyLUT” on the importing thread. The render path reads the saved payload in memory.
    public static func importCube(from url: URL) throws -> PropertyValue {
        guard let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= CubeTable.maximumBytes else {
            throw PhasmaError("The color LUT exceeds 16 MB.")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        _ = try CubeTable(text)
        return .string(text)
    }
}

/// Stored documents keep the original text. Prism owns parsing, domains and interpolation.
struct CubeTable {
    static let maximumBytes = 16 << 20
    let program: MetalProgram

    init(_ text: String) throws {
        guard text.utf8.count <= Self.maximumBytes else { throw PhasmaError("The color LUT exceeds 16 MB.") }
        do {
            let cube = try CubeLUT(text: text)
            program = try MetalProgram(cube.transformPlan(interpolation: .tetrahedral))
        } catch let error as CubeLUT.ParseError {
            throw PhasmaError("Line \(error.line) of the color LUT is invalid.")
        } catch {
            throw PhasmaError("The color LUT could not be applied.")
        }
    }
}

struct ApplyLUTEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "color.applyLUT", name: "Apply Color LUT", category: "Color Correction", parameters: [
        .init(id: "cube", name: "Color LUT (.cube)", kind: .string, defaultValue: .string("")),
        .pct("intensity", "Intensity"),
    ])

    private final class Entry {
        let tables: MetalTables
        let pipeline: any MTLRenderPipelineState

        init(data: CubeTable, device: RenderDevice) throws {
            tables = try MetalTables(data.program, device: device.device)
            pipeline = try ApplyLUTEffect.pipeline(device, program: data.program)
        }
    }

    // Only read-only textures leave the cache. NSCache synchronizes access and evicts under pressure.
    private final class Tables: @unchecked Sendable {
        let cache = NSCache<NSString,Entry>()
        init() { cache.totalCostLimit = Int(min(64 << 20, ProcessInfo.processInfo.physicalMemory / 256)); cache.countLimit = 12 }
        func value(_ text: String, _ device: RenderDevice) throws -> Entry {
            let key = text as NSString
            if let hit = cache.object(forKey: key) { return hit }
            let cube = try CubeTable(text)
            let entry = try Entry(data: cube,device: device)
            let bytes = entry.tables.coefficients.length + entry.tables.table.allocatedSize + text.utf8.count
            cache.setObject(entry, forKey: key, cost: bytes)
            return entry
        }
    }
    private static let tables = Tables()

    func isIdentity(_ params: EffectValues) -> Bool {
        (params["cube"]?.string ?? "").isEmpty || bounded("intensity",params) == 0
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        guard !isIdentity(params), let text = params["cube"]?.string else { return input }
        let lut = try Self.tables.value(text,context.device)
        let target = try context.makeTexture(width: input.width, height: input.height)
        let encoder = try context.renderPass(into: target)
        encoder.setRenderPipelineState(lut.pipeline)
        encoder.setFragmentTexture(input, index: 0)
        encoder.setFragmentTexture(lut.tables.table, index: 1)
        encoder.setFragmentBuffer(lut.tables.coefficients, offset: 0, index: 0)
        encoder.uniforms(Float(bounded("intensity", params) / 100), index: 1)
        encoder.fullscreen()
        encoder.endEncoding()
        return target
    }

    static func pipeline(_ device: RenderDevice, program: MetalProgram? = nil) throws -> any MTLRenderPipelineState {
        let program = try program ?? CubeTable("LUT_1D_SIZE 2\n0 0 0\n1 1 1").program
        let source = MetalProgram.helperSource + program.function(named: "applyCube") + """
        fragment float4 phasma_fx_color_lut(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
            texture3d<float> lut [[texture(1)]], device const float *data [[buffer(0)]],
            constant float &amount [[buffer(1)]]) {
            float4 c = phasma_unpremultiply(src.read(uint2(in.position.xy)));
            float3 mapped = applyCube(float4(c.rgb, 0), lut, data).rgb;
            c.rgb = mix(c.rgb, mapped, amount);
            return phasma_premultiply(c);
        }
        """
        return try device.pipeline(fragment: "phasma_fx_color_lut", source: source)
    }
}
