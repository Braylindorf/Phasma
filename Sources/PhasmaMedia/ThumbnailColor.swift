import PrismColorVideo
import CoreGraphics
import CoreVideo
import PhasmaCore

extension ColorInfo {
    /// Describes the decoded code values to Core Image without mutating shared pixel buffers.
    var thumbnailColorSpace: CGColorSpace? {
        let signal = prismSignal
        guard let primaries = try? VideoColorBridge.attachmentValue(for: signal.primaries),
              let transfer = try? VideoColorBridge.attachmentValue(for: signal.transfer),
              let matrix = try? VideoColorBridge.attachmentValue(for: signal.matrix) else { return nil }
        return CVImageBufferCreateColorSpaceFromAttachments([
            kCVImageBufferColorPrimariesKey: primaries,
            kCVImageBufferTransferFunctionKey: transfer,
            kCVImageBufferYCbCrMatrixKey: matrix
        ] as CFDictionary)?.takeRetainedValue()
    }
}
