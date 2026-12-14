// OWNER: lead. A Lottie animation written by hand, imported, and drawn by the real pipeline.
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport

@Suite struct LottiePicture {
    /// A red 80 × 80 square that eases from (100, 150) to (300, 150) over the first second of a
    /// 400 × 300, 30 fps animation.
    private let animation = """
    {"v":"5.7.0","fr":30,"ip":0,"op":60,"w":400,"h":300,"nm":"Slide","ddd":0,"assets":[],"layers":[
      {"ddd":0,"ind":1,"ty":4,"nm":"Box","sr":1,"ao":0,"ip":0,"op":60,"st":0,"bm":0,
       "ks":{"o":{"a":0,"k":100},"r":{"a":0,"k":0},"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]},
             "p":{"a":1,"k":[{"t":0,"s":[100,150,0],"i":{"x":[0.667],"y":[1]},"o":{"x":[0.333],"y":[0]}},{"t":30,"s":[300,150,0]}]}},
       "shapes":[{"ty":"gr","nm":"Square","it":[
          {"ty":"rc","nm":"Rect","d":1,"s":{"a":0,"k":[80,80]},"p":{"a":0,"k":[0,0]},"r":{"a":0,"k":0}},
          {"ty":"fl","nm":"Fill","c":{"a":0,"k":[1,0,0,1]},"o":{"a":0,"k":100},"r":1},
          {"ty":"tr","p":{"a":0,"k":[0,0]},"a":{"a":0,"k":[0,0]},"s":{"a":0,"k":[100,100]},"r":{"a":0,"k":0},"o":{"a":0,"k":100}}]}]}
    ]}
    """

    private func red(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> Bool {
        let p = try #require(PixelBuffers.pixel(in: try ContractSupport.bgra(frame), x: x, y: y))
        return p.r > 240 && p.g < 15 && p.b < 15 && p.a == 255
    }

    @Test func anImportedAnimationPlaysAsItWasWritten() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("slide.json")
        try Data(animation.utf8).write(to: url)
        #expect(Lottie.isAnimation(at: url))
        let imported = try Lottie.importAnimation(at: url)
        #expect(imported.warnings.isEmpty)

        var project = Project(name: "Lottie")
        project.compositions = imported.compositions
        project.assets = imported.assets
        #expect(project.validate().allSatisfy { $0.severity != .error })
        let composition = try #require(project.composition(imported.compositionID))
        #expect(composition.size == PixelSize(width: 400, height: 300) && composition.frameRate == .fps30)
        #expect(composition.duration == MediaTime(seconds: 2) && composition.layers.count == 1)

        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        engine.setProject(project, compositionID: composition.id)
        let start = try await engine.frame(at: .zero)
        #expect(try red(start, 100, 150) && red(start, 65, 115) && red(start, 135, 185))
        #expect(try !red(start, 150, 150) && !red(start, 300, 150))
        // Half way through a symmetric ease the square is half way along.
        let middle = try await engine.frame(at: FrameRate.fps30.time(ofFrame: 15))
        #expect(try red(middle, 200, 150) && !red(middle, 100, 150) && !red(middle, 300, 150))
        // An ease starts slowly: after five frames it has moved less than a linear move would.
        let early = try await engine.frame(at: FrameRate.fps30.time(ofFrame: 5))
        #expect(try red(early, 100, 150) && !red(early, 165, 150))
        let end = try await engine.frame(at: FrameRate.fps30.time(ofFrame: 45))
        #expect(try red(end, 300, 150) && !red(end, 100, 150))

        // And back out: the exported file imports to the same animation.
        let exported = directory.appendingPathComponent("out.json")
        try Lottie.export(compositionID: composition.id, project: project, to: exported)
        let again = try Lottie.importAnimation(at: exported)
        var second = Project(name: "Again")
        second.compositions = again.compositions
        let engine2 = PreviewEngine(services: engine.services, usesAudioDevice: false)
        engine2.setProject(second, compositionID: again.compositionID)
        let replay = try await engine2.frame(at: FrameRate.fps30.time(ofFrame: 15))
        #expect(try red(replay, 200, 150) && !red(replay, 100, 150))
    }
}
