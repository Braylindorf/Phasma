// OWNER: Shell workstream (W8). The frame every sheet shares (adapted from Kinema's): a title, the content,
// and Cancel / the primary action at the bottom right (Return and Escape do what they say). A primary
// action that can't run is flat and says why.
import PhasmaCore
import SwiftUI

struct DialogFrame<Content: View>: View {
    var title: String
    var primary: String
    var disabledReason: String? = nil
    var width: CGFloat = 440
    var onCancel: () -> Void
    var onPrimary: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space4) {
            Text(title).font(Theme.textTitle).foregroundStyle(Theme.fg)
            content
            HStack(spacing: Theme.space2) {
                if let disabledReason {
                    Text(disabledReason).font(Theme.textLabel).foregroundStyle(Theme.muted).lineLimit(2)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(primary, action: onPrimary)
                    .buttonStyle(PhasmaButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(because: disabledReason)
            }
        }
        .padding(Theme.space5)
        .frame(width: width)
        .background(Theme.surface)
    }
}

/// A label and its control in a dialog form.
struct FormRow<Content: View>: View {
    var label: String
    var labelWidth: CGFloat = 120
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.space3) {
            Text(label).font(Theme.textBody).foregroundStyle(Theme.muted).frame(width: labelWidth, alignment: .trailing)
            content
            Spacer(minLength: 0)
        }
    }
}

/// A quiet heading inside a dialog.
struct FormSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space2) {
            Text(title).font(Theme.textHeading).foregroundStyle(Theme.fg)
            content
        }
    }
}

/// A number field with a unit after it, for dialogs.
struct NumberField: View {
    var title: String
    @Binding var value: Double
    var unit: String = ""
    var width: CGFloat = 72

    var body: some View {
        HStack(spacing: Theme.space1) {
            TextField(title, value: $value, format: .number.grouping(.never).precision(.fractionLength(0...3)))
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                .accessibilityLabel(title)
            if !unit.isEmpty { Text(unit).font(Theme.textBody).foregroundStyle(Theme.muted) }
        }
    }
}

/// A timecode field in a composition's frame rate.
struct TimecodeField: View {
    var title: String
    @Binding var time: MediaTime
    var rate: FrameRate
    @State private var text = ""
    @State private var invalid = false

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .font(Theme.textData)
            .frame(width: 110)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(invalid ? Theme.danger : .clear))
            .onAppear { text = Timecode.string(for: time, rate: rate) }
            .onChange(of: text) { _, new in
                if let frames = Timecode.frameIndex(from: new, rate: rate) {
                    invalid = false
                    time = rate.time(ofFrame: frames)
                } else {
                    invalid = !new.isEmpty
                }
            }
            .help(invalid ? "Type a timecode such as 0:00:05:00." : "Hours:minutes:seconds:frames")
            .accessibilityLabel(title)
    }
}
