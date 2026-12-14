// OWNER: Interface workstream (U2, Round 5B). The slider beside a scrub field in Effect Controls. It
// follows its parameter's cell itself (observing what it reads), so a scrub of the same value moves
// the knob without re-evaluating any SwiftUI view — and it is drawn with three layers that only move,
// so following a value costs a layer frame per change. (On macOS 26 an `NSSlider` re-renders through
// SwiftUI's design library on every value change: 0.6 ms of the main thread per scrub event, measured
// by the shell bench, against a budget of 1 ms for everything.) Click or drag to set the value; the
// arrow keys step it by a hundredth of the range, each press one undo step; VoiceOver sees a slider.
import AppKit

final class ValueSlider: NSView {
    var minValue: Double = 0 { didSet { if minValue != oldValue { placeKnob() } } }
    var maxValue: Double = 1 { didSet { if maxValue != oldValue { placeKnob() } } }
    private(set) var doubleValue: Double = 0
    /// When set, the slider follows this itself, observing what it reads.
    var source: (() -> Double?)? {
        didSet { if source != nil, !isTracking { track() } }
    }
    var onBegin: (() -> Void)?
    var onChange: ((Double) -> Void)?
    var onEnd: (() -> Void)?

    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let knobLayer = CALayer()
    private var isTracking = false
    private var dragging = false

    private static let knobDiameter: CGFloat = 12
    private static let trackHeight: CGFloat = 3

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for sublayer in [trackLayer, fillLayer, knobLayer] { layer?.addSublayer(sublayer) }
        trackLayer.cornerRadius = Self.trackHeight / 2
        fillLayer.cornerRadius = Self.trackHeight / 2
        knobLayer.cornerRadius = Self.knobDiameter / 2
        knobLayer.borderWidth = 1
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ValueSlider is created in code") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Following the value

    private func track() {
        guard let source else { isTracking = false; return }
        isTracking = true
        let value = withObservationTracking { source() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.track() } }
        }
        if let value { show(value) }
    }

    /// Shows `value` (clamped to the range) without telling anyone.
    func show(_ value: Double) {
        let clamped = min(max(value, minValue), maxValue)
        guard clamped != doubleValue else { return }
        doubleValue = clamped
        placeKnob()
    }

    // MARK: Drawing (layers that move)

    override func layout() {
        super.layout()
        placeKnob()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let appearance = effectiveAppearance
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.backgroundColor = Theme.NS.lineStrong.cgColor(in: appearance)
        fillLayer.backgroundColor = Theme.NS.accent.cgColor(in: appearance)
        knobLayer.backgroundColor = Theme.NS.surface.cgColor(in: appearance)
        knobLayer.borderColor = Theme.NS.muted.cgColor(in: appearance)
        CATransaction.commit()
    }

    /// The knob's centre travels between these x positions.
    private var travel: ClosedRange<CGFloat> {
        let r = Self.knobDiameter / 2
        return r...max(bounds.width - r, r)
    }

    private var fraction: CGFloat {
        maxValue > minValue ? CGFloat((doubleValue - minValue) / (maxValue - minValue)) : 0
    }

    private func placeKnob() {
        let span = travel
        let x = span.lowerBound + (span.upperBound - span.lowerBound) * fraction
        let midY = bounds.midY
        let d = Self.knobDiameter
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = CGRect(x: span.lowerBound, y: midY - Self.trackHeight / 2, width: span.upperBound - span.lowerBound, height: Self.trackHeight)
        fillLayer.frame = CGRect(x: span.lowerBound, y: midY - Self.trackHeight / 2, width: x - span.lowerBound, height: Self.trackHeight)
        knobLayer.frame = CGRect(x: x - d / 2, y: midY - d / 2, width: d, height: d)
        CATransaction.commit()
        if window?.firstResponder === self { noteFocusRingMaskChanged() }
    }

    override var focusRingMaskBounds: NSRect { knobLayer.frame }
    override func drawFocusRingMask() {
        guard FocusVisibility.showsRing(for: self) else { return }
        NSBezierPath(ovalIn: knobLayer.frame).fill()
    }

    // MARK: Pointer

    private func value(at point: NSPoint) -> Double {
        let span = travel
        let width = span.upperBound - span.lowerBound
        let f = width > 0 ? min(max((point.x - span.lowerBound) / width, 0), 1) : 0
        return minValue + Double(f) * (maxValue - minValue)
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        onBegin?()
        set(value(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        set(value(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        onEnd?()
    }

    private func set(_ value: Double) {
        show(value)
        onChange?(doubleValue)
    }

    // MARK: Keyboard and VoiceOver

    /// One step of the keyboard or VoiceOver: a hundredth of the range, one undo step.
    private func step(_ direction: Double) {
        guard !dragging else { return }
        onBegin?()
        set(doubleValue + direction * (maxValue - minValue) / 100)
        onEnd?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?, .downArrow?: step(-1)
        case .rightArrow?, .upArrow?: step(1)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityValue() -> Any? { doubleValue }
    override func accessibilityMinValue() -> Any? { minValue }
    override func accessibilityMaxValue() -> Any? { maxValue }
    override func accessibilityPerformIncrement() -> Bool { step(1); return true }
    override func accessibilityPerformDecrement() -> Bool { step(-1); return true }
}
