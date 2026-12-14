import CoreImage
import Foundation
import ImageIO
import PhasmaCore
import Synchronization
import UniformTypeIdentifiers

private struct ImageDelivery {
    let images = CIContext(options: [.cacheIntermediates: false])
    let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    private func image(_ frame: VideoFrame) -> CIImage {
        CIImage(cvPixelBuffer: frame.pixelBuffer, options: [.colorSpace: rec709])
    }

    func picture(_ frame: VideoFrame, bits: Int) throws -> CGImage {
        let source = image(frame)
        guard let image = images.createCGImage(source, from: source.extent, format: bits == 16 ? .RGBA16 : .RGBA8, colorSpace: rec709) else {
            throw PhasmaError("The rendered image could not be prepared for delivery.")
        }
        return image
    }

    func write(_ frame: VideoFrame, format: RenderSettings.ImageFormat, to url: URL) throws {
        if format == .openEXR {
            guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
                throw PhasmaError("The linear Rec. 709 export color space is unavailable.")
            }
            let linearImages = CIContext(options: [.workingColorSpace: linear, .cacheIntermediates: false])
            try linearImages.writeOpenEXRRepresentation(of: image(frame), to: url, options: [:])
            return
        }

        let type: UTType = switch format {
        case .png8, .png16: .png
        case .tiff: .tiff
        case .jpeg: .jpeg
        case .openEXR: .image
        }
        let options = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary : nil
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw PhasmaError("The image file could not be created.")
        }
        // ImageIO writes straight RGB + alpha for PNG from this premultiplied CGImage.
        CGImageDestinationAddImage(destination, try picture(frame, bits: format == .png16 ? 16 : 8), options)
        guard CGImageDestinationFinalize(destination) else { throw PhasmaError("The image file could not be written.") }
    }
}

/// The queue owns a checkpoint for each active sequence. Staging is removed when the last
/// reference is released, after its writer has stopped.
final class SequenceCheckpoint: Sendable {
    let stage: URL
    private struct State {
        var nextFrame = 0
        var progress = 0.0
        var versions: [URL: ContentKey]?
    }
    private let state = Mutex(State())

    init(beside destination: URL) {
        stage = destination.deletingLastPathComponent().appending(path: ".phasma-render-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    var nextFrame: Int { state.withLock { $0.nextFrame } }
    var progress: Double { state.withLock { $0.progress } }

    func checkMedia(_ versions: [URL: ContentKey]) throws {
        try state.withLock {
            guard $0.versions == nil || $0.versions == versions else {
                throw PhasmaError("A source changed while the sequence was paused. Restart the render with the updated footage.")
            }
            $0.versions = versions
        }
    }

    func finished(frame: Int, total: Int) {
        state.withLock {
            $0.nextFrame = frame + 1
            $0.progress = 0.99 * Double($0.nextFrame) / Double(total)
        }
    }

    deinit {
        let folder = stage
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
    }
}

extension Exporter {
    static func writeSequence(_ plan: DeliveryPlan, type: RenderSettings.ImageFormat, to url: URL,
                              services: EngineServices, context: WorkContext, checkpoint: SequenceCheckpoint?) async throws {
        if checkpoint?.nextFrame ?? 0 == 0, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let delivery = ImageDelivery()
        let digits = max(4, String(plan.frames).count)
        try await plan.pictures(services: services, background: type == .jpeg ? plan.composition.backgroundColor : nil,
                                precise: type == .png16 || type == .openEXR, context: context,
                                startingAt: checkpoint?.nextFrame ?? 0) { index, frame in
            let number = String(index + 1)
            let name = String(repeating: "0", count: digits - number.count) + number + "." + type.fileExtension
            try delivery.write(frame, format: type, to: url.appending(path: name))
            checkpoint?.finished(frame: index, total: plan.frames)
        }
    }

    static func writeStill(_ plan: DeliveryPlan, type: RenderSettings.ImageFormat, to url: URL,
                           services: EngineServices, context: WorkContext) async throws {
        let frame = try await plan.picture(at: 0, services: services, background: type == .jpeg ? plan.composition.backgroundColor : nil,
                                           precise: type == .png16 || type == .openEXR, context: context)
        try context.checkCancelled()
        try ImageDelivery().write(frame, format: type, to: url)
    }

    static func writeGIF(_ plan: DeliveryPlan, to url: URL, services: EngineServices, context: WorkContext) async throws {
        let delivery = ImageDelivery()
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, plan.frames, nil) else {
            throw PhasmaError("The GIF file could not be created.")
        }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFLoopCount: 0
        ]] as CFDictionary)
        // GIF timestamps have centisecond precision. Quantize cumulative endpoints so the error
        // does not accumulate (for example 30 fps is represented by a sequence of 30 and 40 ms).
        try await plan.pictures(services: services, background: plan.composition.backgroundColor, precise: false, context: context) { index, frame in
            let start = plan.rate.time(ofFrame: index)
            let end = min(plan.range.duration, plan.rate.time(ofFrame: index + 1))
            let delay = max(0.01, ((end.seconds * 100).rounded() - (start.seconds * 100).rounded()) / 100)
            CGImageDestinationAddImage(destination, try delivery.picture(frame, bits: 8), [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: delay
            ]] as CFDictionary)
        }
        try context.checkCancelled()
        guard CGImageDestinationFinalize(destination) else { throw PhasmaError("The GIF file could not be written.") }
    }
}
