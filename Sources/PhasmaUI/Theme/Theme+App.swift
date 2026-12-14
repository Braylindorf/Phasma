// OWNER: Shell workstream (W8). Tokens the shell adds to the lead's `Theme`, in its style: panel chrome
// sizes, control sizes for the dense panels, icon sizes, and AppKit fonts.
import AppKit
import SwiftUI

extension Theme {
    /// A panel's tab row.
    public static let panelHeaderHeight: CGFloat = 30
    /// The toolbar's tool buttons.
    public static let toolButtonSize: CGFloat = 26
    /// Dividers between panels: drawn one point wide, grabbed over this width.
    public static let dividerGrab: CGFloat = 7
    /// Smallest sizes a panel group shrinks to.
    public static let panelMinWidth: CGFloat = 220
    public static let panelMinHeight: CGFloat = 120
    /// The label column of the Effect Controls and the Character panel.
    public static let parameterLabelWidth: CGFloat = 132
    /// A scrub field's width (fits "-10000.0").
    public static let scrubFieldWidth: CGFloat = 64
    public static let iconSmall: CGFloat = 11
    public static let iconMedium: CGFloat = 13
    /// The Project panel's thumbnail in its details header.
    public static let thumbnailHeight: CGFloat = 54

    public static let textSmall = Font.system(size: 10)
    public static let textDataSmall = Font.system(size: 10, design: .monospaced)

    public static let nsBodyFont = NSFont.systemFont(ofSize: 13)
    /// `textHeading` in AppKit (panel tab titles are measured with it).
    public static let nsHeadingFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    public static let nsSmallFont = NSFont.systemFont(ofSize: 11)
    public static let nsSmallDataFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.NS {
    /// The panel under the keyboard: its header's underline.
    public static let focusLine = accent
}
