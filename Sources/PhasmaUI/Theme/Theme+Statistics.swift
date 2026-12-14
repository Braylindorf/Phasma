// OWNER: Shell workstream. Tokens for the playback statistics readout in the status bar.
import AppKit

extension Theme {
    public enum Statistics {
        /// How often the readout re-reads the engine while playing or caching (4 times a second:
        /// often enough to follow, rare enough to cost nothing).
        public static let interval: TimeInterval = 0.25
        /// The window the viewer's presented rate is measured over, matching the engine's delivered rate.
        public static let rateWindow: TimeInterval = 1
        /// The detail popover's width, and its label column.
        public static let popoverWidth: CGFloat = 360
        public static let labelColumn: CGFloat = 132
        /// The readout's font: the status bar's data face (`Theme.textData`), so the numbers don't
        /// jitter as they change and sit with the memory readout.
        public static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        public static let headingFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        public static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }
}
