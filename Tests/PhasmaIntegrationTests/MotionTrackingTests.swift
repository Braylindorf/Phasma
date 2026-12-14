@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import PhasmaCore
import PhasmaEval
import PhasmaMedia
import PhasmaRender
import PhasmaTestSupport
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import PhasmaEngine

@Suite(.serialized) struct MotionTrackingTests {
    @Test(arguments: [false, true])
    func followsNativeFramesAndReusesDiskCache(rotated: Bool) async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try await MovingTarget.make(in: directory, rotate: rotated)
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let engine = EngineServices(media: media, compositor: try Compositor())
        var asset = try await media.importAsset(at: fixture.url)
        #expect(asset.info.video?.rotationDegrees == (rotated ? 90 : 0))
        if !rotated {
            let unrelated = try TestMedia.makeMovie(in: directory, name: "proxy", size: fixture.size,
                                                    frameCount: fixture.count, audio: false)
            asset = try await media.attachProxy(at: unrelated, to: asset)
            media.useProxies = true
        }
        let request = fixture.request(asset)
        let updates = Mutex<[Double]>([])
        let result = try await engine.track(request) { value in updates.withLock { $0.append(value) } }
        try assertTrack(result, fixture: fixture)
        let progress = updates.withLock { $0 }
        #expect(progress.first == 0 && progress.last == 1 && progress == progress.sorted())
        #expect(progress.count > 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.cacheLocation.appending(path: "Tracking").path).count == 1)

        let reopened = EngineServices(media: MediaLibrary(cacheDirectory: media.cacheLocation), compositor: try Compositor())
        updates.withLock { $0.removeAll() }
        #expect(try await reopened.track(request) { value in updates.withLock { $0.append(value) } } == result)
        #expect(updates.withLock { $0 } == [0, 1])
    }

    @Test func stopsAfterLossAndCancelsMidTrack() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try await MovingTarget.make(in: directory, exits: true)
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let engine = EngineServices(media: media, compositor: try Compositor())
        let asset = try await media.importAsset(at: fixture.url)
        let request = fixture.request(asset)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let task = Task {
            defer { signal.finish() }
            return try await engine.track(request) { value in
                if value > 0 && value < 1 {
                    signal.yield(())
                    resume.wait()
                }
            }
        }
        for await _ in started { break }
        task.cancel()
        resume.signal()
        await #expect(throws: CancellationError.self) { try await task.value }
        signal.finish()

        let result = try await engine.track(request)
        let loss = try #require(result.lossReason)
        #expect(loss.contains("00:00:00:"))
        #expect(result.samples.first?.time == .zero)
        #expect(result.samples.count >= 5 && result.samples.count < fixture.count)
        #expect(result.samples.last?.time ?? .zero < MovingTarget.rate.time(ofFrame: 19))
    }

    @Test func bakedPositionLandsOnRenderedSubject() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try await MovingTarget.make(in: directory)
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let engine = EngineServices(media: media, compositor: try Compositor())
        let asset = try await media.importAsset(at: fixture.url)
        let request = fixture.request(asset)
        let tracked = try await engine.track(request)

        let rate = MovingTarget.rate
        var comp = Composition(size: PixelSize(width: 520, height: 380), duration: rate.time(ofFrame: 30))
        let parent = Layer(name: "Rig", source: .null, outPoint: comp.duration,
                           transform: LayerTransform(position: Vec2(30, 20)))
        var plate = Layer(name: "Plate", source: .footage(assetID: asset.id), startTime: rate.time(ofFrame: 2),
                          inPoint: rate.time(ofFrame: 6), outPoint: rate.time(ofFrame: 28),
                          transform: LayerTransform(position: Vec2(20, 30)))
        plate.parentID = parent.id
        plate.stretch = 200
        plate.transform.scale = AnimatedProperty(.vec2(Vec2(125, 125)))
        comp.layers = [plate, parent]
        var project = Project()
        project.assets = [asset]
        project.compositions = [comp]
        let keys = try engine.positionKeyframes(for: tracked, of: request, layer: plate.id, in: comp.id, project: project)
        #expect(keys.map(\.time) == (6..<28).map(rate.time(ofFrame:)))
        #expect(keys.allSatisfy { $0.interpolationIn == .linear && $0.interpolationOut == .linear })
        var trackedNull = Layer(name: "Track", source: .null, outPoint: comp.duration)
        trackedNull.transform.position = AnimatedProperty(.vec2(.zero), keyframes: keys, isSpatial: true)
        project.compositions[0].layers.append(trackedNull)
        let evaluator = Evaluator(project: project)
        for index in [6, 13, 22, 27] {
            let time = rate.time(ofFrame: index)
            let point = evaluator.worldMatrix(of: trackedNull.id, in: comp.id, at: time).apply(Vec2.zero)
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: time)))
            let sources = try await engine.gather(plan, project: project, access: .exact).sources
            let frame = try await engine.compositor.render(plan, sources: sources)
            let pixels = try ContractSupport.bgra(frame)
            let matched = try #require(targetCenter(in: pixels, around: point))
            #expect(hypot(matched.x - point.x, matched.y - point.y) <= 2)
            if index == 22, let picture = ProcessInfo.processInfo.environment["PHASMA_TRACK_PICTURE"],
               let image = PixelBuffers.cgImage(from: pixels),
               let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: picture) as CFURL,
                                                                 UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                #expect(CGImageDestinationFinalize(destination))
            }
        }
        let unrelated = TrackRequest(asset: MediaAsset(name: "Other", url: directory.appending(path: "other.mov"),
                                                        kind: .video, info: asset.info),
                                     region: request.region, seedTime: request.seedTime, range: request.range)
        #expect(throws: PhasmaError.self) {
            try engine.positionKeyframes(for: tracked, of: unrelated, layer: plate.id, in: comp.id, project: project)
        }
    }

    private func assertTrack(_ result: TrackResult, fixture: MovingTarget) throws {
        #expect(result.lossReason == nil)
        #expect(result.samples.map(\.time) == (0..<fixture.count).map(MovingTarget.rate.time(ofFrame:)))
        for sample in result.samples {
            let truth = fixture.center(at: MovingTarget.rate.frameIndex(at: sample.time))
            #expect(hypot(sample.center.x - truth.x, sample.center.y - truth.y) <= 1.5,
                    "Frame \(sample.time) tracked \(sample.center), expected \(truth)")
        }
    }

    private func targetCenter(in pixels: CVPixelBuffer, around estimate: Vec2) -> Vec2? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        var left = Int.max, top = Int.max, right = Int.min, bottom = Int.min
        for y in max(0, Int(estimate.y) - 45)..<min(CVPixelBufferGetHeight(pixels), Int(estimate.y) + 45) {
            for x in max(0, Int(estimate.x) - 45)..<min(CVPixelBufferGetWidth(pixels), Int(estimate.x) + 45) {
                let p = base + y * stride + x * 4
                if Int(p[2]) - Int(p[1]) > 65 {
                    left = min(left, x); top = min(top, y); right = max(right, x); bottom = max(bottom, y)
                }
            }
        }
        return left <= right ? Vec2(Double(left + right + 1) / 2, Double(top + bottom + 1) / 2) : nil
    }
}

struct MovingTarget {
    static let rate = FrameRate.fps30
    let url: URL
    let size: PixelSize
    let count: Int
    let rotated: Bool
    let exits: Bool

    func center(at index: Int) -> Vec2 {
        let p = encodedCenter(at: index)
        return rotated ? Vec2(Double(size.height) - p.y, p.x) : p
    }

    var side: Int { size.width > 1920 ? 96 : 48 }

    private func encodedCenter(at index: Int) -> Vec2 {
        if exits && index >= 10 {
            return Vec2(Double(size.width - 54 + (index - 10) * 7), 110)
        }
        return Vec2(Double(exits ? size.width - 74 + 2 * index : 78 + 2 * index),
                    Double(exits ? 110 : 74 + index))
    }

    func request(_ asset: MediaAsset, seed: Int = 5) -> TrackRequest {
        let p = center(at: seed)
        return TrackRequest(asset: asset, region: Rect(x: p.x - Double(side / 2), y: p.y - Double(side / 2),
                                                      width: Double(side), height: Double(side)),
                            seedTime: Self.rate.time(ofFrame: seed),
                            range: TimeRange(start: .zero, end: Self.rate.time(ofFrame: count)))
    }

    static func make(in directory: URL, size: PixelSize = PixelSize(width: 320, height: 240), count: Int = 24,
                     rotate: Bool = false, exits: Bool = false) async throws -> MovingTarget {
        let url = directory.appending(path: "target.mov")
        let fixture = MovingTarget(url: url, size: size, count: count, rotated: rotate, exits: exits)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10,
                                               AVVideoAverageBitRateKey: max(2_000_000, size.width * size.height * 3)]
        ])
        if rotate { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: Double(size.height), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? PhasmaError("The fixture encoder could not start.") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<count {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? PhasmaError("The fixture could not be written.") }
                try await Task.sleep(for: .milliseconds(1))
            }
            let buffer = try PixelBuffers.make(size: size)
            let p = fixture.encodedCenter(at: frame)
            PixelBuffers.draw(into: buffer) { context in
                context.setFillColor(gray: 0.24, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
                for y in stride(from: 3, to: size.height, by: 19) {
                    for x in stride(from: 3, to: size.width, by: 23) {
                        context.setFillColor(gray: Double((x * 37 + y * 17) % 25 + 21) / 100, alpha: 1)
                        context.fill(CGRect(x: x, y: y, width: 10, height: 10))
                    }
                }
                let side = CGFloat(fixture.side)
                let x = p.x - side / 2, y = Double(size.height) - p.y - side / 2
                context.setFillColor(red: 0.94, green: 0.12, blue: 0.08, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: side, height: side))
                let cell = side / 8
                for row in 1..<7 {
                    for col in 1..<7 {
                        if (31 * row ^ 17 * col) % 7 < 3 {
                            context.setFillColor(red: 0.99, green: 0.77, blue: 0.24, alpha: 1)
                            context.fill(CGRect(x: x + cell * Double(col), y: y + cell * Double(row), width: cell, height: cell))
                        }
                    }
                }
            }
            guard adaptor.append(buffer, withPresentationTime: rate.time(ofFrame: frame).cmTime) else {
                throw writer.error ?? PhasmaError("The fixture encoder refused a frame.")
            }
        }
        writer.endSession(atSourceTime: rate.time(ofFrame: count).cmTime)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? PhasmaError("The fixture could not be finished.") }
        return fixture
    }
}
