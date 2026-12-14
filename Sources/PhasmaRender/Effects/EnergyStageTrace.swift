import Foundation
import Metal
import PhasmaCore

// Sample one warmed frame only. Counter sampling can alter GPU overlap, so ordinary
// performance runs are separate and leave this trace disabled.
final class EnergyStageTrace {
    private static let enabled = ProcessInfo.processInfo.environment["PHASMA_ENERGY_STAGES"] != nil
    private let samples: any MTLCounterSampleBuffer
    private var passes: [Pass] = []

    private struct Pass: Sendable {
        var name: String
        var raster: PixelSize
    }

    // Metal has finished writing the sample buffer before the completion callback reads it.
    private struct Readback: @unchecked Sendable {
        let samples: any MTLCounterSampleBuffer
    }

    init?(_ context: EffectContext) {
        guard Self.enabled, context.time == MediaTime(seconds: 0.4),
              context.device.device.supportsCounterSampling(.atStageBoundary),
              let set = context.device.device.counterSets?.first(where: { $0.name == "timestamp" }) else { return nil }
        let desc = MTLCounterSampleBufferDescriptor()
        desc.counterSet = set
        desc.sampleCount = 256
        desc.storageMode = .shared
        guard let buffer = try? context.device.device.makeCounterSampleBuffer(descriptor: desc) else { return nil }
        samples = buffer
    }

    func encoder(in context: EffectContext, name: String, target: any MTLTexture,
                 size: PixelSize, load: MTLLoadAction) throws -> any MTLRenderCommandEncoder {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        pass.renderTargetWidth = size.width
        pass.renderTargetHeight = size.height
        let i = passes.count * 4
        pass.sampleBufferAttachments[0].sampleBuffer = samples
        pass.sampleBufferAttachments[0].startOfVertexSampleIndex = i
        pass.sampleBufferAttachments[0].endOfVertexSampleIndex = i + 1
        pass.sampleBufferAttachments[0].startOfFragmentSampleIndex = i + 2
        pass.sampleBufferAttachments[0].endOfFragmentSampleIndex = i + 3
        passes.append(Pass(name: name, raster: size))
        guard let encoder = context.commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw PhasmaError("Couldn't start the Energy stage trace.")
        }
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(size.width), height: Double(size.height), znear: 0, zfar: 1))
        return encoder
    }

    func report(on buffer: any MTLCommandBuffer) {
        let passes = self.passes
        let readback = Readback(samples: samples)
        buffer.addCompletedHandler { _ in
            guard let data = try? readback.samples.resolveCounterRange(0..<(passes.count * 4)) else { return }
            let values = data.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) }
            guard values.count >= passes.count * 4 else { return }
            let rows = passes.enumerated().map { index, pass in
                let clocks = values[index * 4..<(index * 4 + 4)].filter { $0 > 0 && $0 < UInt64.max }
                let raster = "  \(pass.name) \(pass.raster.width)x\(pass.raster.height)"
                guard let lo = clocks.min(), let hi = clocks.max(), clocks.count >= 2 else {
                    return raster + " unavailable"
                }
                return raster + String(format: " %.3f ms", Double(hi - lo) / 1e6)
            }
            print("Energy GPU stages\n" + rows.joined(separator: "\n"))
        }
    }
}
