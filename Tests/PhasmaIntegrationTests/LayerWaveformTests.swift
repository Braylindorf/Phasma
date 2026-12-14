@preconcurrency import AVFoundation
import Foundation
import PhasmaCore
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

struct LayerWaveformTests {
    @Test func sourceAndOfflinePeaksUseTheSameShiftedSampleGrid() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try EngineServices()
        var fixture = try await ClickTrackProject.make(in: directory, engine: engine)
        let id = fixture.layerID
        let root = fixture.rootID
        let range = TimeRange(start: .zero, duration: MediaTime(seconds: 4))
        fixture.changeLayer { layer in
            layer.inPoint = MediaTime(seconds: 0.63)
            layer.outPoint = MediaTime(seconds: 1.75)
            layer.audioLevels = AnimatedProperty(.vec2(Vec2(-6, -12)))
        }
        let direct = await engine.layerWaveform(layer: id, in: root, project: fixture.project, range: range, columns: 40)
        let offline = try await engine.waveform(for: root, in: fixture.project, range: range, columns: 40)
        try comparePeaks(direct, offline)
        #expect(try peakColumns(direct, above: 0.2) == [7])
        #expect(abs(direct[0][7].max - 0.5011872) < 0.00001)
        #expect(abs(direct[1][7].max - 0.2511886) < 0.00001)
    }

    @Test func retimedNestedAndMutedLayersHaveTheirOwnWaveforms() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try EngineServices()
        let base = try await ClickTrackProject.make(in: directory, engine: engine)
        let range = TimeRange(start: .zero, duration: MediaTime(seconds: 4))

        func waveform(_ fixture: ClickTrackProject) async -> [[WaveformColumn]] {
            await engine.layerWaveform(layer: fixture.layerID, in: fixture.rootID, project: fixture.project, range: range, columns: 40)
        }
        var half = base
        half.changeLayer { $0.stretch = 200 }
        #expect(try peakColumns(await waveform(half), above: 0.8) == [10, 30])

        var reverse = base
        reverse.changeLayer { $0.stretch = -100 }
        #expect(try peakColumns(await waveform(reverse), above: 0.8) == [12, 22])

        var level = base
        level.changeLayer {
            $0.audioLevels.keyframes = [
                Keyframe(time: .zero, value: .vec2(.zero), interpolationOut: .hold),
                Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(-20, -20)))
            ]
        }
        let animated = await waveform(level)
        #expect(try peakColumns(animated, above: 0.8) == [7])
        #expect(abs(animated[0][17].max - 0.1) < 0.00001)

        var nested = base
        let precomp = nested.wrapInPrecomposition()
        let peaks = await engine.layerWaveform(layer: precomp, in: nested.rootID, project: nested.project, range: range, columns: 40)
        #expect(try peakColumns(peaks, above: 0.8) == [12, 22])
        let offline = try await engine.waveform(for: nested.rootID, in: nested.project, range: range, columns: 40)
        try comparePeaks(peaks, offline)
        // A sibling at another time contributes to the mix but doesn't belong to the selected row.
        var sibling = base.project.compositions[0].layers[0]
        sibling = Layer(name: "Sibling click", source: sibling.source, outPoint: MediaTime(seconds: 4))
        nested.project.compositions[0].layers.append(sibling)
        #expect(await engine.layerWaveform(layer: precomp, in: nested.rootID, project: nested.project, range: range, columns: 40) == peaks)

        var muted = base
        muted.changeLayer { $0.switches.isAudible = false }
        #expect(await waveform(muted).isEmpty)
    }

    private func peakColumns(_ peaks: [[WaveformColumn]], above threshold: Float) throws -> [Int] {
        let channel = try #require(peaks.first)
        return channel.indices.filter { channel[$0].max > threshold }
    }

    private func comparePeaks(_ lhs: [[WaveformColumn]], _ rhs: [[WaveformColumn]]) throws {
        try #require(lhs.count == 2 && rhs.count == 2)
        for channel in 0..<2 {
            try #require(lhs[channel].count == rhs[channel].count)
            for i in lhs[channel].indices {
                #expect(abs(lhs[channel][i].min - rhs[channel][i].min) < 0.00001)
                #expect(abs(lhs[channel][i].max - rhs[channel][i].max) < 0.00001)
            }
        }
    }
}

struct ClickTrackProject {
    var project: Project
    var layerID: UUID
    var rootID: UUID

    static func make(in directory: URL, engine: EngineServices, seconds: Int = 2) async throws -> Self {
        let url = directory.appending(path: "clicks.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frames = 48_000 * seconds
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = try #require(buffer.floatChannelData)
        for index in 0..<2 {
            channels[index].initialize(repeating: 0, count: frames)
            for second in 0..<seconds { channels[index][second * 48_000 + 12_000] = 1 }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let asset = try await engine.media.importAsset(at: url)
        let duration = MediaTime(seconds: Double(max(4, seconds + 1)))
        var root = Composition(duration: duration)
        let layer = Layer(name: "Clicks", source: .footage(assetID: asset.id), startTime: MediaTime(seconds: 0.5),
                          inPoint: MediaTime(seconds: 0.6), outPoint: duration)
        root.layers = [layer]
        var project = Project()
        project.assets = [asset]
        project.compositions = [root]
        return Self(project: project, layerID: layer.id, rootID: root.id)
    }

    mutating func changeLayer(_ edit: (inout Layer) -> Void) {
        project.updateLayer(layerID, in: rootID, edit)
    }

    mutating func wrapInPrecomposition() -> UUID {
        let child = project.compositions[0]
        var root = Composition(duration: child.duration)
        let nested = Layer(name: "Clicks nested", source: .precomp(compositionID: child.id), startTime: MediaTime(seconds: 0.5),
                           inPoint: MediaTime(seconds: 0.5), outPoint: root.duration)
        root.layers = [nested]
        project.compositions = [root, child]
        rootID = root.id
        return nested.id
    }
}
