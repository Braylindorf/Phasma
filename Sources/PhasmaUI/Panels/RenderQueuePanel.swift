// OWNER: Interface workstream (A1; from the Shell's W8). The Render Queue (the engine's queue): each job's composition, range, output settings,
// destination, progress, state and error; add (⌘M), duplicate, remove, reorder, render, pause, stop,
// reveal in Finder, and the output settings dialog for a job.
import AppKit
import PhasmaCore
import PhasmaEngine
import SwiftUI

struct RenderQueuePanel: View {
    let session: EditorSession
    let state: WorkspaceState
    let actions: WorkspaceActions
    @State private var selection: UUID?

    var body: some View {
        let queue = session.extras.renderQueue
        VStack(spacing: 0) {
            HStack(spacing: Theme.space2) {
                Button("Render") { queue.render() }
                    .buttonStyle(PhasmaButtonStyle(.primary))
                    .disabled(because: queue.renderProblem)
                Button("Pause") { queue.pause() }
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .disabled(because: queue.isRendering ? nil : "Nothing is rendering.")
                    .help("Stops the job rendering now; it starts again on Render.")
                Button("Stop") { queue.stop() }
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .disabled(because: queue.isRendering ? nil : "Nothing is rendering.")
                Spacer()
                IconButton(symbol: "plus", help: "Add the active composition (⌘M)", disabledReason: session.activeCompositionID == nil ? CommandReason.noComposition : nil) {
                    actions.perform(.addToRenderQueue)
                }
                IconButton(symbol: "plus.square.on.square", help: "Duplicate", disabledReason: selection == nil ? "Select a job first." : nil) {
                    if let selection { session.duplicateRenderJob(selection) }
                }
                IconButton(symbol: "arrow.up", help: "Move up", disabledReason: moveProblem(queue, up: true)) { move(queue, by: -1) }
                IconButton(symbol: "arrow.down", help: "Move down", disabledReason: moveProblem(queue, up: false)) { move(queue, by: 1) }
                IconButton(symbol: "trash", help: "Remove", disabledReason: selection == nil ? "Select a job first." : nil) {
                    if let selection { queue.remove(selection) }
                }
            }
            .padding(.horizontal, Theme.space3)
            .frame(height: Theme.barHeight)
            HLine()
            if queue.jobs.isEmpty {
                EmptyState(symbol: "film.stack", title: "The render queue is empty",
                           detail: "Choose Composition ▸ Add to Render Queue (⌘M) to render the active composition.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(queue.jobs.enumerated()), id: \.element.id) { index, job in
                            jobRow(job, index: index, queue: queue)
                            HLine()
                        }
                    }
                }
            }
        }
        .background(Theme.surface)
    }

    private func jobRow(_ job: RenderJob, index: Int, queue: PhasmaEngine.RenderQueue) -> some View {
        Button {
            selection = job.id
        } label: {
            HStack(alignment: .center, spacing: Theme.space3) {
                Toggle("", isOn: Binding(get: { job.state.isQueued }, set: { queue.setQueued(job.id, $0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(job.state == .rendering || job.state == .completed)
                    .help(job.state == .completed ? "Already rendered" : "Render this job")
                Text("\(index + 1)").font(Theme.textData).foregroundStyle(Theme.muted).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.renderJobName(job)).font(Theme.textHeading).lineLimit(1)
                    Text("\(rangeText(job)) · \(summary(job))").font(Theme.textLabel).foregroundStyle(Theme.muted).lineLimit(1)
                    Button {
                        actions.chooseDestination(for: job.id)
                    } label: {
                        Text((job.destination.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath).font(Theme.textLabel).foregroundStyle(Theme.accent)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .disabled(job.state == .rendering)
                    .help("Change where it's saved")
                    if let error = job.error {
                        Text(error).font(Theme.textLabel).foregroundStyle(Theme.danger).lineLimit(2)
                    }
                }
                Spacer(minLength: Theme.space2)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(stateText(job)).font(Theme.textLabel).foregroundStyle(job.state == .failed ? Theme.danger : Theme.fg)
                    if job.state == .rendering || job.state == .completed {
                        ProgressView(value: job.progress).frame(width: 120).controlSize(.small)
                    }
                }
                Button("Output…") { state.dialog = .outputSettings(job.id) }
                    .buttonStyle(PhasmaButtonStyle(.ghost))
                    .disabled(because: job.state == .rendering ? "It's rendering." : nil)
                if job.state == .completed {
                    IconButton(symbol: "magnifyingglass", help: "Reveal in Finder") { actions.revealInFinder(job.destination) }
                }
            }
            .padding(.horizontal, Theme.space3)
            .padding(.vertical, Theme.space2)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(isSelected: selection == job.id))
        .contextMenu {
            Button("Output Settings…") { state.dialog = .outputSettings(job.id) }
            Button("Duplicate") { session.duplicateRenderJob(job.id) }
            Button("Reveal in Finder") { actions.revealInFinder(job.destination) }.disabled(job.state != .completed)
            Divider()
            Button("Remove") { queue.remove(job.id) }
        }
    }

    private func composition(_ job: RenderJob) -> Composition? { session.project.composition(job.compositionID) }

    private func rangeText(_ job: RenderJob) -> String {
        let rate = job.settings.movie.frameRate ?? composition(job)?.frameRate ?? .fps30
        guard let range = job.range ?? composition(job)?.workArea else { return "" }
        return "\(Format.timecode(range.start, rate: rate)) – \(Format.timecode(range.end, rate: rate))"
    }

    private func summary(_ job: RenderJob) -> String {
        job.settings.summary(compositionSize: composition(job)?.size ?? .hd1080, frameRate: composition(job)?.frameRate ?? .fps30)
    }

    private func stateText(_ job: RenderJob) -> String {
        switch job.state {
        case .rendering: "Rendering \(Int(job.progress * 100))%"
        default: job.state.title
        }
    }

    private func moveProblem(_ queue: PhasmaEngine.RenderQueue, up: Bool) -> String? {
        guard let selection, let index = queue.jobs.firstIndex(where: { $0.id == selection }) else { return "Select a job first." }
        return up ? (index == 0 ? "It's already first." : nil) : (index == queue.jobs.count - 1 ? "It's already last." : nil)
    }

    private func move(_ queue: PhasmaEngine.RenderQueue, by step: Int) {
        guard let selection, let index = queue.jobs.firstIndex(where: { $0.id == selection }) else { return }
        queue.move(selection, to: index + step)
    }
}
