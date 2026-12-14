// OWNER: Interface workstream (U1, Round 5B). Tokens of Effects & Presets (its rows and their moving
// previews) and of Effect Controls' text sections, in Theme's style.
import AppKit
import PhasmaCore

extension Theme {
    public enum EffectsBrowser {
        /// A folder or plain effect row.
        public static let rowHeight: CGFloat = 24
        /// A row with a moving preview (a text animation; Energy over text or a shape).
        public static let previewRowHeight: CGFloat = 56
        /// The preview in its row: wide, because titles are (2 : 1), and its pixels are the backing
        /// pixels it covers, so it is sharp on a Retina display.
        public static let posterSize = CGSize(width: 88, height: 44)
        public static let posterRadius: CGFloat = Theme.radiusSmall
        /// Each level of folders indents by this.
        public static let indent: CGFloat = 12
        /// How long the pointer rests on a row before its preview plays.
        public static let hoverDwell: Double = 0.25
        /// Frames rendered before a preview starts moving, so it never stutters at its onset (0.2 s).
        public static let prebufferFrames = 6
        /// Frames rendered ahead of the one on screen while a preview plays (0.5 s).
        public static let lookaheadFrames = 15

        public static let nsNameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        public static let nsSummaryFont = NSFont.systemFont(ofSize: 11)
        public static let nsRowFont = NSFont.systemFont(ofSize: 13)
        public static let nsFolderFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        public static let nsCountFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

        /// The poster's pixel size on a display of `scale` (backing pixels per point).
        public static func posterPixels(scale: CGFloat) -> PixelSize {
            let s = max(scale, 1)
            return PixelSize(width: Int((posterSize.width * s).rounded()), height: Int((posterSize.height * s).rounded()))
        }

        // MARK: The backdrop behind a preview

        /// The two backdrops (sRGB grey levels).
        public static let darkBackdropLevel: CGFloat = 0.08
        public static let lightBackdropLevel: CGFloat = 0.93

        /// Behind a preview. A preview is the person's own text on nothing, so this is data, not
        /// chrome, the same in both themes: whichever backdrop gives the type's fill (else its stroke)
        /// the higher contrast ratio (WCAG 2.2 relative luminance and contrast ratio); dark when the
        /// type has no colour, and always dark for light-emitting effects (a glow vanishes on light).
        public static func backdropIsDark(for document: TextDocument?, emitsLight: Bool) -> Bool {
            if emitsLight { return true }
            guard let colour = document?.style.fillColor ?? document?.style.strokeColor else { return true }
            let type = relativeLuminance(red: colour.red, green: colour.green, blue: colour.blue)
            let dark = relativeLuminance(red: darkBackdropLevel, green: darkBackdropLevel, blue: darkBackdropLevel)
            let light = relativeLuminance(red: lightBackdropLevel, green: lightBackdropLevel, blue: lightBackdropLevel)
            return contrast(type, dark) >= contrast(type, light)
        }

        public static func backdrop(for document: TextDocument?, emitsLight: Bool) -> NSColor {
            NSColor(white: backdropIsDark(for: document, emitsLight: emitsLight) ? darkBackdropLevel : lightBackdropLevel, alpha: 1)
        }

        /// WCAG 2.2 relative luminance of an sRGB colour (components 0…1).
        static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        static func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    }

    public enum EffectControls {
        /// Parameter groups that open collapsed (rarely changed detail).
        public static let collapsedGroups: Set<String> = ["Glow Layers"]
        /// A choice's popup is never wider than this (the row keeps the panel's edge in view).
        public static let popupMaxWidth: CGFloat = 150
    }
}
