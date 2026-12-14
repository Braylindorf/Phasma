@preconcurrency import AVFoundation
import Foundation
import CoreVideo
import ImageIO
import Observation
import PhasmaCore
import PhasmaMedia
import PhasmaTestSupport
import Synchronization
import Testing
@testable import PhasmaEngine

@Suite(.serialized) struct DeliveryTests {
    @Test func proResAlphaCompositesOverTwoBackgrounds() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (project, id) = movingSquareProject()
        project.compositions[0].layers[0].transform.opacity = .number(50)
        let services = try EngineServices()
        let url = directory.appendingPathComponent("alpha.mov")
        let range = TimeRange(start: .zero, duration: FrameRate.fps30.time(ofFrame: 2))
        try await Exporter.export(compositionID: id, project: project, range: range, settings: RenderPresets.proRes4444,
                                  to: url, services: services)
        let asset = try await services.media.importAsset(at: url)
        let frame = try await services.media.frame(for: asset, at: .zero, access: .exact)
        let pixels = try ContractSupport.bgra(frame)
        let square = try #require(PixelBuffers.pixel(in: pixels, x: 20, y: 50))
        let clear = try #require(PixelBuffers.pixel(in: pixels, x: 80, y: 50))
        #expect(abs(Int(square.a) - 128) <= 3)
        #expect(clear.a == 0)
        func over(_ background: SIMD3<Int>, _ rgba: (UInt8, UInt8, UInt8, UInt8)) -> SIMD3<Int> {
            let (r, g, b, a) = rgba
            let alpha = Int(a)
            return SIMD3(Int(r) + background.x * (255 - alpha) / 255,
                         Int(g) + background.y * (255 - alpha) / 255,
                         Int(b) + background.z * (255 - alpha) / 255)
        }
        let overBlack = over(.zero, (square.r, square.g, square.b, square.a))
        let overBlue = over(SIMD3(0, 0, 255), (square.r, square.g, square.b, square.a))
        #expect(abs(overBlack.x - 128) <= 5 && overBlack.y <= 5 && overBlack.z <= 5,
                "over black: \(overBlack); decoded format \(frame.pixelFormat)")
        #expect(abs(overBlue.x - 128) <= 5 && abs(overBlue.z - 127) <= 5,
                "over blue: \(overBlue)")
    }

    @Test func frameRateConversionAndCustomCanvas() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (project, id) = movingSquareProject()
        let rate = FrameRate.fps24
        let span = TimeRange(start: FrameRate.fps30.time(ofFrame: 6), duration: MediaTime(seconds: 0.25))
        let settings = RenderSettings(movie: ExportSettings(frameRate: rate, includeAudio: false),
                                      resolution: .custom(PixelSize(width: 240, height: 200)))
        let services = try EngineServices()
        let url = directory.appendingPathComponent("canvas.mp4")
        try await Exporter.export(compositionID: id, project: project, range: span, settings: settings, to: url, services: services)
        let file = AVURLAsset(url: url)
        let track = try #require(try await file.loadTracks(withMediaType: .video).first)
        let sampleCount = try await track.load(.nominalFrameRate)
        #expect(sampleCount == 24)
        #expect(abs(MediaTime(try await file.load(.duration)).ticks - span.duration.ticks) < MediaTime(seconds: 0.001).ticks)
        let reader = try AVAssetReader(asset: file)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelFormats.bgra8,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        #expect(reader.startReading())
        var stamps: [MediaTime] = []
        while let sample = output.copyNextSampleBuffer() {
            stamps.append(MediaTime(sample.presentationTimeStamp))
        }
        #expect(stamps.sorted() == (0..<6).map(rate.time(ofFrame:)))
        let asset = try await services.media.importAsset(at: url)
        let picture = try await services.media.frame(for: asset, at: .zero, access: .exact)
        #expect(picture.size == PixelSize(width: 240, height: 200))
        let pixels = try ContractSupport.bgra(picture)
        let matte = try #require(PixelBuffers.pixel(in: pixels, x: 66, y: 10))
        let solid = try #require(PixelBuffers.pixel(in: pixels, x: 66, y: 105))
        #expect(matte.b > 180 && matte.r < 90)
        #expect(solid.r > 180 && solid.b < 90)
    }

    @Test func sequenceStillAndAnimationDelivery() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (project, id) = movingSquareProject()
        project.compositions[0].layers[0].transform.opacity = .number(50)
        let rate = FrameRate.fps30
        let span = TimeRange(start: .zero, end: rate.time(ofFrame: 3))
        let services = try EngineServices()
        let sequence = directory.appendingPathComponent("sequence")
        try FileManager.default.createDirectory(at: sequence, withIntermediateDirectories: false)
        try Data([42]).write(to: sequence.appendingPathComponent("prior"))
        try await Exporter.export(compositionID: id, project: project, range: span,
                                  settings: RenderSettings(destination: .imageSequence(.png16)), to: sequence, services: services)
        let names = try FileManager.default.contentsOfDirectory(atPath: sequence.path).sorted()
        #expect(names == ["0001.png", "0002.png", "0003.png"])
        for name in names {
            let file = sequence.appendingPathComponent(name)
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.bitsPerComponent == 16)
            #expect(image.alphaInfo != .none)
        }
        for type: RenderSettings.ImageFormat in [.png8, .tiff, .jpeg, .openEXR] {
            let url = directory.appendingPathComponent("still." + type.fileExtension)
            try await Exporter.export(compositionID: id, project: project, range: span,
                                      settings: RenderSettings(destination: .still(type), resolution: .half), to: url, services: services)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 100 && image.height == 50)
        }
        let gif = directory.appendingPathComponent("animation.gif")
        try await Exporter.export(compositionID: id, project: project, range: span,
                                  settings: RenderSettings(destination: .gif), to: gif, services: services)
        let animated = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(animated) == 3)
        let duration = (0..<3).reduce(0.0) { total, index in
            let props = CGImageSourceCopyPropertiesAtIndex(animated, index, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            return total + (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0)
        }
        #expect(abs(duration - 0.1) < 0.011)
    }

    @Test func soundFormatsAndMovieContainTheMixedTone() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (project, id) = movingSquareProject()
        let services = try EngineServices()
        let tone = try await services.media.importAsset(at: TestMedia.makeTone(in: directory))
        project.assets = [tone]
        project.compositions[0].layers.append(Layer.footage(tone, in: project.compositions[0]))
        let span = TimeRange(start: .zero, duration: MediaTime(seconds: 0.2))
        for format: RenderSettings.AudioFormat in [.wav, .aiff, .aac] {
            let url = directory.appendingPathComponent(format == .aac ? "mixed.m4a" : "mixed." + format.rawValue)
            try await Exporter.export(compositionID: id, project: project, range: span,
                                      settings: RenderSettings(destination: .audio(format)), to: url, services: services)
            let file = try AVAudioFile(forReading: url)
            #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 0.2) < 0.03)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048))
            try file.read(into: buffer)
            let left = try #require(buffer.floatChannelData?[0])
            #expect((0..<Int(buffer.frameLength)).map { abs(left[$0]) }.max() ?? 0 > 0.15)
        }
        let url = directory.appendingPathComponent("with-audio.mp4")
        try await Exporter.export(compositionID: id, project: project, range: span, settings: ExportSettings(), to: url, services: services)
        let asset = try await services.media.importAsset(at: url)
        #expect(asset.hasAudio && asset.hasVideo)
        let source = try await services.media.audio(for: asset, sampleRate: 48_000)
        var samples = [Float](repeating: 0, count: 512)
        samples.withUnsafeMutableBufferPointer { if let base = $0.baseAddress { source.read(channel: 0, from: 512, count: 512, into: base) } }
        #expect(samples.map(abs).max() ?? 0 > 0.15)
    }

    @Test func cancellingAnActiveDeliveryPreservesTheExistingFile() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (project, id) = movingSquareProject()
        let url = directory.appendingPathComponent("previous.mp4")
        let original = Data("existing delivery".utf8)
        try original.write(to: url)
        let cancelled = Mutex(false)
        let context = WorkContext(progress: { if $0 > 0 { cancelled.withLock { $0 = true } } },
                                  isCancelled: { cancelled.withLock { $0 } })
        await #expect(throws: CancellationError.self) {
            try await Exporter.export(compositionID: id, project: project, settings: ExportSettings(), to: url,
                                      services: try EngineServices(), context: context)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["previous.mp4"])
    }
}

extension DeliveryTests {
    @Test @MainActor func queueUsesTheFrozenProjectAndCompletesOneJobAtATime() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (project, id) = movingSquareProject()
        let queue = RenderQueue(services: try EngineServices())
        let first = directory.appendingPathComponent("one.png")
        let second = directory.appendingPathComponent("two.png")
        let settings = RenderSettings(destination: .still(.png8))
        let one = queue.add(compositionID: id, project: project, settings: settings, to: first)
        project.compositions[0].layers[0].transform.opacity = .number(0)
        let two = queue.add(compositionID: id, project: project, settings: settings, to: second)
        queue.move(two, to: 0)
        #expect(queue.jobs.map(\.id) == [two, one])
        queue.start()
        while queue.isRunning {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = queue.jobs
                    _ = queue.isRunning
                } onChange: {
                    continuation.resume()
                }
            }
        }
        #expect(queue.jobs.allSatisfy { $0.state == .completed && $0.progress == 1 })
        #expect(try Data(contentsOf: first) != Data(contentsOf: second))
    }
}

extension DeliveryTests {
    @Test func panelMediaCanResolveACompositionAndItsPrecomposition() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let audio = try await services.media.importAsset(at: TestMedia.makeTone(in: directory))
        let (moving, id) = movingSquareProject()
        var child = try #require(moving.composition(id))
        child.layers.append(Layer.footage(audio, in: child))
        var parent = Composition(name: "Parent", size: child.size)
        parent.layers = [Layer(name: "Nested", source: .precomp(compositionID: id), outPoint: parent.duration)]
        var project = Project()
        project.assets = [audio]
        project.compositions = [parent, child]
        let image = try #require(await services.thumbnail(for: parent.id, in: project, at: .zero, maxPixelHeight: 50))
        #expect(image.width == 100 && image.height == 50)
        let span = TimeRange(start: .zero, duration: MediaTime(seconds: 0.1))
        let wave = try await services.waveform(for: id, in: project, range: span, columns: 5)
        #expect(wave.count == 2 && wave.allSatisfy { $0.count == 5 })
        #expect(wave.flatMap { $0 }.allSatisfy { $0.min < -0.2 && $0.max > 0.2 })
    }
}

extension DeliveryTests {
    @Test func imageSequenceResumesAfterTheLastPublishedStagingFrame() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (project, id) = movingSquareProject()
        let destination = directory.appending(path: "sequence")
        let range = TimeRange(start: .zero, end: FrameRate.fps30.time(ofFrame: 4))
        let settings = RenderSettings(destination: .imageSequence(.png8))
        let checkpoint = SequenceCheckpoint(beside: destination)
        let services = try EngineServices()
        let context = WorkContext(isCancelled: { checkpoint.nextFrame >= 2 })
        await #expect(throws: CancellationError.self) {
            try await Exporter.export(compositionID: id, project: project, range: range, settings: settings,
                                      to: destination, services: services, context: context, checkpoint: checkpoint)
        }
        #expect(checkpoint.nextFrame == 2)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let first = checkpoint.stage.appending(path: "sequence/0001.png")
        let priorFile = try MediaFileFingerprint(url: first)
        let before = try Data(contentsOf: first)
        try await Exporter.export(compositionID: id, project: project, range: range, settings: settings,
                                  to: destination, services: services, context: WorkContext(), checkpoint: checkpoint)
        #expect(checkpoint.nextFrame == 4)
        let published = destination.appending(path: "0001.png")
        #expect(try Data(contentsOf: published) == before)
        #expect(try MediaFileFingerprint(url: published).inode == priorFile.inode)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() ==
                ["0001.png", "0002.png", "0003.png", "0004.png"])
    }
}
