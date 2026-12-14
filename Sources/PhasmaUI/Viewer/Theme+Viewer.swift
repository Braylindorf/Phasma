// OWNER: Viewer workstream. Tokens for the composition viewer's overlays and chrome.
//
// Overlays sit on the picture, not on chrome, so their colours are data colours (AGENTS.md): fixed
// values chosen to read on both light and dark pictures, every mark drawn over a dark halo. The stage,
// rulers and footer are chrome and follow the theme.
import AppKit
import PhasmaCore

extension Theme {
    public enum Viewer {
        // MARK: Sizes, in view points (constant at every zoom)

        /// Side of a transform handle square.
        public static let handleSize: CGFloat = 7
        /// Pointer distance within which a handle, vertex or tangent counts as hit.
        public static let hitSlop: CGFloat = 6
        /// How far outside a corner the rotate zone reaches.
        public static let rotateReach: CGFloat = 18
        /// Radius of the anchor point's ring, and the half-length of its cross.
        public static let anchorRadius: CGFloat = 5
        public static let anchorCross: CGFloat = 9
        /// Path vertices and motion-path keyframe boxes.
        public static let vertexSize: CGFloat = 6
    /// Motion-path keyframe boxes.
    public static let keySize: CGFloat = 8
        public static let tangentDot: CGFloat = 5
        public static let motionDot: CGFloat = 2.5
        /// Distance within which a dragged edge snaps to a target.
        public static let snapDistance: CGFloat = 7
        /// Line weight of every overlay stroke, and of the halo drawn beneath it.
        public static let line: CGFloat = 1
        public static let halo: CGFloat = 3
        public static let caretWidth: CGFloat = 1.5
        /// Rulers' thickness and the footer bar's height.
        public static let rulerThickness: CGFloat = 20
        public static let footerHeight: CGFloat = 32
        /// Pixel grid appears at this many view points per composition pixel (≈ 800% on Retina).
        public static let pixelGridMinimum: CGFloat = 6
        /// Caret blink half-period (the system's 0.53 s).
        public static let caretBlink: TimeInterval = 0.53

        // MARK: Data colours on the picture (sRGB, the same in both themes)

        static func rgb(_ value: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                    blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        }

        /// Beneath every overlay mark, so it reads on a light picture.
        public static let haloColor = rgb(0x000000, 0.55)
        /// Inside handles and the anchor; the contrasting outline is `handleEdge`.
        public static let handleEdge = rgb(0x0B0B0B, 0.9)
        public static let anchor = rgb(0xFFFFFF)
        public static let snapLine = rgb(0xFF4FB0)
        public static let guide = rgb(0x35C8FF)
        public static let guideLocked = rgb(0x35C8FF, 0.55)
        public static let grid = rgb(0xFFFFFF, 0.28)
        public static let gridMajor = rgb(0xFFFFFF, 0.42)
        public static let pixelGrid = rgb(0x808080, 0.35)
        public static let marqueeFill = rgb(0xFFFFFF, 0.08)
        public static let marqueeEdge = rgb(0xFFFFFF, 0.85)
        public static let penDraft = rgb(0x5FB4FF)
        /// The tracker's region and analysed path (data: a warm yellow that reads on most footage, with
        /// the dark halo every mark has).
        public static let trackRegion = rgb(0xFFD23F)
        public static let trackPath = rgb(0xFFD23F, 0.8)
        public static let textSelection = rgb(0x2F7DF6, 0.45)
        public static let caret = rgb(0xFFFFFF)
        public static let effectPoint = rgb(0xFFFFFF)
        public static let nullOutline = rgb(0xC9B48A, 0.9)
        public static let frameOutline = rgb(0x000000, 0.35)
        public static let label = rgb(0x0B0B0B, 0.72)
        public static let labelText = rgb(0xFFFFFF)

        /// A layer or mask label colour as it is drawn on the picture: the brighter light-theme value
        /// (it reads on dark pictures; the halo makes it read on light ones).
        public static func data(_ label: LabelColor) -> CGColor {
            Theme.NS.label(label).cgColor(in: NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing())
        }

        // MARK: Chrome (follows the theme)

        public static let stage = Theme.NS.viewerStage
        public static let rulerBackground = Theme.NS.surface
        public static let rulerTick = Theme.NS.muted
        public static let rulerText = Theme.NS.muted
        public static let rulerLine = Theme.NS.line
        public static let rulerPointer = Theme.NS.accent
        public static let footerBackground = Theme.NS.surface
        public static let rulerFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        public static let readoutFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        public static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    }
}
