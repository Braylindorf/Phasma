import CoreVideo
import Foundation
import PhasmaCore
import PhasmaEval

/// Selects the most representative poster frame for an effect preview by sampling a small set of
/// candidate moments spread across the preview and maximizing visual distance from both an empty
/// frame and the text at rest.
enum AuditionPosterScoring {
    /// Candidate phases across `effectPreviewDuration`, covering fast/standard/slow entrances,
    /// mid-duration continuous/loop/picture effects, and slow/standard/fast exits.
    static let candidatePhases: [Double] = [0.08, 0.18, 0.32, 0.50, 0.72, 0.86, 0.94]

    /// Normalized mean L1 per-channel distance of `candidate` from transparent black (`emptyDiff`)
    /// and from `rest` (`restDiff`), each in 0…1.
    static func metrics(_ candidate: VideoFrame, against rest: VideoFrame) -> (emptyDiff: Double, restDiff: Double) {
        let cBuf = candidate.pixelBuffer
        let rBuf = rest.pixelBuffer
        let width = CVPixelBufferGetWidth(cBuf)
        let height = CVPixelBufferGetHeight(cBuf)
        guard width > 0, height > 0 else { return (0, 0) }
        let sameGeometry = width == CVPixelBufferGetWidth(rBuf)
            && height == CVPixelBufferGetHeight(rBuf)
            && CVPixelBufferGetPixelFormatType(cBuf) == CVPixelBufferGetPixelFormatType(rBuf)

        CVPixelBufferLockBaseAddress(cBuf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(cBuf, .readOnly) }
        guard let cBase = CVPixelBufferGetBaseAddress(cBuf) else { return (0, 0) }
        let cStride = CVPixelBufferGetBytesPerRow(cBuf)
        let bytesPerPixel = CVPixelBufferGetPixelFormatType(cBuf) == PixelFormats.bgra8 ? 4 : max(1, cStride / width)
        let rowBytes = min(width * bytesPerPixel, cStride)
        guard rowBytes > 0 else { return (0, 0) }

        var emptySum: UInt64 = 0
        var restSum: UInt64 = 0

        if sameGeometry {
            CVPixelBufferLockBaseAddress(rBuf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(rBuf, .readOnly) }
            if let rBase = CVPixelBufferGetBaseAddress(rBuf) {
                let rStride = CVPixelBufferGetBytesPerRow(rBuf)
                let sharedRowBytes = min(rowBytes, rStride)
                for row in 0..<height {
                    let cRow = UnsafeBufferPointer(
                        start: cBase.advanced(by: row * cStride).assumingMemoryBound(to: UInt8.self),
                        count: sharedRowBytes
                    )
                    let rRow = UnsafeBufferPointer(
                        start: rBase.advanced(by: row * rStride).assumingMemoryBound(to: UInt8.self),
                        count: sharedRowBytes
                    )
                    for i in 0..<sharedRowBytes {
                        let cv = Int(cRow[i])
                        let rv = Int(rRow[i])
                        emptySum &+= UInt64(cv)
                        restSum &+= UInt64(abs(cv - rv))
                    }
                }
                let denom = Double(height * sharedRowBytes * 255)
                return denom > 0 ? (Double(emptySum) / denom, Double(restSum) / denom) : (0, 0)
            }
        }

        for row in 0..<height {
            let cRow = UnsafeBufferPointer(
                start: cBase.advanced(by: row * cStride).assumingMemoryBound(to: UInt8.self),
                count: rowBytes
            )
            for i in 0..<rowBytes {
                emptySum &+= UInt64(cRow[i])
            }
        }
        let denom = Double(height * rowBytes * 255)
        return denom > 0 ? (Double(emptySum) / denom, 0) : (0, 0)
    }

    static func emptyDistance(_ frame: VideoFrame) -> Double {
        let buffer = frame.pixelBuffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let bytesPerPixel = CVPixelBufferGetPixelFormatType(buffer) == PixelFormats.bgra8 ? 4 : max(1, stride / width)
        let rowBytes = min(width * bytesPerPixel, stride)
        guard rowBytes > 0 else { return 0 }
        var sum: UInt64 = 0
        for row in 0..<height {
            let rowPtr = UnsafeBufferPointer(
                start: base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self),
                count: rowBytes
            )
            for i in 0..<rowBytes { sum &+= UInt64(rowPtr[i]) }
        }
        let denom = Double(height * rowBytes * 255)
        return denom > 0 ? Double(sum) / denom : 0
    }
}

extension TextRecipeAudition {
    func selectEffectPoster(typeID: String, document: TextDocument, size: PixelSize,
                            context: WorkContext) async throws -> VideoFrame {
        try Task.checkCancellation()
        try context.checkCancelled()
        guard !size.isEmpty else {
            throw PhasmaError("The effect preview size must be positive.")
        }
        guard let descriptor = EffectCatalog.descriptor(for: typeID) else {
            throw PhasmaError("The effect “\(typeID)” is not registered.")
        }

        let posterKey = AuditionPosterKey(descriptor: descriptor, document: document, size: size)
        if let choice = cachedPosterChoice(for: posterKey) {
            if let hit = cachedFrame(for: choice.key, at: choice.time) {
                return hit
            }
            return try await frame(effect: typeID, document: document, at: choice.time, size: size, context: context)
        }

        let work = Task.detached(priority: .utility) { [self] () throws -> VideoFrame in
            try Task.checkCancellation()
            try context.checkCancelled()

            if let choice = cachedPosterChoice(for: posterKey),
               let hit = cachedFrame(for: choice.key, at: choice.time) {
                return hit
            }

            let prepared = try preparedProject(forEffect: typeID, descriptor: descriptor, document: document, size: size)
            let restPrepared = try preparedRestProject(document: document, size: size)

            struct CandidatePlan {
                let time: MediaTime
                let plan: FramePlan
            }

            var candidates: [CandidatePlan] = []
            var seenKeys = Set<ContentKey>()
            for phase in AuditionPosterScoring.candidatePhases {
                try Task.checkCancellation()
                try context.checkCancelled()
                let snapped = Self.snap(prepared.duration.scaled(by: phase), duration: prepared.duration, rate: Self.effectFrameRate)
                let request = RenderRequest(time: snapped, scale: 1, intent: .preview, allowsMotionBlur: false)
                guard let plan = prepared.evaluator.plan(prepared.compositionID, request) else {
                    throw PhasmaError("The effect preview could not be planned.")
                }
                if seenKeys.insert(plan.key).inserted {
                    candidates.append(CandidatePlan(time: snapped, plan: plan))
                }
            }
            guard let fallback = candidates.first else {
                throw PhasmaError("The effect preview could not be planned.")
            }

            // If every candidate across the preview produces the exact same plan key (e.g. a
            // static picture effect or a no-op), only one render is needed.
            if candidates.count == 1 {
                let chosenTime = Self.snap(prepared.duration.scaled(by: 0.35), duration: prepared.duration, rate: Self.effectFrameRate)
                let rendered = try await renderPlanned(fallback.plan, at: chosenTime, context: context)
                storePosterChoice(AuditionPosterChoice(time: chosenTime, key: fallback.plan.key), for: posterKey)
                return rendered
            }

            let restRequest = RenderRequest(time: .zero, scale: 1, intent: .preview, allowsMotionBlur: false)
            guard let restPlan = restPrepared.evaluator.plan(restPrepared.compositionID, restRequest) else {
                throw PhasmaError("The rest text preview could not be planned.")
            }

            let restFrame = try await renderPlanned(restPlan, at: .zero, context: context)
            let restEmpty = AuditionPosterScoring.emptyDistance(restFrame)

            var bestTime = fallback.time
            var bestKey = fallback.plan.key
            var bestFrame: VideoFrame?
            var bestPrimary = -1.0
            var bestEmpty = -1.0

            for candidate in candidates {
                try Task.checkCancellation()
                try context.checkCancelled()

                let frame: VideoFrame
                let emptyDiff: Double
                let restDiff: Double
                if candidate.plan.key == restPlan.key {
                    frame = VideoFrame(pixelBuffer: restFrame.pixelBuffer, time: candidate.time,
                                       color: restFrame.color, rotationDegrees: restFrame.rotationDegrees)
                    emptyDiff = restEmpty
                    restDiff = 0
                } else {
                    frame = try await renderPlanned(candidate.plan, at: candidate.time, context: context)
                    (emptyDiff, restDiff) = AuditionPosterScoring.metrics(frame, against: restFrame)
                }

                // Product of distance from empty and distance from rest is 0 for both blank and
                // plain-rest frames, and peaks where the effect visibly transforms visible text.
                let primary = emptyDiff * restDiff
                let isBetter: Bool
                if bestFrame == nil {
                    isBetter = true
                } else if primary > bestPrimary + 1e-12 {
                    isBetter = true
                } else if abs(primary - bestPrimary) <= 1e-12 && emptyDiff > bestEmpty + 1e-12 {
                    isBetter = true
                } else {
                    isBetter = false
                }
                if isBetter {
                    bestPrimary = primary
                    bestEmpty = emptyDiff
                    bestTime = candidate.time
                    bestKey = candidate.plan.key
                    bestFrame = frame
                }
            }

            guard let winner = bestFrame else {
                throw PhasmaError("The effect preview poster could not be rendered.")
            }
            cacheFrame(winner, key: bestKey)
            storePosterChoice(AuditionPosterChoice(time: bestTime, key: bestKey), for: posterKey)
            return winner
        }

        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}
