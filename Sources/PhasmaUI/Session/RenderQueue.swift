// OWNER: Interface workstream (A1; from the Shell's W8). The render queue is the engine's
// (`PhasmaEngine.RenderQueue`: frozen jobs rendered one after another through the export pipeline, with
// progress, state and errors). What the interface adds on top: adding the active composition with a
// range, describing a job's output in words, the AE-style controls the panel needs (checking a job in
// or out, stopping, duplicating, changing a queued job's settings or destination), and the formats
// `RenderSettings` can deliver.
import Foundation
import Observation
import PhasmaCore
import PhasmaEngine
import UniformTypeIdentifiers

/// Which part of the composition a job renders.
public enum RenderRange: Hashable, Sendable {
    case workArea
    case wholeComposition
    case custom(TimeRange)

    /// The composition time range this covers.
    public func timeRange(in composition: Composition) -> TimeRange {
        switch self {
        case .workArea: composition.workArea
        case .wholeComposition: TimeRange(start: .zero, duration: composition.duration)
        case .custom(let range): range
        }
    }
}

extension RenderJob.State {
    public var title: String {
        switch self {
        case .queued: "Queued"
        case .rendering: "Rendering"
        case .paused: "Paused"
        case .completed: "Done"
        case .cancelled: "Not queued"
        case .failed: "Failed"
        }
    }

    /// Checked in the queue: Render takes it.
    public var isQueued: Bool { self == .queued || self == .rendering || self == .paused }
}

extension EditorSession {
    /// Composition ▸ Add to Render Queue: a frozen copy of the project as it is now, its range made
    /// explicit, to `destination`. Returns the job's id.
    @discardableResult
    public func addToRenderQueue(_ compositionID: UUID, range: RenderRange = .workArea, settings: RenderSettings = RenderSettings(),
                                 to destination: URL) -> UUID? {
        guard let composition = project.composition(compositionID) else { return nil }
        return extras.renderQueue.add(compositionID: compositionID, project: project, range: range.timeRange(in: composition),
                                      settings: settings, to: destination)
    }

    /// Changes a job that isn't rendering: it is frozen again from the project as it is now, keeping its
    /// place in the queue. Returns the job's new id.
    @discardableResult
    public func updateRenderJob(_ id: UUID, settings: RenderSettings? = nil, destination: URL? = nil, range: RenderRange? = nil) -> UUID? {
        let queue = extras.renderQueue
        guard let index = queue.jobs.firstIndex(where: { $0.id == id }), queue.jobs[index].state != .rendering else { return nil }
        let job = queue.jobs[index]
        guard let composition = project.composition(job.compositionID) else { return nil }
        let newSettings = settings ?? job.settings
        var url = destination ?? job.destination
        if destination == nil, newSettings.fileExtension != job.settings.fileExtension {
            url = url.deletingPathExtension().appendingPathExtension(newSettings.fileExtension)
        }
        let timeRange = range?.timeRange(in: composition) ?? job.range
        queue.remove(id)
        let made = queue.add(compositionID: job.compositionID, project: project, range: timeRange, settings: newSettings, to: url)
        queue.move(made, to: index)
        return made
    }

    /// A copy of a job right after it, saving beside it under a new name.
    @discardableResult
    public func duplicateRenderJob(_ id: UUID) -> UUID? {
        let queue = extras.renderQueue
        guard let index = queue.jobs.firstIndex(where: { $0.id == id }) else { return nil }
        let job = queue.jobs[index]
        guard project.composition(job.compositionID) != nil else { return nil }
        let made = queue.add(compositionID: job.compositionID, project: project, range: job.range, settings: job.settings,
                             to: PhasmaEngine.RenderQueue.numbered(job.destination))
        queue.move(made, to: index + 1)
        return made
    }

    /// The composition a job renders, by name.
    public func renderJobName(_ job: RenderJob) -> String { project.composition(job.compositionID)?.name ?? "Deleted composition" }
}

extension PhasmaEngine.RenderQueue {
    /// Checks a job in (it renders on Render) or out (it stays in the list, skipped).
    public func setQueued(_ id: UUID, _ queued: Bool) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if queued { if [.cancelled, .failed].contains(job.state) { retry(id) } }
        else if job.state.isQueued { cancel(id) }
    }

    /// Render: every checked job in order.
    public func render() { start() }

    /// Stop: the job rendering now is stopped (left unchecked); the rest stay queued for the next Render.
    public func stop() {
        let rendering = jobs.first { $0.state == .rendering }?.id
        pause()
        if let rendering { cancel(rendering) }
    }

    public var isRendering: Bool { jobs.contains { $0.state == .rendering } }

    public var renderProblem: String? {
        if isRendering { return "The queue is already rendering." }
        return jobs.contains { $0.state == .queued || $0.state == .paused } ? nil : "Add a composition to the queue first (⌘M)."
    }

    /// Waits until no job is rendering and none is waiting to (tests and diagnostics; a condition, not a delay).
    public func waitUntilIdle() async {
        while isRunning || isRendering { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// `url`, or "Name 2.ext" … when a file is already there.
    static func numberedIfExists(_ url: URL) -> URL {
        FileManager.default.fileExists(atPath: url.path) ? numbered(url) : url
    }

    static func numbered(_ url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let folder = url.deletingLastPathComponent()
        var n = 2
        var candidate = folder.appending(path: "\(base) \(n).\(ext)")
        while FileManager.default.fileExists(atPath: candidate.path) {
            n += 1
            candidate = folder.appending(path: "\(base) \(n).\(ext)")
        }
        return candidate
    }
}

// MARK: - What a delivery is, in words

extension RenderSettings {
    /// The kinds of delivery the Output Settings dialog offers.
    public enum Kind: String, CaseIterable, Sendable {
        case movie, imageSequence, still, gif, audio

        public var title: String {
            switch self {
            case .movie: "Movie"
            case .imageSequence: "Image Sequence"
            case .still: "Still of the Current Frame"
            case .gif: "Animated GIF"
            case .audio: "Sound Only"
            }
        }
    }

    public var kind: Kind {
        switch destination {
        case .movie: .movie
        case .imageSequence: .imageSequence
        case .still: .still
        case .gif: .gif
        case .audio: .audio
        }
    }

    /// The image format of a sequence or still.
    public var imageFormat: ImageFormat? {
        switch destination {
        case .imageSequence(let format), .still(let format): format
        default: nil
        }
    }

    /// What the file (or, for a sequence, each file) is named with.
    public var fileExtension: String {
        switch destination {
        case .movie: movie.container.rawValue
        case .imageSequence(let format), .still(let format): format.fileExtension
        case .gif: "gif"
        case .audio(let format): format == .wav ? "wav" : (format == .aiff ? "aiff" : "m4a")
        }
    }

    public var contentType: UTType { UTType(filenameExtension: fileExtension) ?? .data }

    /// True when the output keeps transparency (no background is filled in).
    public var keepsAlpha: Bool {
        switch destination {
        case .movie: movie.videoCodec == .proRes4444
        case .imageSequence(let format), .still(let format): format != .jpeg
        case .gif, .audio: false
        }
    }

    /// One line describing the output ("ProRes 4444 with Alpha in MOV, 1920 × 1080, 30 fps").
    public func summary(compositionSize: PixelSize, frameRate: FrameRate) -> String {
        let size: PixelSize = switch resolution {
        case .full: movie.size ?? compositionSize
        case .half: PixelSize(width: max(compositionSize.width / 2, 1), height: max(compositionSize.height / 2, 1))
        case .custom(let custom): custom
        }
        let rate = movie.frameRate ?? frameRate
        let picture = "\(size.width) × \(size.height), \(rate.title)"
        switch destination {
        case .movie: return "\(movie.videoCodec.title) in \(movie.container.rawValue.uppercased()), \(picture)\(movie.includeAudio ? ", with sound" : "")"
        case .imageSequence(let format): return "\(format.title) sequence, \(picture)"
        case .still(let format): return "\(format.title) still, \(size.width) × \(size.height)"
        case .gif: return "Animated GIF, \(picture)"
        case .audio(let format): return "\(format.title) sound"
        }
    }
}

extension RenderSettings.ImageFormat {
    public var title: String {
        switch self {
        case .png8: "PNG 8-bit"
        case .png16: "PNG 16-bit"
        case .tiff: "TIFF"
        case .jpeg: "JPEG"
        case .openEXR: "OpenEXR"
        }
    }

    public static let all: [Self] = [.png8, .png16, .tiff, .jpeg, .openEXR]
}

extension RenderSettings.AudioFormat {
    public var title: String {
        switch self {
        case .wav: "WAVE"
        case .aiff: "AIFF"
        case .aac: "AAC"
        }
    }

    public static let all: [Self] = [.wav, .aiff, .aac]
}

extension VideoCodec {
    public var title: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .hevc10: "HEVC 10-bit"
        case .proRes422: "ProRes 422"
        case .proRes422HQ: "ProRes 422 HQ"
        case .proRes422LT: "ProRes 422 LT"
        case .proRes422Proxy: "ProRes 422 Proxy"
        case .proRes4444: "ProRes 4444 with Alpha"
        }
    }

    /// The containers this codec can be written to.
    public var containers: [ContainerFormat] {
        switch self {
        case .h264, .hevc, .hevc10: [.mp4, .mov]
        default: [.mov]
        }
    }
}

extension FrameRate {
    /// "29.97 fps", "30 fps".
    public var title: String {
        let value = fps
        return value == value.rounded() ? "\(Int(value)) fps" : String(format: "%.3g fps", value)
    }
}
