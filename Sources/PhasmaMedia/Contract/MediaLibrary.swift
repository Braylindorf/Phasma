// OWNER: lead (contract). Public signatures and documented behavior are fixed. Media owns the implementation.
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import UniformTypeIdentifiers

/// How the caller is moving through a file. Decoders use it to decide what to decode ahead and how exact to be.
public enum FrameAccess: Sendable, Hashable {
    /// Frames are being asked for in order at this rate (negative = backward). Read ahead.
    case playback(rate: Double)
    /// The person is dragging the playhead: answer fast. A nearby frame now beats the exact frame late;
    /// the caller asks again with `.exact` when the drag settles.
    case scrub
    /// The frame whose display interval contains the time, however long it takes (export, stepping, paused).
    case exact
}

/// Everything Phasma reads from media files: what a file contains, its pictures, its sound.
/// One instance serves the whole app; every method is safe to call from any thread.
public final class MediaLibrary: @unchecked Sendable {
    // Decoder actors own their readers. Locks protect only cache and job bookkeeping.
    let pictures = PictureStore()
    let thumbnailWork = DispatchGroup()
    let proxyQueue = ProxyQueue()
    let proxies = ProxyAssets()
    let sound = SoundStore()
    let thumbnails = ThumbnailStore()
    let cachePolicy = DiskBudget()
    let revisions = MediaRevisions()
    let cacheDirectory: URL

    public convenience init() {
        self.init(cacheDirectory: Self.defaultCacheDirectory)
    }

    /// Where a library keeps its persistent caches unless told otherwise: the person's cache folder
    /// for the app itself, and a temporary folder for test runs and the app's diagnostic modes
    /// (self-test, snapshots, bench), which generate throwaway media on every run and must not fill
    /// the real cache. `PHASMA_CACHE_DIR` overrides both.
    static var defaultCacheDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["PHASMA_CACHE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let process = ProcessInfo.processInfo.processName.lowercased()
        let isTestRun = process.contains("xctest") || process.contains("swiftpm-testing")
        let isDiagnostic = ["PHASMA_SELFTEST", "PHASMA_SNAPSHOT", "PHASMA_BENCH"].contains { environment[$0] != nil }
        if isTestRun || isDiagnostic {
            return FileManager.default.temporaryDirectory.appending(path: "phasma-throwaway-cache/media-v1")
        }
        return URL.cachesDirectory.appending(path: "com.bsuite.phasma/media-v1")
    }

    /// Uses a caller-selected directory for persistent thumbnails and conformed sound.
    public init(cacheDirectory: URL) { self.cacheDirectory = cacheDirectory }

    // MARK: Import

    /// File types Phasma can import, for open panels and drag and drop.
    public static let importableTypes: [UTType] = [.movie, .audio, .image]

    /// Reads what the file at `url` contains and returns it as a new asset (with a fresh id).
    /// Throws a `PhasmaError` with a plain sentence when the file can't be used.
    public func importAsset(at url: URL) async throws -> MediaAsset {
        try await Task.detached(priority: .utility) {
            if ImageFrames.isNumbered(url) {
                let scope = FileScope(url)
                defer { withExtendedLifetime(scope) {} }
                let files = try ImageFrames.run(at: url)
                if files.count > 1 { return try await MediaInspector.sequence(url, .fps30) }
            }
            return try await MediaInspector.inspect(url)
        }.value
    }

    // MARK: Pictures

    /// The frame of `asset` showing at source time `time`. Still images return the same frame for any time.
    /// Times before the first frame return the first; after the last, the last.
    public func frame(for asset: MediaAsset, at time: MediaTime, access: FrameAccess) async throws -> VideoFrame {
        try await frame(for: asset, at: time, access: access, useProxy: useProxies)
    }

    /// The frame for `time` if it is already decoded and waiting, without blocking or starting any work.
    /// The playback engine tries this first on its hot path.
    public func cachedFrame(for asset: MediaAsset, at time: MediaTime) -> VideoFrame? {
        plannedCacheHit(for: asset, at: time, useProxies: proxies.useProxies)
    }

    /// Tells the decoder playback is about to start (or has jumped) at `time`, so it can open the file,
    /// seek and begin decoding ahead before the first `frame` call. Returns immediately.
    public func preroll(_ asset: MediaAsset, at time: MediaTime, rate: Double) { pictures.preroll(proxies.useProxies ? proxies.cached(asset) ?? asset : asset, time, rate) }

    /// A small picture of the asset at `time` for the project panel and the timeline, at most
    /// `maxPixelHeight` tall. Nil when the asset has no picture or the frame can't be read.
    public func thumbnail(for asset: MediaAsset, at time: MediaTime, maxPixelHeight: Int) async -> CGImage? {
        thumbnailWork.enter()
        defer { thumbnailWork.leave() }
        let task = Task.detached(priority: .utility) {
            defer { self.cachePolicy.enforce(in: self.cacheDirectory) }
            let useProxy = self.useProxies
            let identity = self.pictureIdentity(for: asset, at: time, useProxy: useProxy)
            if asset.interpretation.alpha != .automatic || asset.interpretation.primariesOverride != nil
                || asset.interpretation.transferOverride != nil || (useProxy && asset.proxyURL != nil) {
                return await self.thumbnails.image(asset, time, maxPixelHeight, directory: self.cacheDirectory, identity: identity.key) { t in
                    try await self.plannedFrame(for: asset, at: t, access: .exact, useProxies: useProxy, maxPixelHeight: maxPixelHeight)
                }
            }
            return await self.thumbnails.image(asset, time, maxPixelHeight, directory: self.cacheDirectory, identity: identity.key)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: Sound

    /// The asset's sound, conformed to `sampleRate`, ready for the mixer to read at any position.
    /// The first call for an asset does the conforming (a background job that can take a while for long
    /// files); later calls return the same source at once. Throws when the asset has no sound.
    public func audio(for asset: MediaAsset, sampleRate: Double, context: WorkContext = WorkContext()) async throws -> any AudioSampleSource {
        try await audio(for: asset, sampleRate: sampleRate, progressive: false, context: context)
    }

    /// For playback, return a growing mapping after its first decoded packet. Reads of
    /// unpublished samples are silent. Export uses the complete-source overload above.
    public func audio(for asset: MediaAsset, sampleRate: Double, progressive: Bool, context: WorkContext = WorkContext()) async throws -> any AudioSampleSource {
        try await sound.audio(asset, sampleRate, directory: cacheDirectory, context: context, progressive: progressive,
                              completed: { self.cachePolicy.enforce(in: self.cacheDirectory) })
    }

    /// The asset's sound if it has already been conformed, without starting any work.
    public func cachedAudio(for asset: MediaAsset) -> (any AudioSampleSource)? {
        sound.cached(asset.id)
    }

    /// The drawn shape of the asset's sound over `range` (source time): for each channel, `columns`
    /// min/max pairs. Empty when the sound isn't available yet.
    public func waveform(for asset: MediaAsset, range: TimeRange, columns: Int) async -> [[WaveformColumn]] {
        sound.waveform(asset.id)?.columns(range, columns) ?? []
    }

    // MARK: Housekeeping

    /// Drops everything held for an asset (decoders, cached frames, conformed sound) when it leaves the project.
    public func forget(assetID: UUID) {
        revisions.forget(assetID)
        invalidateDerivatives(assetID)
    }

    func invalidateDerivatives(_ assetID: UUID) {
        pictures.forget(assetID)
        if let proxy = proxies.forget(assetID) { pictures.forget(proxy) }
        sound.forget(assetID)
        thumbnails.forget(assetID)
    }

    static func fourCC(_ code: UInt32) -> String {
        let bytes = [UInt8(code >> 24 & 0xFF), UInt8(code >> 16 & 0xFF), UInt8(code >> 8 & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
}
