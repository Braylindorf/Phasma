// OWNER: Shell workstream (W8). The one place messages go: the last thing that happened or went wrong,
// background jobs with progress (imports, renders), problems with the frame on screen (offline media,
// expression errors, unsupported features) with a way to act on each, the memory in use, and (View ▸
// Show Playback Statistics) the live playback numbers.
import AppKit
import Darwin
import PhasmaCore
import PhasmaEngine
import SwiftUI

struct StatusBar: View {
    let session: EditorSession
    let observer: SessionObserver
    /// View ▸ Show Playback Statistics lives here (tests give their own).
    var settings: AppSettings = .shared
    @State private var showsProblems = false

    var body: some View {
        let extras = session.extras
        let queue = extras.renderQueue
        HStack(spacing: Theme.space3) {
            if let job = session.allJobs.first {
                ProgressView(value: job.progress).frame(width: 96).controlSize(.small)
                Text(job.title).lineLimit(1)
            } else if let rendering = queue.jobs.first(where: { $0.state == .rendering }) {
                ProgressView(value: rendering.progress).frame(width: 96).controlSize(.small)
                Text("Rendering “\(session.renderJobName(rendering))” — \(Int(rendering.progress * 100))%").lineLimit(1)
            } else {
                Text(session.statusMessage ?? "").lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: Theme.space2)
            if !extras.diagnostics.isEmpty {
                Button {
                    showsProblems.toggle()
                } label: {
                    HStack(spacing: Theme.space1) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                        Text(extras.diagnostics.count == 1 ? "1 problem" : "\(extras.diagnostics.count) problems")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Problems with the frame on screen")
                .popover(isPresented: $showsProblems, arrowEdge: .top) {
                    ProblemsList(session: session, diagnostics: extras.diagnostics) { showsProblems = false }
                }
            }
            if settings.showsPlaybackStatistics {
                // The live numbers, drawn by AppKit (they change every frame); caching and dropped
                // frames are part of its line, so the plain messages below give way to it.
                PlaybackStatisticsReadout(monitor: session.playbackStatisticsMonitor)
                    .frame(width: PlaybackStatisticsLabel.width)
            } else if extras.isCaching {
                Text("Caching the preview…").foregroundStyle(Theme.muted)
            } else if extras.droppedFrames > 0 && !extras.isPlaying {
                Text(extras.droppedFrames == 1 ? "1 frame dropped" : "\(extras.droppedFrames) frames dropped")
                    .foregroundStyle(Theme.muted)
                    .help("Frames the last playback showed late or skipped. Cache and Play (⇧Space) plays every frame.")
            }
            MemoryReadout(session: session)
        }
        .font(Theme.textLabel)
        .foregroundStyle(Theme.fg)
        .padding(.horizontal, Theme.space3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .top) { HLine() }
    }
}

/// Each problem in a sentence, with the layer it's on selectable.
private struct ProblemsList: View {
    let session: EditorSession
    let diagnostics: [PlanDiagnostic]
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space2) {
            Text("Problems with this frame").font(Theme.textHeading)
            ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, problem in
                HStack(alignment: .firstTextBaseline, spacing: Theme.space2) {
                    Image(systemName: symbol(problem.kind)).foregroundStyle(Theme.danger)
                    Text(problem.message).font(Theme.textBody).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.space2)
                    if let layerID = problem.layerID, session.composition?.layer(layerID) != nil {
                        Button("Select Layer") {
                            session.selectLayers([layerID])
                            dismiss()
                        }
                        .buttonStyle(PhasmaButtonStyle(.secondary))
                    }
                    if problem.kind == .missingMedia {
                        Button("Relink…") {
                            NSApp.sendAction(Command.relinkFootage.selector, to: nil, from: nil)
                            dismiss()
                        }
                        .buttonStyle(PhasmaButtonStyle(.secondary))
                    }
                }
            }
        }
        .padding(Theme.space4)
        .frame(width: 420)
    }

    private func symbol(_ kind: PlanDiagnostic.Kind) -> String {
        switch kind {
        case .missingMedia: "film.stack"
        case .unknownEffect: "questionmark.square.dashed"
        case .missingFont: "textformat"
        case .expressionError: "curlybraces"
        case .unsupported: "exclamationmark.circle"
        case .cycle: "arrow.triangle.2.circlepath"
        }
    }
}

/// The process's memory footprint and the preview cache's share, read when the bar updates (never on a timer).
private struct MemoryReadout: View {
    let session: EditorSession

    var body: some View {
        // Re-read whenever the status bar re-renders (a message, a job, a problem).
        let _ = session.statusMessage
        let _ = session.allJobs.count
        let footprint = Self.footprint()
        let cache = session.preview.cacheUsageBytes
        Text("Memory \(Format.bytes(footprint))" + (cache > 0 ? " · Cache \(Format.bytes(cache))" : ""))
            .font(Theme.textData)
            .foregroundStyle(Theme.muted)
            .help("Memory this app uses, and how much of it holds preview frames")
    }

    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }
}
