// OWNER: Timeline workstream. Timeline tokens, in the style of `Theme.swift` (a lead contract, so they live
// here). Sizes are points; colours are dynamic and resolve per appearance. Bars, keyframes, graph curves,
// the cache strip and markers are data (AGENTS.md "Aurora on macOS"): they may use colour, and each also
// differs by shape or pattern.
import AppKit
import PhasmaCore

extension Theme {
    /// Sizes of the timeline panel's parts.
    public enum Timeline {
        /// Every outline row: macOS-standard 28 pt (AGENTS.md exception for dense pro panels).
        public static let rowHeight: CGFloat = Theme.rowHeight
        /// One line of an expression editor row.
        public static let expressionLineHeight: CGFloat = 16
        /// The panel's own toolbar (time readout, search, the graph editor switch).
        public static let toolbarHeight: CGFloat = 32
        /// The ruler over the time area, and the column headers over the outline beside it.
        public static let rulerHeight: CGFloat = 40
        /// The work-area band at the top of the ruler.
        public static let workAreaHeight: CGFloat = 10
        /// The cache strip along the ruler's bottom edge.
        public static let cacheStripHeight: CGFloat = 4
        /// The footer under the outline (column switches) and the zoom bar beside it.
        public static let footerHeight: CGFloat = 24
        /// The draggable divider between the outline and the time area.
        public static let dividerWidth: CGFloat = 5
        public static let outlineMinWidth: CGFloat = 320
        public static let outlineDefaultWidth: CGFloat = 640
        /// One step of indentation for a property row.
        public static let indent: CGFloat = 16
        /// An icon cell (a switch, a twirl arrow, a stopwatch).
        public static let iconCell: CGFloat = 20
        /// Keyframe icon size (its hit area is `keyHitRadius` around its centre).
        public static let keySize: CGFloat = 13
        public static let keyHitRadius: CGFloat = 8
        /// A layer bar inside its row (one point of lane shows above and below).
        public static let barInset: CGFloat = 4
        public static let barRadius: CGFloat = 3
        /// How near (points) the pointer must be to a bar edge or a snap target.
        public static let edgeTolerance: CGFloat = 5
        public static let snapDistance: CGFloat = 8
        public static let dragThreshold: CGFloat = 3
        /// Graph editor: point and handle sizes, the curve's width, the axis gutter.
        public static let graphPointSize: CGFloat = 7
        public static let graphHandleSize: CGFloat = 6
        public static let graphCurveWidth: CGFloat = 1.5
        public static let graphAxisWidth: CGFloat = 52
        /// Value-field padding between dimensions.
        public static let fieldGap: CGFloat = 6
        /// Points the pointer travels per unit when scrubbing a value (⇧ ×10, ⌘ ÷10).
        public static let scrubPointsPerStep: CGFloat = 1
    }
}

extension Theme.NS {
    // Timeline chrome (neutral) and data colours.
    /// The outline's background and its layer rows.
    static let outlineBackground = dynamic(light: 0xF7F7F7, dark: 0x1B1B1B)
    static let outlineLayerRow = dynamic(light: 0xFFFFFF, dark: 0x222222)
    /// The time area's lane for a layer row (property rows sit on `timelineBackground`).
    static let layerLane = dynamic(light: 0xF4F4F4, dark: 0x1D1D1D)
    /// Grid lines in the time area and the graph editor.
    static let gridLine = dynamic(light: 0xE0E0E0, dark: 0x262626)
    /// Text drawn on a layer bar.
    static let barText = dynamic(light: 0xFFFFFF, dark: 0xF2F2F2)
    /// A keyframe that isn't selected, and its outline (3:1 against every lane in both themes).
    static let keyFill = dynamic(light: 0x6B6B6B, dark: 0xB4B4B4)
    static let keyStroke = dynamic(light: 0x1B1B1B, dark: 0x0A0A0A)
    /// A summary key on a collapsed group or layer row.
    static let keySummary = dynamic(light: 0x8C8C8C, dark: 0x7A7A7A)
    /// The work-area bar.
    static let workArea = dynamic(light: 0x9DB4DE, dark: 0x3B547D)
    /// Shading outside the work area and outside the composition.
    static let outsideShade = dynamic(light: 0x000000, dark: 0x000000)
    /// The cache strip: cached (full height), reduced (half height), unverified (striped).
    static let cacheCached = dynamic(light: 0x1F7A4A, dark: 0x4CCB93)
    static let cacheReduced = dynamic(light: 0x5FA97F, dark: 0x2F8A60)
    static let cacheUnverified = dynamic(light: 0xB07A00, dark: 0xD9A93A)
    /// The snap line and the marquee.
    static let snapLine = dynamic(light: 0x2F63C7, dark: 0x8FB8FF)
    static let marquee = dynamic(light: 0x2F63C7, dark: 0x6EA2F2)
    /// Graph editor curves, one colour per dimension (x, y, z, w) as After Effects draws them, and the
    /// speed of a spatial property.
    static let graphX = dynamic(light: 0xC8302C, dark: 0xF2766B)
    static let graphY = dynamic(light: 0x1F7A4A, dark: 0x5FD08F)
    static let graphZ = dynamic(light: 0x2F63C7, dark: 0x6EA2F2)
    static let graphW = dynamic(light: 0x7A4FC2, dark: 0xB89AF0)
    static let graphSpeed = dynamic(light: 0xA36A00, dark: 0xF0C24A)
    /// Bézier handles and their lines in the graph editor.
    static let graphHandle = dynamic(light: 0x1B1B1B, dark: 0xEEEEEE)
    /// A parent / matte / expression pick-whip line while it is dragged.
    static let pickWhip = dynamic(light: 0x2F63C7, dark: 0x8FB8FF)
}
