import PrismColorVideo
@preconcurrency import AVFoundation
import PhasmaCore

/// Proxy scale relative to the original's display dimensions.
public enum ProxyScale: Sendable { case half, quarter }

/// Guarded by a lock; proxy and original always have separate decoder/cache identities.
final class ProxyAssets: @unchecked Sendable {
    private let lock = NSLock()
    private var byOriginal: [UUID: MediaAsset] = [:]
    private var knownURLs: [UUID: URL] = [:]
    let versions = ProxyVersions()
    private var enabled = false
    var useProxies: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }
    func cached(_ asset: MediaAsset) -> MediaAsset? {
        lock.withLock { byOriginal[asset.id].flatMap { $0.url == asset.proxyURL ? $0 : nil } }
    }
    func register(_ asset: MediaAsset) { lock.withLock { knownURLs[asset.id] = asset.proxyURL } }
    var diskBytes: Int64 {
        let urls = lock.withLock { Set(knownURLs.values) }
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    func load(_ asset: MediaAsset, url: URL) async throws -> MediaAsset {
        register(asset)
        if let cached = lock.withLock({ byOriginal[asset.id] }), cached.url == url { return cached }
        let inspected = try await MediaInspector.inspect(url)
        return lock.withLock {
            if let cached = byOriginal[asset.id], cached.url == url { return cached }
            byOriginal[asset.id] = inspected
            return inspected
        }
    }
    func forget(_ id: UUID) -> UUID? { lock.withLock { knownURLs[id] = nil; return byOriginal.removeValue(forKey: id)?.id } }
}

extension MediaLibrary {
    /// Reads the original unless the caller explicitly requests an attached proxy.
    public func frame(for asset: MediaAsset, at time: MediaTime, access: FrameAccess, useProxy: Bool) async throws -> VideoFrame {
        _ = pictureIdentity(for: asset, at: time, useProxy: useProxy)
        return try await plannedFrame(for: asset, at: time, access: access, useProxies: useProxy)
    }

    /// Builds a square-pixel ProRes Proxy picture stream in the project package; sound always reads from the original.
    /// Commit the returned asset to the project after this succeeds.
    public func makeProxy(for asset: MediaAsset, in projectURL: URL, scale: ProxyScale = .half,
                          context: WorkContext = WorkContext()) async throws -> MediaAsset {
        try await proxyQueue.acquire()
        defer { proxyQueue.release() }
        let task = Task.detached(executorPreference: MediaWorkQueues.proxy, priority: .utility) {
            guard asset.kind == .video, let info = asset.info.video else { throw PhasmaError("Only movie footage can have a proxy.") }
            guard !info.hasAlpha, !ImageFrames.handles(info) else {
                throw PhasmaError("ProRes Proxy creation requires a movie without transparency.")
            }
            context.progress(0)
            try context.checkCancelled()
            let scope = FileScope(asset)
            defer { withExtendedLifetime(scope) {} }
            let original = try MediaFileFingerprint(url: scope.url).key
            let av = AVURLAsset(url: scope.url)
            guard let track = try await av.loadTracks(withMediaType: .video).first else { throw PhasmaError("The video track could not be opened.") }
            let (formats, range, transform) = try await track.load(.formatDescriptions, .timeRange, .preferredTransform)
            try context.checkCancelled()
            let display = info.displaySize.scaled(by: scale == .half ? 0.5 : 0.25)
            let turned = info.rotationDegrees == 90 || info.rotationDegrees == 270
            let size = turned ? PixelSize(width: display.height, height: display.width) : display
            let folder = projectURL.appending(path: "Proxies")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(asset.id)-\(UUID().uuidString).mov")
            let reader = try AVAssetReader(asset: av)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
                kCVPixelBufferPixelFormatTypeKey as String: info.bitDepth > 8 ? PixelFormats.yuv10 : PixelFormats.yuv8,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw PhasmaError("The proxy decoder could not start.") }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var signal = info.color.prismSignal
            if let format = formats.first {
                let original = MediaInspector.videoSignal(format)
                if original.primaries != .unspecified { signal.primaries = original.primaries }
                if original.transfer != .unspecified { signal.transfer = original.transfer }
                if original.matrix != .unspecified && original.matrix != .identity { signal.matrix = original.matrix }
            }
            let tags = try VideoColorBridge.colorProperties(for: signal)
            let rotation = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
            let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height).applying(rotation)
            var orientation = rotation
            orientation.tx = -bounds.minX; orientation.ty = -bounds.minY
            let writer = try MovieWriter(url: url, settings: ExportSettings(container: .mov, videoCodec: .proRes422Proxy, includeAudio: false),
                                         size: size, frameRate: info.frameRate, audioSampleRate: 48_000, audioChannelCount: 2,
                                         transform: orientation, colorProperties: tags)
            do {
                while true {
                    try context.checkCancelled()
                    guard let sample = output.copyNextSampleBuffer() else { break }
                    guard let buffer = sample.imageBuffer else { continue }
                    let pts = MediaTime(sample.presentationTimeStamp)
                    try await writer.append(VideoFrame(pixelBuffer: buffer, time: pts), at: pts)
                    context.progress(min(1, pts.seconds / max(0.001, asset.info.duration.seconds)))
                }
                guard reader.status == .completed else { throw PhasmaError("The proxy could not be decoded completely.") }
                try await writer.finish(videoEnd: MediaTime(range.end))
                try context.checkCancelled()
                guard try MediaFileFingerprint(url: scope.url).key == original else {
                    throw PhasmaError("The original changed while making its proxy. Make the proxy again.")
                }
                let updated = try await self.attachProxy(at: url, to: asset)
                try context.checkCancelled()
                context.progress(1)
                return updated
            } catch {
                writer.cancel()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }
}

extension MediaLibrary {
    /// Enables attached proxies for editing. Export requests carry an asset with no proxy URL.
    public var useProxies: Bool {
        get { proxies.useProxies }
        set { proxies.useProxies = newValue }
    }

    /// Uses a scaled decoder surface when the requested display height is below native resolution.
    public func frame(for asset: MediaAsset, at time: MediaTime, access: FrameAccess, maxPixelHeight: Int?) async throws -> VideoFrame {
        let policy = proxies.useProxies
        _ = pictureIdentity(for: asset, at: time, useProxy: policy)
        return try await plannedFrame(for: asset, at: time, access: access, useProxies: policy, maxPixelHeight: maxPixelHeight)
    }

    /// Reads using the same proxy policy as the current evaluator snapshot.
    package func plannedFrame(for asset: MediaAsset, at time: MediaTime, access: FrameAccess,
                              useProxies: Bool, maxPixelHeight: Int? = nil) async throws -> VideoFrame {
        if useProxies, let url = asset.proxyURL {
            let original = (try? originalFingerprint(for: asset)) ?? .empty
            let proxyVersion = (try? MediaFileFingerprint(url: url).key) ?? .empty
            let pair = ProxyVersions.Pair(asset.url, url)
            if proxies.versions.accepts(pair, original: original, proxy: proxyVersion, in: cacheDirectory) {
                do {
                    let proxy = try await proxies.load(asset, url: url)
                    try Self.validateProxy(proxy, for: asset)
                    var interpreted = proxy
                    interpreted.interpretation = asset.interpretation
                    let frame = try await pictures.frame(pictures.variant(interpreted, height: maxPixelHeight), time, access)
                    proxies.versions.remember(pair, original: original, proxy: proxyVersion, in: cacheDirectory, replacing: false)
                    return frame
                } catch {
                    try Task.checkCancellation()
                    proxies.versions.reject(pair, original: original, proxy: proxyVersion)
                }
            }
        }
        return try await pictures.frame(pictures.variant(asset, height: maxPixelHeight), time, access)
    }

    package func plannedCacheHit(for asset: MediaAsset, at time: MediaTime, useProxies: Bool) -> VideoFrame? {
        if useProxies, asset.proxyURL != nil {
            guard var proxy = proxies.cached(asset) else { return nil }
            if asset.info.video?.hasAlpha != true || proxy.info.video?.hasAlpha == true {
                proxy.interpretation = asset.interpretation
                return pictures.cached(proxy, time)
            }
        }
        return pictures.cached(asset, time)
    }

    /// Display interval for an original source picture, when its decoded cache entry still exists.
    package func originalSampleRange(of frame: VideoFrame, for asset: MediaAsset, at time: MediaTime) -> TimeRange? {
        pictures.sampleRange(of: frame, for: asset, at: time)
    }

    package func plannedPreroll(_ asset: MediaAsset, at time: MediaTime, useProxies: Bool) {
        if useProxies, asset.proxyURL != nil {
            guard var proxy = proxies.cached(asset) else { return }
            if asset.info.video?.hasAlpha != true || proxy.info.video?.hasAlpha == true {
                proxy.interpretation = asset.interpretation
                pictures.preroll(proxy, time, 1)
                return
            }
        }
        pictures.preroll(asset, time, 1)
    }

    /// Whether an asset has an attachment, including an attachment that's currently offline.
    public func hasProxy(for asset: MediaAsset) -> Bool { asset.proxyURL != nil }

    /// Validates a proxy before returning the project value to persist.
    public func attachProxy(at url: URL, to asset: MediaAsset) async throws -> MediaAsset {
        let pair = ProxyVersions.Pair(asset.url, url)
        guard pair.original != pair.proxy else { throw PhasmaError("Choose a proxy file other than the original.") }
        let original = try originalFingerprint(for: asset)
        let proxyVersion = try MediaFileFingerprint(url: url).key
        let proxy = try await MediaInspector.inspect(url)
        try Self.validateProxy(proxy, for: asset)
        try Task.checkCancellation()
        guard try originalFingerprint(for: asset) == original, try MediaFileFingerprint(url: url).key == proxyVersion else {
            throw PhasmaError("A file changed while attaching the proxy. Attach the proxy again.")
        }
        if let id = proxies.forget(asset.id) { pictures.forget(id) }
        var updated = asset
        updated.proxyURL = url
        proxies.register(updated)
        proxies.versions.remember(pair, original: original, proxy: proxyVersion, in: cacheDirectory, replacing: true)
        return updated
    }

    private static func validateProxy(_ proxy: MediaAsset, for asset: MediaAsset) throws {
        guard let proxyVideo = proxy.info.video, let video = asset.info.video, proxy.kind == .video,
              !ImageFrames.handles(proxyVideo), !ImageFrames.handles(video),
              abs((proxy.info.duration - asset.info.duration).ticks) <= video.frameRate.frameDuration.ticks else {
            throw PhasmaError("The proxy must be a movie with the original duration.")
        }
        guard proxyVideo.frameRate == video.frameRate else {
            throw PhasmaError("The proxy must match the original frame rate.")
        }
        let aspect = video.displaySize.aspectRatio
        let proxyWidth = Double(proxyVideo.displaySize.width)
        let expectedWidth = aspect * Double(proxyVideo.displaySize.height)
        // ProRes 4:2:2 dimensions are rounded independently to even numbers when scaling.
        let roundingTolerance = 1 + aspect
        guard !proxyVideo.displaySize.isEmpty, !video.displaySize.isEmpty,
              abs(proxyWidth - expectedWidth) <= max(roundingTolerance, expectedWidth * 0.01) else {
            throw PhasmaError("The proxy must match the original display aspect ratio.")
        }
        guard !video.hasAlpha || proxyVideo.hasAlpha else {
            throw PhasmaError("The proxy must preserve the original’s transparency.")
        }
    }

    /// Detaching leaves the requested proxy on disk.
    public func detachProxy(from asset: MediaAsset) -> MediaAsset {
        if let id = proxies.forget(asset.id) { pictures.forget(id) }
        var updated = asset
        updated.proxyURL = nil
        return updated
    }
}

/// One transcode at a time. Waiting tasks can be cancelled without opening a reader.
final class ProxyQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    var isIdle: Bool { lock.withLock { !busy } }
    private var waiters: [(UUID, CheckedContinuation<Void, Error>)] = []
    func acquire() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else if busy { waiters.append((id, continuation)) }
                    else { busy = true; continuation.resume() }
                }
            }
        } onCancel: {
            self.lock.withLock {
                if let index = self.waiters.firstIndex(where: { $0.0 == id }) {
                    self.waiters.remove(at: index).1.resume(throwing: CancellationError())
                }
            }
        }
    }
    func release() {
        lock.withLock {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().1.resume() }
        }
    }
}
