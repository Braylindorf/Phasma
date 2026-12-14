// OWNER: Shell workstream (W8). Every sheet: composition settings (with presets), solid settings,
// interpret footage, time stretch, go to time, keyframe velocity and interpolation, pre-compose, sequence
// layers, paste attributes, rename, expression, save animation preset, and a render job's output
// settings. Each edits a draft and commits it as one undo step on its primary button.
import AppKit
import PhasmaCore
import PhasmaEngine
import SwiftUI

@MainActor
enum Dialogs {
    static func view(for dialog: WorkspaceDialog, session: EditorSession, state: WorkspaceState, close: @escaping () -> Void) -> AnyView {
        switch dialog {
        case .newComposition:
            return AnyView(CompositionSettingsDialog(session: session, compositionID: nil, settings: session.defaultCompositionSettings, close: close))
        case .compositionSettings(let id):
            guard let composition = session.project.composition(id) else { return AnyView(EmptyView()) }
            return AnyView(CompositionSettingsDialog(session: session, compositionID: id, settings: CompositionSettings(composition), close: close))
        case .solidSettings(let layerID): return AnyView(SolidSettingsDialog(session: session, layerID: layerID, close: close))
        case .interpretFootage(let id): return AnyView(InterpretFootageDialog(session: session, assetID: id, close: close))
        case .timeStretch: return AnyView(TimeStretchDialog(session: session, close: close))
        case .goToTime: return AnyView(GoToTimeDialog(session: session, close: close))
        case .keyframeVelocity: return AnyView(KeyframeVelocityDialog(session: session, close: close))
        case .keyframeInterpolation: return AnyView(KeyframeInterpolationDialog(session: session, close: close))
        case .precompose: return AnyView(PrecomposeDialog(session: session, close: close))
        case .sequenceLayers: return AnyView(SequenceLayersDialog(session: session, close: close))
        case .pasteAttributes: return AnyView(PasteAttributesDialog(session: session, close: close))
        case .renameLayer(let id):
            return AnyView(RenameDialog(title: "Rename Layer", name: session.composition?.layer(id)?.name ?? "", close: close) { session.renameLayer(id, to: $0) })
        case .renameItem(let id):
            return AnyView(RenameDialog(title: "Rename", name: session.itemName(id) ?? "", close: close) { session.renameItem(id, to: $0) })
        case .newFolder:
            return AnyView(RenameDialog(title: "New Folder", name: "Untitled", primary: "Create", close: close) { session.newFolder(named: $0) })
        case .expression: return AnyView(ExpressionDialog(session: session, close: close))
        case .savePreset: return AnyView(SavePresetDialog(session: session, close: close))
        case .outputSettings(let id): return AnyView(OutputSettingsDialog(session: session, jobID: id, close: close))
        }
    }
}

// MARK: - Composition settings

/// A composition preset: size, frame rate (After Effects' list, trimmed to what people use).
struct CompositionPreset: Hashable, Identifiable {
    var name: String
    var size: PixelSize
    var rate: FrameRate
    var id: String { name }

    static let all: [CompositionPreset] = [
        CompositionPreset(name: "HD 1080 29.97", size: .hd1080, rate: .fps29_97),
        CompositionPreset(name: "HD 1080 25", size: .hd1080, rate: .fps25),
        CompositionPreset(name: "HD 1080 24", size: .hd1080, rate: .fps24),
        CompositionPreset(name: "HD 1080 23.976", size: .hd1080, rate: .fps23_976),
        CompositionPreset(name: "HD 1080 30", size: .hd1080, rate: .fps30),
        CompositionPreset(name: "HD 1080 60", size: .hd1080, rate: .fps60),
        CompositionPreset(name: "HD 720 29.97", size: PixelSize(width: 1280, height: 720), rate: .fps29_97),
        CompositionPreset(name: "UHD 2160 29.97", size: .uhd4K, rate: .fps29_97),
        CompositionPreset(name: "UHD 2160 24", size: .uhd4K, rate: .fps24),
        CompositionPreset(name: "Cinema 4K 24", size: PixelSize(width: 4096, height: 2160), rate: .fps24),
        CompositionPreset(name: "Social Square 1080", size: PixelSize(width: 1080, height: 1080), rate: .fps30),
        CompositionPreset(name: "Social Vertical 1080 × 1920", size: PixelSize(width: 1080, height: 1920), rate: .fps30),
        CompositionPreset(name: "Social 4:5 1080 × 1350", size: PixelSize(width: 1080, height: 1350), rate: .fps30),
    ]

    static func matching(_ size: PixelSize, _ rate: FrameRate) -> CompositionPreset? { all.first { $0.size == size && $0.rate == rate } }
}

struct CompositionSettingsDialog: View {
    let session: EditorSession
    let compositionID: UUID?
    @State var settings: CompositionSettings
    let close: () -> Void
    @State private var lockAspect = true
    @State private var showsAdvanced = false

    var body: some View {
        DialogFrame(title: compositionID == nil ? "New Composition" : "Composition Settings", primary: compositionID == nil ? "Create" : "OK",
                    disabledReason: settings.problem, width: 520, onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormRow(label: "Name") { TextField("Name", text: $settings.name).textFieldStyle(.roundedBorder).frame(width: 280) }
                FormRow(label: "Preset") {
                    Picker("Preset", selection: Binding(get: { CompositionPreset.matching(settings.size, settings.frameRate)?.name ?? "Custom" }, set: { name in
                        guard let preset = CompositionPreset.all.first(where: { $0.name == name }) else { return }
                        settings.size = preset.size
                        settings.frameRate = preset.rate
                    })) {
                        Text("Custom").tag("Custom")
                        ForEach(CompositionPreset.all) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden().fixedSize()
                }
                FormRow(label: "Size") {
                    NumberField(title: "Width", value: Binding(get: { Double(settings.size.width) }, set: { setWidth(Int($0)) }), unit: "×")
                    NumberField(title: "Height", value: Binding(get: { Double(settings.size.height) }, set: { setHeight(Int($0)) }), unit: "px")
                    Toggle("Lock aspect ratio", isOn: $lockAspect).toggleStyle(.checkbox).font(Theme.textLabel)
                }
                FormRow(label: "Frame rate") {
                    Picker("Frame rate", selection: $settings.frameRate) {
                        ForEach(FrameRate.common, id: \.self) { Text($0.title).tag($0) }
                        if !FrameRate.common.contains(settings.frameRate) { Text(settings.frameRate.title).tag(settings.frameRate) }
                    }
                    .labelsHidden().fixedSize()
                }
                FormRow(label: "Duration") {
                    TimecodeField(title: "Duration", time: $settings.duration, rate: settings.frameRate)
                    Text("hours:minutes:seconds:frames").font(Theme.textLabel).foregroundStyle(Theme.muted)
                }
                FormRow(label: "Background") {
                    ColorWell(color: settings.backgroundColor) { settings.backgroundColor = $0 }.frame(width: 44, height: 22)
                    Text("Shown behind the layers; not part of the picture").font(Theme.textLabel).foregroundStyle(Theme.muted)
                }
                DisclosureGroup("Motion blur and blending", isExpanded: $showsAdvanced) {
                    VStack(alignment: .leading, spacing: Theme.space2) {
                        FormRow(label: "Motion blur") { Toggle("Enabled", isOn: $settings.motionBlurEnabled).toggleStyle(.checkbox) }
                        FormRow(label: "Shutter angle") { NumberField(title: "Shutter angle", value: $settings.motionBlur.shutterAngle, unit: "°") }
                        FormRow(label: "Shutter phase") { NumberField(title: "Shutter phase", value: $settings.motionBlur.shutterPhase, unit: "°") }
                        FormRow(label: "Samples") {
                            NumberField(title: "Samples per frame", value: Binding(get: { Double(settings.motionBlur.samplesPerFrame) },
                                                                                  set: { settings.motionBlur.samplesPerFrame = min(max(Int($0), 2), 64) }))
                        }
                        FormRow(label: "Blend colors") {
                            Picker("Blend colors", selection: $settings.blendDomain) {
                                Text("Display (After Effects' default)").tag(BlendDomain.display)
                                Text("Linear light").tag(BlendDomain.linear)
                            }.labelsHidden().fixedSize()
                        }
                    }
                    .padding(.top, Theme.space2)
                }
                .font(Theme.textBody)
            }
        }
    }

    private func setWidth(_ width: Int) {
        let aspect = settings.size.aspectRatio
        settings.size.width = max(width, 1)
        if lockAspect { settings.size.height = max(Int((Double(settings.size.width) / aspect).rounded()), 1) }
    }

    private func setHeight(_ height: Int) {
        let aspect = settings.size.aspectRatio
        settings.size.height = max(height, 1)
        if lockAspect { settings.size.width = max(Int((Double(settings.size.height) * aspect).rounded()), 1) }
    }

    private func commit() {
        if let compositionID { session.applyCompositionSettings(settings, to: compositionID) } else { session.newComposition(settings) }
        close()
    }
}

// MARK: - Solid settings

struct SolidSettingsDialog: View {
    let session: EditorSession
    let layerID: UUID?
    let close: () -> Void
    @State private var settings: SolidSettings

    init(session: EditorSession, layerID: UUID?, close: @escaping () -> Void) {
        self.session = session
        self.layerID = layerID
        self.close = close
        if let layerID, let layer = session.composition?.layer(layerID), case .solid(let solid) = layer.source {
            _settings = State(initialValue: SolidSettings(name: layer.name, size: solid.size, color: solid.color))
        } else {
            _settings = State(initialValue: session.defaultSolidSettings())
        }
    }

    var body: some View {
        DialogFrame(title: layerID == nil ? "Solid Settings" : "Solid Settings", primary: layerID == nil ? "Create" : "OK",
                    disabledReason: settings.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give the solid a name." : (settings.size.isEmpty ? "The size can't be zero." : nil),
                    onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormRow(label: "Name") { TextField("Name", text: $settings.name).textFieldStyle(.roundedBorder).frame(width: 240) }
                FormRow(label: "Size") {
                    NumberField(title: "Width", value: Binding(get: { Double(settings.size.width) }, set: { settings.size.width = max(Int($0), 1) }), unit: "×")
                    NumberField(title: "Height", value: Binding(get: { Double(settings.size.height) }, set: { settings.size.height = max(Int($0), 1) }), unit: "px")
                }
                FormRow(label: "") {
                    Button("Make Comp Size") { if let size = session.composition?.size { settings.size = size } }
                        .buttonStyle(PhasmaButtonStyle(.secondary))
                }
                FormRow(label: "Color") { ColorWell(color: settings.color) { settings.color = $0 }.frame(width: 44, height: 22) }
            }
        }
    }

    private func commit() {
        if let layerID {
            let settings = settings
            session.editComposition("Solid Settings") { comp in
                comp.updateLayer(layerID) { layer in
                    layer.name = settings.name
                    layer.source = .solid(SolidSource(color: settings.color, size: settings.size))
                }
            }
        } else {
            session.newSolid(settings)
        }
        close()
    }
}

// MARK: - Interpret footage

struct InterpretFootageDialog: View {
    let session: EditorSession
    let assetID: UUID
    let close: () -> Void

    enum AlphaChoice: Hashable { case automatic, ignore, straight, premultiplied }

    @State private var useFileRate = true
    @State private var rate = FrameRate.fps30
    @State private var alpha = AlphaChoice.automatic
    @State private var matte = RGBAColor(red: 0, green: 0, blue: 0)
    @State private var loops = 1
    /// Nil = as in the file.
    @State private var primaries: ColorPrimaries?
    @State private var transfer: TransferFunction?

    var body: some View {
        let asset = session.project.asset(assetID)
        DialogFrame(title: "Interpret Footage", primary: "OK", disabledReason: asset?.info.video == nil ? "This file has no picture." : nil,
                    onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                Text(asset?.name ?? "").font(Theme.textHeading).lineLimit(1)
                FormSection(title: "Alpha") {
                    Picker("Alpha", selection: $alpha) {
                        Text("As the file says (\(asset?.info.video?.hasAlpha == true ? "has alpha" : "no alpha"))").tag(AlphaChoice.automatic)
                        Text("Ignore").tag(AlphaChoice.ignore)
                        Text("Straight – unmatted").tag(AlphaChoice.straight)
                        Text("Premultiplied – matted with color:").tag(AlphaChoice.premultiplied)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    ColorWell(color: matte, supportsAlpha: false) { matte = $0 }
                        .frame(width: 44, height: 20)
                        .padding(.leading, Theme.space5)
                        .disabled(alpha != .premultiplied)
                        .help(alpha == .premultiplied ? "The color the file's colors were matted over" : "Choose Premultiplied to set the matte color.")
                }
                FormSection(title: "Frame Rate") {
                    Picker("Frame rate", selection: $useFileRate) {
                        Text("Use the file's (\(asset?.info.video?.frameRate.title ?? "—"))").tag(true)
                        Text("Assume this frame rate:").tag(false)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    Picker("Assumed rate", selection: $rate) { ForEach(FrameRate.common, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().disabled(useFileRate).padding(.leading, Theme.space5)
                }
                FormSection(title: "Other Options") {
                    Stepper(value: $loops, in: 1...999) { Text("Loop \(loops) \(loops == 1 ? "time" : "times")").monospacedDigit() }
                        .help("How many times the footage plays through before it ends")
                }
                FormSection(title: "Color") {
                    let file = asset?.info.video?.color
                    FormRow(label: "Color Primaries", labelWidth: 110) {
                        Picker("Color Primaries", selection: $primaries) {
                            Text("As in the file (\(file.map { InterpretFootageDialog.title($0.primaries) } ?? "—"))").tag(ColorPrimaries?.none)
                            Divider()
                            ForEach(InterpretFootageDialog.primariesChoices, id: \.self) { Text(InterpretFootageDialog.title($0)).tag(Optional($0)) }
                        }.labelsHidden().fixedSize()
                        .help("Read the picture with these primaries when the file's tag is wrong or missing")
                    }
                    FormRow(label: "Transfer Function", labelWidth: 110) {
                        Picker("Transfer Function", selection: $transfer) {
                            Text("As in the file (\(file.map { InterpretFootageDialog.title($0.transfer) } ?? "—"))").tag(TransferFunction?.none)
                            Divider()
                            ForEach(InterpretFootageDialog.transferChoices, id: \.self) { Text(InterpretFootageDialog.title($0)).tag(Optional($0)) }
                        }.labelsHidden().fixedSize()
                        .help("Read the picture with this transfer function when the file's tag is wrong or missing")
                    }
                }
            }
        }
        .onAppear {
            guard let asset, let video = asset.info.video else { return }
            let reading = asset.interpretation
            useFileRate = reading.frameRate == nil
            rate = reading.frameRate ?? video.frameRate
            loops = reading.loopCount
            switch reading.alpha {
            case .automatic: alpha = .automatic
            case .ignore: alpha = .ignore
            case .straight: alpha = .straight
            case .premultiplied(let color): alpha = .premultiplied; matte = color
            }
            _ = video
            primaries = reading.primariesOverride
            transfer = reading.transferOverride
        }
    }

    static let primariesChoices: [ColorPrimaries] = [.rec709, .rec601, .p3, .rec2020]
    static let transferChoices: [TransferFunction] = [.rec709, .srgb, .pq, .hlg, .linear]

    static func title(_ primaries: ColorPrimaries) -> String {
        switch primaries {
        case .rec709: "Rec. 709"
        case .rec601: "Rec. 601"
        case .p3: "P3"
        case .rec2020: "Rec. 2020"
        case .unknown: "untagged"
        }
    }

    static func title(_ transfer: TransferFunction) -> String {
        switch transfer {
        case .rec709: "Rec. 709"
        case .srgb: "sRGB"
        case .pq: "PQ"
        case .hlg: "HLG"
        case .linear: "Linear"
        case .unknown: "untagged"
        }
    }

    private func commit() {
        let reading: AlphaInterpretation = switch alpha {
        case .automatic: .automatic
        case .ignore: .ignore
        case .straight: .straight
        case .premultiplied: .premultiplied(matte: matte)
        }
        let interpretation = MediaInterpretation(alpha: reading, frameRate: useFileRate ? nil : rate, loopCount: loops)
        session.interpretFootage(assetID, FootageInterpretation(interpretation, primaries: primaries, transfer: transfer))
        close()
    }
}

// MARK: - Time

struct TimeStretchDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var stretch: Double = 100
    @State private var hold = 0

    var body: some View {
        let lead = session.editableLayers.first
        let rate = session.composition?.frameRate ?? .fps30
        let length = lead.map { ($0.outPoint - $0.inPoint).scaled(by: abs(stretch / $0.stretch)) } ?? .zero
        DialogFrame(title: "Time Stretch", primary: "OK", disabledReason: stretch == 0 || !stretch.isFinite ? "The stretch can't be zero." : nil,
                    onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormRow(label: "Stretch factor") { NumberField(title: "Stretch factor", value: $stretch, unit: "%") }
                FormRow(label: "New duration") { Text(Timecode.string(for: length, rate: rate)).font(Theme.textData) }
                FormRow(label: "Hold in place") {
                    Picker("Hold in place", selection: $hold) {
                        Text("Layer In Point").tag(0); Text("Current Frame").tag(1); Text("Layer Out Point").tag(2)
                    }.pickerStyle(.radioGroup).labelsHidden()
                }
                Text("Keyframes stretch with the layer.").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
        .onAppear { stretch = lead?.stretch ?? 100 }
    }

    private func commit() {
        let pivot: StretchPivot = hold == 0 ? .inPoint : (hold == 1 ? .currentTime(session.currentTime) : .outPoint)
        session.timeStretch(to: stretch, holding: pivot)
        close()
    }
}

struct GoToTimeDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var text = ""

    var body: some View {
        let target = session.time(fromTimecode: text)
        DialogFrame(title: "Go to Time", primary: "OK", disabledReason: target == nil ? "Type a time such as 0:00:02:15, 2:15 or 75 (frames)." : nil,
                    width: 360, onCancel: close, onPrimary: {
                        if let target { session.goTo(target) }
                        close()
                    }) {
            TextField("Time", text: $text).textFieldStyle(.roundedBorder).font(Theme.textData)
        }
        .onAppear { text = session.timecode(session.currentTime) }
    }
}

struct SequenceLayersDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var overlap = false
    @State private var duration = MediaTime(seconds: 1)

    var body: some View {
        DialogFrame(title: "Sequence Layers", primary: "OK", onCancel: close, onPrimary: {
            session.sequenceLayers(overlap: overlap ? duration : .zero)
            close()
        }) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                Toggle("Overlap", isOn: $overlap).toggleStyle(.checkbox)
                FormRow(label: "Duration") { TimecodeField(title: "Overlap duration", time: $duration, rate: session.composition?.frameRate ?? .fps30) }
                    .disabled(!overlap)
                Text("Layers follow one another in stack order, top first.").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
    }
}

// MARK: - Keyframes

struct KeyframeVelocityDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var inSpeed: Double = 0
    @State private var inInfluence: Double = 33.33
    @State private var outSpeed: Double = 0
    @State private var outInfluence: Double = 33.33
    @State private var continuous = false

    var body: some View {
        let unit = Self.unit(session.firstSelectedKeyframe?.spec)
        DialogFrame(title: "Keyframe Velocity", primary: "OK",
                    disabledReason: (0.1...100).contains(inInfluence) && (0.1...100).contains(outInfluence) ? nil : "Influence must be between 0.1% and 100%.",
                    onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormSection(title: "Incoming Velocity") {
                    FormRow(label: "Speed") { NumberField(title: "Incoming speed", value: $inSpeed, unit: unit) }
                    FormRow(label: "Influence") { NumberField(title: "Incoming influence", value: $inInfluence, unit: "%") }
                }
                FormSection(title: "Outgoing Velocity") {
                    FormRow(label: "Speed") { NumberField(title: "Outgoing speed", value: Binding(get: { continuous ? inSpeed : outSpeed }, set: { outSpeed = $0 }), unit: unit) }
                        .disabled(continuous)
                    FormRow(label: "Influence") { NumberField(title: "Outgoing influence", value: $outInfluence, unit: "%") }
                }
                Toggle("Continuous (lock incoming to outgoing)", isOn: $continuous).toggleStyle(.checkbox)
            }
        }
        .onAppear {
            guard let key = session.firstSelectedKeyframe?.key else { return }
            inSpeed = key.easeIn.first?.speed ?? 0
            inInfluence = (key.easeIn.first?.influence ?? 1.0 / 3.0) * 100
            outSpeed = key.easeOut.first?.speed ?? 0
            outInfluence = (key.easeOut.first?.influence ?? 1.0 / 3.0) * 100
        }
    }

    static func unit(_ spec: PropertySpec?) -> String {
        switch spec?.unit {
        case .pixels: "px/s"
        case .percent: "%/s"
        case .degrees: "°/s"
        default: "/s"
        }
    }

    private func commit() {
        session.setKeyframeVelocity(incoming: TemporalEase(influence: inInfluence / 100, speed: inSpeed),
                                    outgoing: TemporalEase(influence: outInfluence / 100, speed: continuous ? inSpeed : outSpeed))
        close()
    }
}

struct KeyframeInterpolationDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var temporal = "current"
    @State private var roving = "current"

    var body: some View {
        DialogFrame(title: "Keyframe Interpolation", primary: "OK", onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormRow(label: "Temporal") {
                    Picker("Temporal", selection: $temporal) {
                        Text("Current Settings").tag("current")
                        Text("Linear").tag("linear"); Text("Bezier").tag("bezier"); Text("Hold").tag("hold")
                    }.labelsHidden().fixedSize()
                }
                FormRow(label: "Roving") {
                    Picker("Roving", selection: $roving) {
                        Text("Current Settings").tag("current"); Text("Rove Across Time").tag("rove"); Text("Lock to Time").tag("lock")
                    }.labelsHidden().fixedSize()
                }
                Text("Applies to the \(session.selectedKeyframeLocators.count) selected keyframes.").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
    }

    private func commit() {
        let kind = KeyInterpolation(rawValue: temporal)
        session.setKeyframeInterpolation(in: kind == .hold ? nil : kind, out: kind, roving: roving == "current" ? nil : roving == "rove")
        close()
    }
}

// MARK: - Layers

struct PrecomposeDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var name = ""
    @State private var moveAll = true
    @State private var openNew = false

    var body: some View {
        let layers = session.editableLayers
        DialogFrame(title: "Pre-compose", primary: "OK", disabledReason: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give the composition a name." : nil,
                    width: 480, onCancel: close, onPrimary: {
                        session.precompose(name: name, movingAllAttributes: moveAll, openNew: openNew)
                        close()
                    }) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                FormRow(label: "New composition", labelWidth: 120) { TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 240) }
                Picker("Attributes", selection: $moveAll) {
                    Text(layers.count == 1 ? "Leave all attributes in “\(session.composition?.name ?? "")”" : "Leave all attributes (needs one layer)").tag(false)
                    Text("Move all attributes into the new composition").tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                .disabled(layers.count != 1)
                Toggle("Open the new composition", isOn: $openNew).toggleStyle(.checkbox)
            }
        }
        .onAppear {
            name = session.defaultPrecomposeName
            moveAll = layers.count != 1
        }
    }
}

struct PasteAttributesDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var chosen: PasteAttributes = [.transform, .effects]

    var body: some View {
        DialogFrame(title: "Paste Attributes", primary: "Paste", disabledReason: chosen.isEmpty ? "Choose something to paste." : session.pasteAttributesProblem,
                    width: 380, onCancel: close, onPrimary: {
                        session.pasteAttributes(chosen)
                        close()
                    }) {
            VStack(alignment: .leading, spacing: Theme.space2) {
                Text("From the copied layer onto the selected layers:").font(Theme.textBody).foregroundStyle(Theme.muted)
                toggle("Transform (with its keyframes)", .transform)
                toggle("Effects", .effects)
                toggle("Masks", .masks)
                toggle("Switches", .switches)
                toggle("Blending mode", .blending)
            }
        }
    }

    private func toggle(_ title: String, _ option: PasteAttributes) -> some View {
        Toggle(title, isOn: Binding(get: { chosen.contains(option) }, set: { if $0 { chosen.insert(option) } else { chosen.remove(option) } }))
            .toggleStyle(.checkbox)
    }
}

struct RenameDialog: View {
    var title: String
    @State var name: String
    var primary = "Rename"
    let close: () -> Void
    let commit: (String) -> Void

    init(title: String, name: String, primary: String = "Rename", close: @escaping () -> Void, commit: @escaping (String) -> Void) {
        self.title = title
        _name = State(initialValue: name)
        self.primary = primary
        self.close = close
        self.commit = commit
    }

    var body: some View {
        DialogFrame(title: title, primary: primary, disabledReason: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Type a name." : nil,
                    width: 360, onCancel: close, onPrimary: {
                        commit(name)
                        close()
                    }) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
        }
    }
}

// MARK: - Animation

struct ExpressionDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var text = ""

    var body: some View {
        let targets = session.selectedPropertyAddresses
        let names = targets.compactMap { session.composition?.layer($0.layerID)?.spec(at: $0.path)?.name }
        DialogFrame(title: "Expression", primary: "Apply", disabledReason: targets.isEmpty ? CommandReason.noProperty : nil, width: 560,
                    onCancel: close, onPrimary: {
                        session.setExpression(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text)
                        close()
                    }) {
            VStack(alignment: .leading, spacing: Theme.space2) {
                Text(names.isEmpty ? "" : "On \(names.prefix(3).joined(separator: ", "))\(names.count > 3 ? " and \(names.count - 3) more" : "")")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 160)
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.lineStrong))
                Text("After Effects' expression language: `time`, `value`, `wiggle(2, 30)`, `thisComp.layer(\"Title\").transform.position`. Leave empty to remove the expression.")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
        .onAppear {
            if let first = targets.first { text = session.composition?.property(first.path, of: first.layerID)?.expression?.text ?? "" }
        }
    }
}

struct SavePresetDialog: View {
    let session: EditorSession
    let close: () -> Void
    @State private var name = ""

    var body: some View {
        DialogFrame(title: "Save Animation Preset", primary: "Save", disabledReason: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give the preset a name." : nil,
                    width: 400, onCancel: close, onPrimary: {
                        session.saveAnimationPreset(named: name)
                        close()
                    }) {
            VStack(alignment: .leading, spacing: Theme.space2) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                Text(session.selectedPropertyAddresses.isEmpty
                     ? "Saves every animated property and effect of “\(session.leadLayer?.name ?? "")”."
                     : "Saves the \(session.selectedPropertyAddresses.count) selected properties and the selected effects.")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
        .onAppear { name = "\(session.leadLayer?.name ?? "Layer") Animation" }
    }
}

// MARK: - Render queue

struct OutputSettingsDialog: View {
    let session: EditorSession
    let jobID: UUID
    let close: () -> Void
    @State private var settings = RenderSettings()
    @State private var kind = RenderSettings.Kind.movie
    @State private var imageFormat = RenderSettings.ImageFormat.png8
    @State private var audioFormat = RenderSettings.AudioFormat.wav
    @State private var range = 0
    @State private var sizeChoice = 0
    @State private var customSize = PixelSize.hd1080
    @State private var customRate = false

    var body: some View {
        let job = session.extras.renderQueue.jobs.first { $0.id == jobID }
        let composition = job.flatMap { session.project.composition($0.compositionID) }
        DialogFrame(title: "Output Settings", primary: "OK", disabledReason: job == nil ? "That job is gone." : nil, width: 540, onCancel: close, onPrimary: commit) {
            VStack(alignment: .leading, spacing: Theme.space3) {
                Text(job.map(session.renderJobName) ?? "").font(Theme.textHeading)
                FormRow(label: "Format") {
                    Picker("Format", selection: $kind) {
                        ForEach(RenderSettings.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                switch kind {
                case .movie:
                    FormRow(label: "Codec") {
                        Picker("Codec", selection: Binding(get: { settings.movie.videoCodec }, set: { codec in
                            settings.movie.videoCodec = codec
                            if !codec.containers.contains(settings.movie.container) { settings.movie.container = codec.containers[0] }
                        })) {
                            ForEach(VideoCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                        Picker("Container", selection: $settings.movie.container) {
                            ForEach(settings.movie.videoCodec.containers, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    if [VideoCodec.h264, .hevc, .hevc10].contains(settings.movie.videoCodec) {
                        FormRow(label: "Bit rate") {
                            NumberField(title: "Bit rate", value: Binding(get: { Double(settings.movie.videoBitRate ?? 0) / 1_000_000 },
                                                                          set: { settings.movie.videoBitRate = $0 > 0 ? Int($0 * 1_000_000) : nil }), unit: "Mbit/s")
                            Text("0 = automatic").font(Theme.textLabel).foregroundStyle(Theme.muted)
                        }
                    }
                    FormRow(label: "Audio") {
                        Toggle("Include sound", isOn: $settings.movie.includeAudio).toggleStyle(.checkbox)
                        Picker("Audio codec", selection: $settings.movie.audioCodec) {
                            Text("AAC").tag(AudioCodec.aac); Text("PCM 16-bit").tag(AudioCodec.pcm16); Text("PCM 24-bit").tag(AudioCodec.pcm24)
                        }.labelsHidden().fixedSize().disabled(!settings.movie.includeAudio)
                    }
                case .imageSequence, .still:
                    FormRow(label: "Image format") {
                        Picker("Image format", selection: $imageFormat) {
                            ForEach(RenderSettings.ImageFormat.all, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                case .audio:
                    FormRow(label: "Sound format") {
                        Picker("Sound format", selection: $audioFormat) {
                            ForEach(RenderSettings.AudioFormat.all, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                case .gif:
                    EmptyView()
                }
                if kind != .audio {
                    FormRow(label: "Size") {
                        Picker("Size", selection: $sizeChoice) {
                            Text("Composition (\(Format.size(composition?.size)))").tag(0)
                            Text("Half").tag(1)
                            Text("Custom").tag(2)
                        }.labelsHidden().fixedSize()
                    }
                    if sizeChoice == 2 {
                        FormRow(label: "") {
                            NumberField(title: "Width", value: Binding(get: { Double(customSize.width) }, set: { customSize.width = max(Int($0), 2) }),
                                        unit: "×")
                            NumberField(title: "Height", value: Binding(get: { Double(customSize.height) }, set: { customSize.height = max(Int($0), 2) }),
                                        unit: "px")
                        }
                    }
                }
                if kind == .movie || kind == .imageSequence || kind == .gif {
                    FormRow(label: "Frame rate") {
                        Toggle("Change to", isOn: $customRate).toggleStyle(.checkbox)
                        Picker("Frame rate", selection: Binding(get: { settings.movie.frameRate ?? composition?.frameRate ?? .fps30 }, set: { settings.movie.frameRate = $0 })) {
                            ForEach(FrameRate.common, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize().disabled(!customRate)
                        if !customRate { Text("otherwise the composition's (\(composition?.frameRate.title ?? ""))").font(Theme.textLabel).foregroundStyle(Theme.muted) }
                    }
                }
                if kind != .still {
                    FormRow(label: "Range") {
                        Picker("Range", selection: $range) {
                            Text("Work Area").tag(0); Text("Entire Composition").tag(1)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                Text(chosen.keepsAlpha ? "Keeps transparency: no background is filled in." : "The composition's background fills transparent areas.")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
        .onAppear {
            guard let job else { return }
            settings = job.settings
            kind = job.settings.kind
            if let format = job.settings.imageFormat { imageFormat = format }
            if case .audio(let format) = job.settings.destination { audioFormat = format }
            switch job.settings.resolution {
            case .full: sizeChoice = 0
            case .half: sizeChoice = 1
            case .custom(let size): sizeChoice = 2; customSize = size
            }
            if sizeChoice != 2 { customSize = composition?.size ?? .hd1080 }
            customRate = job.settings.movie.frameRate != nil
            if let composition { range = job.range == TimeRange(start: .zero, duration: composition.duration) && composition.workArea != job.range ? 1 : 0 }
        }
    }

    /// The settings as chosen in the dialog.
    private var chosen: RenderSettings {
        var result = settings
        result.destination = switch kind {
        case .movie: .movie
        case .imageSequence: .imageSequence(imageFormat)
        case .still: .still(imageFormat)
        case .gif: .gif
        case .audio: .audio(audioFormat)
        }
        result.resolution = switch sizeChoice {
        case 1: .half
        case 2: .custom(customSize)
        default: .full
        }
        if !customRate { result.movie.frameRate = nil }
        result.movie.includeVideo = kind != .audio
        if kind == .audio { result.movie.includeAudio = true }
        return result
    }

    private func commit() {
        let rangeChoice: RenderRange = range == 1 ? .wholeComposition : .workArea
        if kind == .still, let job = session.extras.renderQueue.jobs.first(where: { $0.id == jobID }) {
            // A still is the frame at the playhead.
            let rate = session.project.composition(job.compositionID)?.frameRate ?? .fps30
            session.updateRenderJob(jobID, settings: chosen, range: .custom(TimeRange(start: rate.floor(session.currentTime), duration: rate.frameDuration)))
        } else {
            session.updateRenderJob(jobID, settings: chosen, range: rangeChoice)
        }
        close()
    }
}
