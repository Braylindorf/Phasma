// OWNER: Shell workstream (W8). The pieces every panel shares (adapted from Kinema's PanelChrome): icon
// buttons with their tooltips, the native search field, collapsible section headers, quiet empty states,
// small labelled rows, and the scrub-free number field used where a value is only typed.
import AppKit
import PhasmaCore
import SwiftUI

/// An icon-only button whose tooltip (and accessibility label) says what it does, and when disabled why.
struct IconButton: View {
    var symbol: String
    var help: String
    var isSelected = false
    var size: CGFloat = Theme.hitMin
    var disabledReason: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.iconMedium, weight: .regular))
        }
        .buttonStyle(PhasmaIconButtonStyle(isSelected: isSelected, size: size))
        .help(disabledReason ?? help)
        .disabled(disabledReason != nil)
        .accessibilityLabel(help)
    }
}

/// The system search field (its own clear button and focus ring).
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    /// Bumping this moves keyboard focus into the field.
    var focusRequest = 0
    /// ↓ or Tab in the field: moves the keyboard to what the field filters (nil: the system's Tab).
    var onMoveOut: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.controlSize = .regular
        field.font = Theme.nsBodyFont
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(prompt)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        context.coordinator.onMoveOut = onMoveOut
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusRequest: focusRequest) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var lastFocusRequest: Int
        var onMoveOut: (() -> Void)?
        init(text: Binding<String>, focusRequest: Int) {
            self.text = text
            lastFocusRequest = focusRequest
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let onMoveOut, selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.insertTab(_:)) else { return false }
            MainActor.assumeIsolated { onMoveOut() }
            return true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// A collapsible section's header row: chevron, title, then trailing controls.
struct SectionHeader<Leading: View, Trailing: View>: View {
    var title: String
    @Binding var isExpanded: Bool
    var isDimmed = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.space1) {
            Button {
                withAnimation(Theme.ease(Theme.dur1)) { isExpanded.toggle() }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(Theme.muted)
                    .frame(width: Theme.space4, height: Theme.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(isExpanded ? "expanded" : "collapsed")")
            leading
            Text(title)
                .font(Theme.textHeading)
                .foregroundStyle(isDimmed ? Theme.muted : Theme.fg)
                .lineLimit(1)
                .truncationMode(.tail)
                .onTapGesture { withAnimation(Theme.ease(Theme.dur1)) { isExpanded.toggle() } }
            Spacer(minLength: Theme.space1)
            trailing
        }
        .padding(.horizontal, Theme.space2)
        .frame(height: Theme.rowHeight)
    }
}

extension SectionHeader where Leading == EmptyView {
    init(title: String, isExpanded: Binding<Bool>, isDimmed: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, isExpanded: isExpanded, isDimmed: isDimmed, leading: { EmptyView() }, trailing: trailing)
    }
}

/// A quiet empty state: what to do, and the shortcut that does it.
struct EmptyState: View {
    var symbol: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: Theme.space2) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Theme.muted)
            Text(title).font(Theme.textHeading).foregroundStyle(Theme.fg)
            Text(detail).font(Theme.textBody).foregroundStyle(Theme.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A label and its control in a dense panel row.
struct PanelRow<Content: View>: View {
    var label: String
    var labelWidth: CGFloat = Theme.parameterLabelWidth
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: Theme.space2) {
            Text(label)
                .font(Theme.textBody)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: labelWidth, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
        .frame(minHeight: Theme.rowHeight)
    }
}

/// A colour swatch that opens the system colour panel (with its eyedropper).
struct ColorWell: NSViewRepresentable {
    var color: RGBAColor?
    var supportsAlpha = false
    var style: NSColorWell.Style = .default
    var onChange: (RGBAColor) -> Void

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(style: style)
        well.supportsAlpha = supportsAlpha
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.setAccessibilityLabel("Color")
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.onChange = onChange
        guard let color else { return }
        let ns = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        if well.color.usingColorSpace(.sRGB) != ns { well.color = ns }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject {
        var onChange: (RGBAColor) -> Void
        init(onChange: @escaping (RGBAColor) -> Void) { self.onChange = onChange }
        @MainActor @objc func changed(_ sender: NSColorWell) {
            guard let c = sender.color.usingColorSpace(.sRGB) else { return }
            onChange(RGBAColor(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), alpha: Double(c.alphaComponent)))
        }
    }
}

extension RGBAColor {
    var swiftUI: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

/// A rounded label-colour chip.
struct LabelChip: View {
    var label: LabelColor?
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(label.map { Color(nsColor: Theme.NS.label($0)) } ?? Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(label == nil ? Theme.lineStrong : .clear, lineWidth: 1))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

enum Format {
    static func size(_ size: PixelSize?) -> String { size.map { "\($0.width) × \($0.height)" } ?? "" }

    static func bytes(_ count: Int64) -> String {
        count <= 0 ? "" : ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func number(_ value: Double, digits: Int = 1) -> String {
        guard value.isFinite else { return "—" }
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = digits
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func timecode(_ time: MediaTime, rate: FrameRate) -> String { Timecode.string(for: time, rate: rate) }
}
