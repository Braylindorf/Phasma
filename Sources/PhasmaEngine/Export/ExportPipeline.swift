// Adapted from the bounded, staged delivery pipeline in BSuite KinemaEngine.
import Darwin
import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaEval
import PhasmaMedia
import PhasmaRender

struct DeliveryPlan: Sendable {
    let evaluator: Evaluator
    let composition: Composition
    let mediaVersions: [URL: ContentKey]
    let range: TimeRange
    let rate: FrameRate
    let settings: RenderSettings
    let size: PixelSize
    let frames: Int
    let audioStart: Int64
    let audioEnd: Int64
    let sampleRate: Double

    init(_ id: UUID, project: Project, range: TimeRange?, settings: RenderSettings, services: EngineServices) throws {
        guard let composition = project.composition(id) else { throw PhasmaError("There is no such composition to export.") }
        let whole = TimeRange(start: .zero, end: composition.duration)
        guard let span = (range ?? composition.workArea).intersection(whole) else {
            throw PhasmaError("There is nothing to export in the selected range.")
        }
        let media = services.mediaPlanning(for: project, originalsOnly: true)
        evaluator = media.evaluator(for: project)
        mediaVersions = media.keys
        self.composition = composition
        self.settings = settings
        self.range = span
        rate = settings.movie.frameRate ?? composition.frameRate
        switch settings.resolution {
        case .full: size = settings.movie.size ?? composition.size
        case .half: size = composition.size.scaled(by: 0.5)
        case .custom(let value): size = value
        }
        let hasPictures: Bool
        switch settings.destination {
        case .movie: hasPictures = settings.movie.includeVideo
        case .audio: hasPictures = false
        default: hasPictures = true
        }
        if hasPictures {
            guard !size.isEmpty, size.width <= 16384, size.height <= 16384, !composition.size.isEmpty else {
                throw PhasmaError("The requested export dimensions are invalid.")
            }
        }
        if case .still = settings.destination {
            frames = 1
        } else {
            frames = hasPictures ? rate.frameIndex(at: span.duration - MediaTime(ticks: 1)) + 1 : 0
        }
        sampleRate = project.audioSampleRate
        guard sampleRate.isFinite, (1...384_000).contains(sampleRate), sampleRate == sampleRate.rounded() else {
            throw PhasmaError("The composition's sound sample rate is invalid.")
        }
        audioStart = span.start.sampleIndex(at: sampleRate)
        audioEnd = span.end.sampleIndex(at: sampleRate)
    }

    func picture(at index: Int, services: EngineServices, background: RGBAColor?, precise: Bool,
                 context: WorkContext, yuvTenBit: Bool? = nil) async throws -> VideoFrame {
        try context.checkCancelled()
        let time = range.start + rate.time(ofFrame: index)
        let scale = min(Double(size.width) / Double(composition.size.width), Double(size.height) / Double(composition.size.height))
        guard var plan = evaluator.plan(composition.id, RenderRequest(time: time, scale: scale, intent: .final)) else {
            throw PhasmaError("The composition's picture could not be planned.")
        }
        if size != plan.outputSize {
            var hash = ContentHasher()
            hash.combine(plan.key)
            hash.combine(size)
            let key = hash.finalize()
            let origin = Vec3((Double(size.width) - Double(plan.size.width) * scale) / 2,
                              (Double(size.height) - Double(plan.size.height) * scale) / 2, 0)
            let placement = Matrix4.translation(origin) * Matrix4.scale(Vec3(scale, scale, 1))
            let bounds = Rect(x: 0, y: 0, width: Double(plan.size.width), height: Double(plan.size.height))
            let span = plan.shutter
            let sample = LayerSample(content: .composition(plan), bounds: bounds, transform: placement,
                                     contentKey: plan.key, placedKey: key)
            plan = FramePlan(compositionID: composition.id, request: RenderRequest(time: time, intent: .final),
                             size: size, frameRate: rate, blendDomain: composition.blendDomain,
                             backgroundColor: composition.backgroundColor,
                             layers: [PlannedLayer(layerID: composition.id, samples: Array(repeating: sample, count: max(1, span.count)))],
                             shutter: span, key: key, diagnostics: plan.diagnostics)
        }
        let final = plan
        let sources = try await services.gather(final, project: evaluator.project, access: .exact, originals: true)
        if let diagnostic = sources.missing.first {
            throw PhasmaError(diagnostic.message)
        }
        if !final.mediaRequests.isEmpty, services.mediaPlanning(for: evaluator.project, originalsOnly: true).keys != mediaVersions {
            throw PhasmaError("A source changed during rendering. Restart the render with the updated footage.")
        }
        return try await services.renderGate.run(urgency: .export) {
            try context.checkCancelled()
            if let yuvTenBit {
                return try await services.compositor.renderYUV(final, sources: sources.sources, tenBit: yuvTenBit,
                                                               background: background ?? .black)
            }
            return try await services.compositor.render(final, sources: sources.sources,
                                                         options: RenderOptions(highPrecision: precise, background: background))
        }
    }

    /// Starts at most three pictures ahead and presents them to the sink in frame order.
    func pictures(services: EngineServices, background: RGBAColor?, precise: Bool, context: WorkContext,
                  yuvTenBit: Bool? = nil, startingAt first: Int = 0,
                  consume: (Int, VideoFrame) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: (Int, VideoFrame).self) { group in
            var submitted = first, written = first
            var ready: [Int: VideoFrame] = [:]
            func submit() {
                guard submitted < frames else { return }
                let index = submitted
                submitted += 1
                group.addTask {
                    (index, try await picture(at: index, services: services, background: background, precise: precise, context: context, yuvTenBit: yuvTenBit))
                }
            }
            for _ in 0..<min(3, frames - first) { submit() }
            for try await (index, frame) in group {
                ready[index] = frame
                while let next = ready.removeValue(forKey: written) {
                    try context.checkCancelled()
                    try await consume(written, next)
                    written += 1
                    context.progress(0.99 * Double(written) / Double(frames))
                    submit()
                }
            }
        }
    }

    func audioBlocks(services: EngineServices, context: WorkContext,
                     consume: ([[Float]]) async throws -> Void) async throws {
        let mixer = AudioMixer(sampleRate: sampleRate)
        let audio = evaluator.audioPlan(for: composition.id)
        let program = try await services.makeAudioProgram(audio, project: evaluator.project, progressive: false,
                                                          context: WorkContext(isCancelled: context.isCancelled))
        mixer.setProgram(program)
        let block = 4096
        var position = audioStart
        var left = [Float](repeating: 0, count: block), right = left
        while position < audioEnd {
            try context.checkCancelled()
            let count = Int(min(audioEnd - position, Int64(block)))
            left.withUnsafeMutableBufferPointer { left in
                right.withUnsafeMutableBufferPointer { right in
                    guard let l = left.baseAddress, let r = right.baseAddress else { return }
                    let planes = [l, r]
                    planes.withUnsafeBufferPointer {
                        mixer.render(from: position, frameCount: count, into: $0)
                    }
                }
            }
            try await consume([Array(left.prefix(count)), Array(right.prefix(count))])
            position += Int64(count)
            if frames == 0 {
                context.progress(0.99 * Double(position - audioStart) / Double(audioEnd - audioStart))
            }
        }
    }
}

extension Exporter {
    /// Renders a frozen composition to a movie, sequence, still, animation, or audio file.
    public static func export(compositionID: UUID, project: Project, range: TimeRange? = nil, settings: RenderSettings,
                              to url: URL, services: EngineServices, context: WorkContext = WorkContext()) async throws {
        try await export(compositionID: compositionID, project: project, range: range, settings: settings,
                         to: url, services: services, context: context, checkpoint: nil)
    }

    static func export(compositionID: UUID, project: Project, range: TimeRange?, settings: RenderSettings,
                       to url: URL, services: EngineServices, context: WorkContext, checkpoint: SequenceCheckpoint?) async throws {
        try context.checkCancelled()
        let plan: DeliveryPlan
        do {
            plan = try DeliveryPlan(compositionID, project: project, range: range, settings: settings, services: services)
            try checkpoint?.checkMedia(plan.mediaVersions)
        } catch {
            try context.checkCancelled()
            let reason = (error as? PhasmaError).map { $0.description + " " } ?? ""
            throw PhasmaError("Couldn’t prepare “\(url.lastPathComponent)” for export. \(reason)Check the composition and export settings.")
        }
        let stage = checkpoint?.stage ?? url.deletingLastPathComponent()
            .appending(path: ".phasma-render-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { if checkpoint == nil { try? FileManager.default.removeItem(at: stage) } }
        var operation = "prepare the destination for"
        var recovery = "Choose another destination folder and try again."
        do {
            if checkpoint?.nextFrame ?? 0 == 0, !FileManager.default.fileExists(atPath: stage.path) {
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            }
            let product = stage.appending(path: url.lastPathComponent)
            let completed = checkpoint?.nextFrame ?? 0
            context.progress(plan.frames > 0 ? 0.99 * Double(completed) / Double(plan.frames) : 0)
            switch settings.destination {
            case .movie:
                operation = "encode the movie"
                recovery = "Check the source footage and choose a compatible codec or output size."
                try await writeMovie(plan, to: product, services: services, context: context)
            case .imageSequence(let type):
                operation = "write the image sequence"
                recovery = "Check the source footage and image format, then try again."
                try await writeSequence(plan, type: type, to: product, services: services, context: context, checkpoint: checkpoint)
            case .still(let type):
                operation = "write the still"
                recovery = "Check the source footage and image format, then try again."
                try await writeStill(plan, type: type, to: product, services: services, context: context)
            case .gif:
                operation = "write the animation"
                recovery = "Check the source footage and output size, then try again."
                try await writeGIF(plan, to: product, services: services, context: context)
            case .audio(let type):
                operation = "write the audio"
                recovery = "Check the source audio and output format, then try again."
                try await writeAudio(plan, type: type, to: product, services: services, context: context)
            }
            try context.checkCancelled()
            recovery = "A source changed during rendering. Restart the render with the updated footage."
            guard services.mediaPlanning(for: project, originalsOnly: true).keys == plan.mediaVersions else {
                throw PhasmaError(recovery)
            }
            operation = "save the finished export"
            recovery = "Choose a compatible file or folder and try again."
            try publish(product, to: url)
            context.progress(1)
        } catch {
            try context.checkCancelled()
            throw OutputWriteIssue.classify(error).error(operation: operation, name: url.lastPathComponent, recovery: recovery)
        }
    }

    private static func writeMovie(_ plan: DeliveryPlan, to url: URL, services: EngineServices, context: WorkContext) async throws {
        var settings = plan.settings.movie
        if plan.audioEnd <= plan.audioStart { settings.includeAudio = false }
        guard settings.includeVideo || settings.includeAudio else {
            throw PhasmaError("There are no pictures or sound samples to export.")
        }
        let writer = try MovieWriter(url: url, settings: settings, size: plan.size, frameRate: plan.rate, audioSampleRate: plan.sampleRate)
        let includeVideo = settings.includeVideo, includeAudio = settings.includeAudio
        let alpha = settings.videoCodec == .proRes4444
        let yuvTenBit: Bool? = switch settings.videoCodec {
        case .h264, .hevc: false
        case .hevc10: true
        default: nil
        }
        let precise = yuvTenBit == nil
        do {
            try await writer.appendInterleaved(context: context) { append in
                guard includeVideo else { return }
                try await plan.pictures(services: services, background: alpha ? nil : plan.composition.backgroundColor,
                                        precise: precise, context: context, yuvTenBit: yuvTenBit) { index, frame in
                    try await append(frame, plan.rate.time(ofFrame: index))
                }
            } sound: { append in
                guard includeAudio else { return }
                try await plan.audioBlocks(services: services, context: context, consume: append)
            }
            try context.checkCancelled()
            try await writer.finish(videoEnd: includeVideo ? plan.range.duration : nil)
        } catch {
            writer.cancel()
            throw error
        }
    }

    private static func publish(_ product: URL, to destination: URL) throws {
        // Darwin's swap atomically publishes a directory even if the destination already contains
        // a whole sequence. The old delivery is moved into staging and cleaned by the caller.
        let isDirectory = (try? product.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let exists = FileManager.default.fileExists(atPath: destination.path)
        if exists {
            let existingDirectory = (try? destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            guard isDirectory == existingDirectory else { throw PhasmaError("The export destination has the wrong file type.") }
        }
        let result = isDirectory && exists
            ? renamex_np(product.path, destination.path, UInt32(RENAME_SWAP))
            : rename(product.path, destination.path)
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
