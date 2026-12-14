// OWNER: Shell workstream (W8). The toolbar's contents: the tools with their keys (V H Z W Y Q G ⌘T; Q
// cycles the shape tools), snapping, and the workspace switcher.
import AppKit
import PhasmaCore
import SwiftUI

struct ToolPalette: View {
    let session: EditorSession
    let facts: SelectionFacts

    static let shapes: [(Tool, String, String)] = [
        (.rectangle, "Rectangle", "square"), (.roundedRectangle, "Rounded Rectangle", "app"), (.ellipse, "Ellipse", "circle"),
        (.polygon, "Polygon", "pentagon"), (.star, "Star", "star"),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MainMenu.toolKeys, id: \.tool) { entry in
                if entry.tool == .rectangle {
                    shapeButton
                } else {
                    IconButton(symbol: entry.symbol, help: "\(entry.title) tool (\(entry.shortcut.display))",
                               isSelected: session.tool == entry.tool, size: Theme.toolButtonSize) {
                        session.selectTool(entry.tool)
                    }
                }
            }
            Divider().frame(height: 18).padding(.horizontal, Theme.space1)
            IconButton(symbol: "arrow.right.and.line.vertical.and.arrow.left", help: session.isSnappingEnabled ? "Snapping on (⌥⌘;)" : "Snapping off (⌥⌘;)",
                       isSelected: session.isSnappingEnabled, size: Theme.toolButtonSize) {
                session.isSnappingEnabled.toggle()
            }
            Divider().frame(height: 18).padding(.horizontal, Theme.space1)
            ShapeOptions(session: session, state: session.viewerState, facts: facts)
        }
        .padding(.horizontal, Theme.space1)
    }

    /// The shape tool: shows the shape chosen last; a menu picks another. A double-click makes a
    /// composition-sized shape (or a layer-sized mask), as in After Effects.
    private var shapeButton: some View {
        let current = Self.shapes.first { $0.0 == session.tool } ?? Self.shapes[0]
        let isShape = Self.shapes.contains { $0.0 == session.tool }
        return HStack(spacing: 0) {
            IconButton(symbol: current.2, help: "\(current.1) tool (Q cycles; double-click for a full-size shape)", isSelected: isShape,
                       size: Theme.toolButtonSize) {
                if !isShape { session.tool = current.0 }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                session.tool = current.0
                session.viewerState.activeViewer?.makeFullSizeShape(with: current.0)
            })
            Menu {
                ForEach(Self.shapes, id: \.0) { shape in
                    Button(shape.1) { session.tool = shape.0 }
                }
            } label: { EmptyView() }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .frame(width: 12)
            .help("Choose a shape")
            .accessibilityLabel("Choose a shape tool")
        }
    }
}

/// What the shape and pen tools make, and with what paint: the mask / shape choice (saying what a drag
/// will make now), the fill and stroke wells, and the stroke width. They keep their place with any tool
/// and are disabled, saying why, when no shape tool or the Pen is chosen.
struct ShapeOptions: View {
    let session: EditorSession
    let state: ViewerState
    let facts: SelectionFacts

    private var drawsPaths: Bool { ToolPalette.shapes.contains { $0.0 == session.tool } || session.tool == .pen }

    /// What a drag makes now, in words (After Effects' "Tool Creates Shape / Mask").
    var targetDescription: String {
        guard let host = facts.shapeHost else { return "A drag makes a new shape layer." }
        switch state.shapeToolMode {
        case .automatic: return host.isShapeLayer ? "A drag adds a shape to “\(host.name)”." : "A drag makes a mask on “\(host.name)”."
        case .mask: return "A drag makes a mask on “\(host.name)”."
        case .shape: return host.isShapeLayer ? "A drag adds a shape to “\(host.name)”." : "A drag makes a new shape layer."
        }
    }

    var body: some View {
        // Shown while a shape tool or the Pen is chosen, in a place of its own that keeps its width, so
        // the toolbar never shifts.
        HStack(spacing: Theme.space3) {
            Menu {
                Picker("Creates", selection: Binding(get: { state.shapeToolMode }, set: { state.shapeToolMode = $0 })) {
                    Text("Automatic (a mask on a selected layer, else a shape)").tag(ShapeToolMode.automatic)
                    Text("Mask").tag(ShapeToolMode.mask)
                    Text("Shape").tag(ShapeToolMode.shape)
                }
                .pickerStyle(.inline)
            } label: {
                Text(modeTitle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(targetDescription)
            .accessibilityLabel("Tool creates")
            .accessibilityValue(targetDescription)
            PaintSwatch(title: "Fill", color: state.shapeFill) { state.shapeFill = $0 }
            PaintSwatch(title: "Stroke", color: state.shapeStroke, isStroke: true) { state.shapeStroke = $0 }
            ScrubField(text: Format.number(state.shapeStrokeWidth) + " px", step: 0.5,
                       accessibilityLabel: "Stroke width", editText: { Format.number(state.shapeStrokeWidth, digits: 2) },
                       onBegin: { strokeStart = state.shapeStrokeWidth },
                       onDrag: { state.shapeStrokeWidth = max(strokeStart + $0, 0) },
                       onEnd: {},
                       onType: { text in
                           if let value = ParameterEditor.parse(text, current: state.shapeStrokeWidth) { state.shapeStrokeWidth = max(value, 0) }
                       })
                .frame(width: 44, height: 20)
                .help("Stroke width of new shapes")
        }
        .opacity(drawsPaths ? 1 : 0)
        .allowsHitTesting(drawsPaths)
        .accessibilityHidden(!drawsPaths)
    }

    @State private var strokeStart: Double = 0

    /// "Mask", "Shape" — or, on automatic, what a drag will make now.
    private var modeTitle: String {
        switch state.shapeToolMode {
        case .mask: "Mask"
        case .shape: "Shape"
        case .automatic:
            if let host = facts.shapeHost, !host.isShapeLayer { "Mask" } else { "Shape" }
        }
    }
}

/// A paint for new shapes: its swatch (a slash for none); a click opens a colour picker and None.
struct PaintSwatch: View {
    let title: String
    let color: RGBAColor?
    var isStroke = false
    let set: (RGBAColor?) -> Void
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: Theme.space1) {
                Text(title).foregroundStyle(Theme.muted)
                swatch
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title) of new shapes: \(color == nil ? "none" : "click to change")")
        .accessibilityLabel(title)
        .accessibilityValue(color == nil ? "None" : "Color")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Theme.space2) {
                ColorPicker(title, selection: Binding(get: { (color ?? RGBAColor(red: 1, green: 1, blue: 1)).cgColor },
                                                      set: { set(RGBAColor($0)) }), supportsOpacity: false)
                Button("None") { set(nil); isOpen = false }
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .disabled(color == nil)
            }
            .padding(Theme.space3)
        }
    }

    private var swatch: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        return ZStack {
            if let color, !isStroke {
                shape.fill(Color(cgColor: color.cgColor))
            } else if let color {
                shape.strokeBorder(Color(cgColor: color.cgColor), lineWidth: 3)
            } else {
                shape.fill(Theme.surface)
                Path { p in p.move(to: CGPoint(x: 2, y: 14)); p.addLine(to: CGPoint(x: 14, y: 2)) }.stroke(Theme.danger, lineWidth: 1.5)
            }
            shape.strokeBorder(Theme.line, lineWidth: 1)
        }
        .frame(width: 16, height: 16)
    }
}

/// The workspace choice: a quiet pop-up ("Default ▾") rather than a row of tabs, since it changes rarely.
struct WorkspaceSwitcher: View {
    let state: WorkspaceState

    var body: some View {
        Menu {
            ForEach(WorkspacePreset.allCases, id: \.self) { preset in
                Button {
                    state.choose(preset)
                } label: {
                    if preset == state.preset { Label(preset.title, systemImage: "checkmark") } else { Text(preset.title) }
                }
            }
            Divider()
            Button("Reset “\(state.preset.title)” to Its Default Layout") { state.resetLayout() }
        } label: {
            HStack(spacing: Theme.space1) {
                Image(systemName: "rectangle.3.group")
                Text(state.preset.title)
            }
        }
        .menuStyle(.borderlessButton)
        .frame(width: 120, alignment: .trailing)
        .help("Workspace: how the panels are arranged")
        .accessibilityLabel("Workspace, \(state.preset.title)")
    }
}

extension RGBAColor {
    /// The colour as Core Graphics takes it (sRGB).
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    /// A colour picked in the system picker, in sRGB.
    init(_ color: CGColor) {
        let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? color
        let c = srgb.components ?? [0, 0, 0, 1]
        if c.count >= 3 {
            self.init(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]), alpha: Double(c.count > 3 ? c[3] : 1))
        } else {
            self.init(red: Double(c[0]), green: Double(c[0]), blue: Double(c[0]), alpha: Double(c.count > 1 ? c[1] : 1))
        }
    }
}
