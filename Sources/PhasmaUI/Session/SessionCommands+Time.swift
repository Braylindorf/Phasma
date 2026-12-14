// OWNER: Shell workstream (W8). Time and preview: go to time, frame steps, the work area (B, N, trim the
// composition to it), playback (play, cache and play, loop, mute, resolution, range), the viewer
// snapshot, and saving the current frame as an image.
import AppKit
import Foundation
import ImageIO
import PhasmaCore
import PhasmaEngine
import UniformTypeIdentifiers

extension EditorSession {
    // MARK: The playhead

    /// Moves the playhead to `time` (clamped to the composition, frame-aligned).
    public func goTo(_ time: MediaTime) {
        guard let composition else { return }
        let last = max(composition.duration - composition.frameRate.frameDuration, .zero)
        preview.seek(to: composition.frameRate.floor(min(max(time, .zero), last)))
    }

    /// ⌘→ / ⌘← (and ⇧ for ten frames).
    public func step(frames: Int) {
        guard let composition else { return }
        let index = composition.frameRate.frameIndex(at: currentTime) + frames
        goTo(composition.frameRate.time(ofFrame: max(index, 0)))
    }

    public func goToStart() { goTo(.zero) }
    public func goToEnd() { if let composition { goTo(composition.duration) } }
    public func goToWorkAreaStart() { if let composition { goTo(composition.workArea.start) } }
    public func goToWorkAreaEnd() { if let composition { goTo(composition.workArea.end - composition.frameRate.frameDuration) } }

    /// Parses a timecode ("0:00:02:15", "2:15", "75" frames) in the active composition's frame rate.
    public func time(fromTimecode text: String) -> MediaTime? {
        guard let composition else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let frames = Int(trimmed) { return composition.frameRate.time(ofFrame: frames) }
        if trimmed.contains(":") || trimmed.contains(";") {
            // Pad short forms ("2:15" = 2 s 15 f) to hours:minutes:seconds:frames.
            var parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == ";" }).map(String.init)
            while parts.count < 4 { parts.insert("0", at: 0) }
            if let index = Timecode.frameIndex(from: parts.joined(separator: trimmed.contains(";") ? ";" : ":"), rate: composition.frameRate) {
                return composition.frameRate.time(ofFrame: index)
            }
        }
        if let seconds = Double(trimmed.replacingOccurrences(of: "s", with: "")) { return MediaTime(seconds: seconds) }
        return nil
    }

    public func timecode(_ time: MediaTime) -> String {
        guard let composition else { return "0:00:00:00" }
        return Timecode.string(for: time, rate: composition.frameRate)
    }

    // MARK: Work area

    /// B: the work area starts at the playhead.
    public func setWorkAreaStart() {
        let time = playheadFrame
        editComposition("Set Work Area Start") { comp in
            let end = time < comp.workArea.end ? comp.workArea.end : comp.duration
            comp.workArea = TimeRange(start: time, end: max(end, time + comp.frameRate.frameDuration))
        }
    }

    /// N: the work area ends after the frame under the playhead.
    public func setWorkAreaEnd() {
        let time = playheadFrame
        editComposition("Set Work Area End") { comp in
            let end = min(time + comp.frameRate.frameDuration, comp.duration)
            let start = comp.workArea.start < end ? comp.workArea.start : .zero
            comp.workArea = TimeRange(start: start, end: end)
        }
    }

    /// Composition ▸ Trim Comp to Work Area: the work area becomes the whole composition; layers move
    /// with it so nothing changes in the picture.
    public func trimCompositionToWorkArea() {
        guard let composition else { return }
        let area = composition.workArea
        guard area.start > .zero || area.end < composition.duration else { return }
        editComposition("Trim Comp to Work Area") { comp in
            for layer in comp.layers { comp.shiftLayer(layer.id, by: .zero - area.start) }
            for i in comp.layers.indices {
                if comp.layers[i].inPoint < .zero { comp.layers[i].inPoint = .zero }
                if comp.layers[i].outPoint > area.duration { comp.layers[i].outPoint = area.duration }
                if comp.layers[i].outPoint <= comp.layers[i].inPoint {
                    comp.layers[i].outPoint = comp.layers[i].inPoint + comp.frameRate.frameDuration
                }
            }
            comp.markers = comp.markers.compactMap { marker in
                var m = marker
                m.time = marker.time - area.start
                return m.time >= .zero && m.time < area.duration ? m : nil
            }
            comp.duration = area.duration
            comp.workArea = TimeRange(start: .zero, duration: area.duration)
        }
        goTo(.zero)
    }

    public var trimToWorkAreaProblem: String? {
        guard let composition else { return CommandReason.noComposition }
        return composition.workArea.start == .zero && composition.workArea.end == composition.duration
            ? "The work area already covers the whole composition." : nil
    }

    // MARK: Playback

    /// Space: plays or stops. With Cache Before Playback on, the RAM preview fills first.
    public func togglePlayback() {
        if preview.isPlaying {
            preview.pause()
        } else {
            preparePreviewRange()
            if extras.cachesBeforePlayback { preview.cacheAndPlay() } else { preview.play() }
        }
        extras.isPlaying = preview.isPlaying
    }

    /// Numpad 0 / ⇧Space: fill the RAM preview, then play it.
    public func cacheAndPlay() {
        preparePreviewRange()
        preview.cacheAndPlay()
        extras.isPlaying = true
    }

    public func stopPlayback() {
        preview.pause()
        extras.isPlaying = false
    }

    /// The engine plays the work area. For "Entire Composition", it previews a copy whose work area is
    /// the whole composition (the picture is the same, so cached frames stay valid); the next edit
    /// hands it the real project again.
    private func preparePreviewRange() {
        guard extras.previewRange == .wholeComposition, let id = activeCompositionID, let composition,
              composition.workArea != TimeRange(start: .zero, duration: composition.duration) else { return }
        var copy = project
        copy.updateComposition(id) { $0.workArea = TimeRange(start: .zero, duration: $0.duration) }
        preview.setProject(copy, compositionID: id, changes: .nothing)
    }

    public func setLooping(_ loops: Bool) {
        preview.loops = loops
        extras.loops = loops
    }

    public func setMuted(_ muted: Bool) {
        preview.isMuted = muted
        extras.isMuted = muted
    }

    public func setPreviewResolution(_ resolution: PreviewResolution) {
        preview.resolution = resolution
        extras.resolution = resolution
    }

    // MARK: Snapshot and frames

    /// The exact frame at the playhead as an image.
    public func currentFrameImage(scale: Double = 1) async throws -> CGImage {
        let frame = try await preview.frame(at: currentTime, scale: scale)
        guard let image = PixelBuffers.cgImage(from: frame.pixelBuffer) else { throw PhasmaError("The frame couldn't be read.") }
        return image
    }

    /// Composition ▸ Take Snapshot (⇧F5).
    public func takeSnapshot() async {
        do {
            let frame = try await preview.frame(at: currentTime)
            guard let image = PixelBuffers.cgImage(from: frame.pixelBuffer) else { throw PhasmaError("The frame couldn't be read.") }
            extras.snapshotFrame = frame
            extras.snapshot = image
            statusMessage = "Took a snapshot at \(timecode(currentTime)). Press F5 to show it."
        } catch {
            statusMessage = "\(error)"
        }
    }

    /// F5: shows or hides the snapshot in the viewer.
    public func toggleShowSnapshot() {
        guard extras.snapshot != nil else { return }
        extras.isShowingSnapshot.toggle()
    }

    /// Composition ▸ Save Frame As ▸ File: the exact frame at the playhead, full resolution, as PNG
    /// (or TIFF / JPEG by the extension), with the composition's background behind it.
    public func saveFrame(to url: URL) async throws {
        let image = try await currentFrameImage()
        let type: UTType = switch url.pathExtension.lowercased() {
        case "tif", "tiff": .tiff
        case "jpg", "jpeg": .jpeg
        default: .png
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw PhasmaError("Couldn't write “\(url.lastPathComponent)”.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw PhasmaError("Couldn't write “\(url.lastPathComponent)”.") }
        statusMessage = "Saved the frame as “\(url.lastPathComponent)”."
    }
}
