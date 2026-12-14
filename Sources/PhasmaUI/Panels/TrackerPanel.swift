// OWNER: Authoring workstream (B2). The Tracker panel (Window ▸ Tracker): Track Motion on the selected
// movie layer puts a region in the viewer to place; Analyze follows it (progress here and in the status
// area, Stop to cancel); Apply makes a null that follows the track; Reset forgets it. The region's numbers
// can be typed here as well as dragged in the viewer. Reads only `session.tracking` and the selection,
// which change per command, never per frame.
import AppKit
import PhasmaCore
import SwiftUI

struct TrackerPanel: View {
    let session: EditorSession

    var body: some View {
        let tracking = session.tracking
        let layer = tracking.layerID.flatMap { session.composition?.layer($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.space3) {
                HStack(spacing: Theme.space2) {
                    Button("Track Motion") { session.perform(.trackMotion) }
                        .buttonStyle(PhasmaButtonStyle(tracking.layerID == nil ? .primary : .secondary))
                        .disabled(session.trackMotionProblem != nil)
                        .help(session.trackMotionProblem ?? "Track the selected movie layer: place the region in the viewer")
                    Spacer(minLength: 0)
                    Button("Reset") { session.resetTracking() }
                        .buttonStyle(PhasmaButtonStyle(.ghost))
                        .disabled(because: tracking == TrackingState() ? "The tracker isn't in use." : nil)
                }
                PanelRow(label: "Layer", labelWidth: 64) {
                    Text(layer?.name ?? "None").font(Theme.textBody).foregroundStyle(layer == nil ? Theme.muted : Theme.fg).lineLimit(1)
                }
                if tracking.region != nil {
                    regionFields(tracking)
                }
                HStack(spacing: Theme.space2) {
                    if tracking.progress != nil {
                        Button("Stop") { session.cancelTrackAnalysis() }
                            .buttonStyle(PhasmaButtonStyle(.secondary))
                            .help("Stop the analysis")
                    } else {
                        Button("Analyze") { session.analyzeTrack() }
                            .buttonStyle(PhasmaButtonStyle(.primary))
                            .disabled(session.analyzeTrackProblem != nil)
                            .help(session.analyzeTrackProblem ?? "Follow the region forward and backward from the playhead through the layer")
                    }
                    Button("Apply") { session.applyTrack() }
                        .buttonStyle(PhasmaButtonStyle(.secondary))
                        .disabled(session.applyTrackProblem != nil)
                        .help(session.applyTrackProblem ?? "Add a null whose Position follows the track")
                }
                if let progress = tracking.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Tracking progress")
                        .accessibilityValue("\(Int(progress * 100)) percent")
                }
                summary(tracking)
            }
            .padding(Theme.space3)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.surface)
    }

    @ViewBuilder private func summary(_ tracking: TrackingState) -> some View {
        if tracking.progress == nil, !tracking.path.isEmpty {
            Text("Tracked \(tracking.path.count) \(tracking.path.count == 1 ? "frame" : "frames").")
                .font(Theme.textBody).foregroundStyle(Theme.fg)
        }
        if let loss = tracking.lossReason {
            Text(loss).font(Theme.textBody).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        if tracking.layerID == nil {
            Text("Select a movie layer and click Track Motion. Place the region over a detail that stays in view, then click Analyze.")
                .font(Theme.textBody).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        } else if tracking.isChoosingRegion {
            Text("Drag the region in the viewer, or type its place here.")
                .font(Theme.textBody).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func regionFields(_ tracking: TrackingState) -> some View {
        VStack(alignment: .leading, spacing: Theme.space1) {
            PanelRow(label: "Region", labelWidth: 64) {
                number("X", \.x)
                number("Y", \.y)
            }
            PanelRow(label: "Size", labelWidth: 64) {
                number("Width", \.width)
                number("Height", \.height)
            }
        }
        .disabled(tracking.progress != nil)
    }

    /// A field for one of the region's numbers, in the layer's pixels.
    private func number(_ label: String, _ key: WritableKeyPath<Rect, Double>) -> some View {
        TextField(label, value: Binding(get: { session.tracking.region?[keyPath: key] ?? 0 }, set: { value in
            guard var region = session.tracking.region, value.isFinite else { return }
            region[keyPath: key] = key == \Rect.width || key == \Rect.height ? max(value, 4) : value
            session.tracking.region = region
        }), format: .number.precision(.fractionLength(0...1)))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .frame(width: 64)
            .accessibilityLabel("Region \(label)")
    }
}
