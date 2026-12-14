// OWNER: Shell workstream (W8). The small panels: Align (align and distribute to the selection or the
// composition), Info (the pixel under the pointer, live from the viewer, and the selected layer's in, out
// and duration), and Preview (transport, loop, mute, resolution, range, cache before playback, the
// cache's memory).
import AppKit
import PhasmaCore
import PhasmaEngine
import SwiftUI

struct AlignPanel: View {
    let session: EditorSession
    let state: WorkspaceState
    let facts: SelectionFacts

    var body: some View {
        let alignProblem = facts.selectedLayerCount == 0 ? CommandReason.noLayer : nil
        let distributeProblem = facts.selectedLayerCount < 3 ? "Select three or more layers to distribute." : nil
        ScrollView {
        VStack(alignment: .leading, spacing: Theme.space3) {
            HStack {
                Text("Align Layers to").font(Theme.textBody).foregroundStyle(Theme.muted)
                Picker("Align Layers to", selection: Binding(get: { state.alignTarget }, set: { state.alignTarget = $0 })) {
                    ForEach(AlignTarget.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
            }
            HStack(spacing: Theme.space1) {
                ForEach(AlignEdge.allCases, id: \.self) { edge in
                    IconButton(symbol: Self.alignSymbol(edge), help: "Align \(edge.title)", size: 30, disabledReason: alignProblem) {
                        session.align(edge, to: state.alignTarget)
                    }
                }
            }
            Text("Distribute Layers").font(Theme.textBody).foregroundStyle(Theme.muted)
            HStack(spacing: Theme.space1) {
                ForEach(AlignEdge.allCases, id: \.self) { edge in
                    IconButton(symbol: Self.distributeSymbol(edge), help: "Distribute \(edge.title)", size: 30, disabledReason: distributeProblem) {
                        session.distribute(edge)
                    }
                }
            }
        }
        .padding(Theme.space3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.surface)
    }

    static func alignSymbol(_ edge: AlignEdge) -> String {
        switch edge {
        case .left: "align.horizontal.left"
        case .horizontalCenter: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .verticalCenter: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }

    static func distributeSymbol(_ edge: AlignEdge) -> String {
        switch edge {
        case .left: "distribute.horizontal.left"
        case .horizontalCenter: "distribute.horizontal.center"
        case .right: "distribute.horizontal.right"
        case .top: "distribute.vertical.top"
        case .verticalCenter: "distribute.vertical.center"
        case .bottom: "distribute.vertical.bottom"
        }
    }
}

/// Info: an AppKit readout of the pixel under the pointer (it changes on every mouse move) above a
/// SwiftUI summary of the selected layer.
@MainActor
final class InfoPanelView: NSView {
    private let readout = NSTextField(labelWithString: "")
    private let host: NSHostingView<InfoSummary>
    private let swatch = NSView()

    init(session: EditorSession, facts: SelectionFacts, pointer: PointerReadout) {
        host = NSHostingView(rootView: InfoSummary(session: session, facts: facts))
        host.sizingOptions = []
        super.init(frame: .zero)
        wantsLayer = true
        readout.font = Theme.nsSmallDataFont
        readout.textColor = Theme.NS.fg
        readout.maximumNumberOfLines = 5
        readout.lineBreakMode = .byClipping
        readout.setAccessibilityLabel("Pixel under the pointer")
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = Theme.radiusSmall
        swatch.layer?.borderWidth = 1
        addSubview(swatch)
        addSubview(readout)
        addSubview(host)
        pointer.listen { [weak self] sample in self?.show(sample) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("InfoPanelView is created in code") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let pad = Theme.space3
        swatch.frame = NSRect(x: pad, y: pad, width: 28, height: 28)
        readout.frame = NSRect(x: pad + 40, y: pad - 2, width: max(bounds.width - pad * 2 - 40, 0), height: 76)
        host.frame = NSRect(x: 0, y: 92, width: bounds.width, height: max(bounds.height - 92, 0))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.NS.surface.cgColor(in: effectiveAppearance)
        swatch.layer?.borderColor = Theme.NS.lineStrong.cgColor(in: effectiveAppearance)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
    }

    private func show(_ sample: PointerReadout.Sample?) {
        guard let s = sample else {
            readout.stringValue = "R —\nG —\nB —\nA —\nX —  Y —"
            readout.textColor = Theme.NS.muted
            swatch.layer?.backgroundColor = NSColor.clear.cgColor
            return
        }
        readout.textColor = Theme.NS.fg
        readout.stringValue = String(format: "R %3d    %.3f\nG %3d    %.3f\nB %3d    %.3f\nA %3d    %.3f\nX %.0f  Y %.0f",
                                     s.red, Double(s.red) / 255, s.green, Double(s.green) / 255, s.blue, Double(s.blue) / 255,
                                     s.alpha, Double(s.alpha) / 255, s.position.x, s.position.y)
        swatch.layer?.backgroundColor = CGColor(srgbRed: CGFloat(s.red) / 255, green: CGFloat(s.green) / 255, blue: CGFloat(s.blue) / 255, alpha: 1)
    }
}

struct InfoSummary: View {
    let session: EditorSession
    let facts: SelectionFacts

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space1) {
            HLine()
            if let lead = facts.lead {
                Text(lead.count > 1 ? "\(lead.name) and \(lead.count - 1) more" : lead.name).font(Theme.textHeading).lineLimit(1).padding(.top, Theme.space2)
                Text(lead.kind).font(Theme.textLabel).foregroundStyle(Theme.muted)
                row("In", Format.timecode(lead.inPoint, rate: facts.frameRate))
                row("Out", Format.timecode(lead.outPoint - facts.frameRate.frameDuration, rate: facts.frameRate))
                row("Duration", Format.timecode(lead.outPoint - lead.inPoint, rate: facts.frameRate))
                if lead.stretch != 100 { row("Stretch", "\(Format.number(lead.stretch))%") }
            } else if let name = facts.compositionName {
                Text(name).font(Theme.textHeading).padding(.top, Theme.space2)
                row("Size", Format.size(facts.compositionSize))
                row("Frame rate", facts.frameRate.title)
            } else {
                Text("No composition open").font(Theme.textBody).foregroundStyle(Theme.muted).padding(.top, Theme.space2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.space3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.muted).frame(width: 72, alignment: .leading)
            Text(value).font(Theme.textData)
        }
        .font(Theme.textBody)
    }
}

/// The cache's memory under the Preview panel's controls: its own view, so the figure changing
/// re-renders this one line and not the panel's controls.
private struct CacheReadout: View {
    let extras: SessionExtras

    var body: some View {
        Text(extras.isCaching ? "Caching…" : "Cache \(extras.cacheBytes == 0 ? "empty" : Format.bytes(extras.cacheBytes))")
            .font(Theme.textData).foregroundStyle(Theme.muted)
            .help("Memory the preview cache holds now (Edit ▸ Purge ▸ All Memory empties it)")
    }
}

struct PreviewPanel: View {
    let session: EditorSession
    let facts: SelectionFacts

    var body: some View {
        let extras = session.extras
        let noComp = facts.compositionName == nil ? CommandReason.noComposition : nil
        ScrollView {
        VStack(alignment: .leading, spacing: Theme.space3) {
            HStack(spacing: Theme.space1) {
                IconButton(symbol: "backward.end.fill", help: "First frame (Home)", size: 30, disabledReason: noComp) { session.goToStart() }
                IconButton(symbol: "backward.frame.fill", help: "Previous frame (⌘←)", size: 30, disabledReason: noComp) { session.step(frames: -1) }
                IconButton(symbol: extras.isPlaying ? "stop.fill" : "play.fill", help: extras.isPlaying ? "Stop (Space)" : "Play (Space)",
                           isSelected: extras.isPlaying, size: 34, disabledReason: noComp) { session.togglePlayback() }
                IconButton(symbol: "forward.frame.fill", help: "Next frame (⌘→)", size: 30, disabledReason: noComp) { session.step(frames: 1) }
                IconButton(symbol: "forward.end.fill", help: "Last frame (End)", size: 30, disabledReason: noComp) { session.goToEnd() }
                Spacer(minLength: 0)
                IconButton(symbol: "repeat", help: extras.loops ? "Looping: on" : "Looping: off", isSelected: extras.loops, size: 30) {
                    session.setLooping(!extras.loops)
                }
                IconButton(symbol: extras.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", help: extras.isMuted ? "Sound: muted" : "Sound: on",
                           isSelected: extras.isMuted, size: 30) {
                    session.setMuted(!extras.isMuted)
                }
            }
            PanelRow(label: "Resolution", labelWidth: 96) {
                Picker("Resolution", selection: Binding(get: { extras.resolution }, set: { session.setPreviewResolution($0) })) {
                    ForEach(PreviewResolution.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
            }
            PanelRow(label: "Range", labelWidth: 96) {
                Picker("Range", selection: Binding(get: { extras.previewRange }, set: { extras.previewRange = $0 })) {
                    ForEach(PreviewRange.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
            }
            Toggle("Cache before playback", isOn: Binding(get: { extras.cachesBeforePlayback }, set: { extras.cachesBeforePlayback = $0 }))
                .toggleStyle(.checkbox)
                .font(Theme.textBody)
                .help("Fill the RAM preview before playing, so every frame plays in real time")
            HStack {
                Button("Cache and Play") { session.cacheAndPlay() }
                    .help("Fill the RAM preview, then play it (⇧Space or 0 on the numeric keypad)")
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .disabled(because: noComp)
                Spacer()
                CacheReadout(extras: extras)
            }
        }
        .padding(Theme.space3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.surface)
    }
}
