// OWNER: lead (contract). The public API and its documented meaning are fixed. The body is a simple
// stand-in (one frame at a time, pictures only): the Engine workstream replaces it with the real
// pipeline, and adds the render queue, image sequences and alpha output in its own files.
import Foundation
import PhasmaCore

/// Renders a composition to a movie file.
public enum Exporter {
    /// Exports `range` of a composition (nil = its work area) to `url`.
    ///
    /// Renders from a frozen copy of `project` (so editing can continue), from the original media, at
    /// full resolution, with motion blur, guide layers left out, exact source frames, the same
    /// picture the exact preview shows. Codecs without alpha get the composition's background colour
    /// behind the picture; ProRes 4444 keeps transparency. Writes to a temporary file beside `url`
    /// and moves it into place only when the export finishes, so a failed or cancelled export leaves
    /// whatever was at `url` untouched. Reports progress through `context` and stops promptly when it
    /// is cancelled, throwing `CancellationError`. Never opens a sound device.
    public static func export(compositionID: UUID, project: Project, range: TimeRange? = nil, settings: ExportSettings,
                              to url: URL, services: EngineServices, context: WorkContext = WorkContext()) async throws {
        try await export(compositionID: compositionID, project: project, range: range,
                         settings: RenderSettings(movie: settings), to: url, services: services, context: context)
    }
}
